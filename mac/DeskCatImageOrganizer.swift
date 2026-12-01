import Cocoa
import CoreServices
import Darwin
import os

/// Runs in the DeskCat app's own TCC identity. All disk work is off the UI thread.
final class DeskCatImageOrganizer {
    static let shared = DeskCatImageOrganizer()
    private let queue = DispatchQueue(label: "com.local.keycat.images", qos: .utility)
    private let fm = FileManager.default
    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: "com.local.keycat", category: "ImageOrganizer")
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var lastScan = [String: Date]()
    private var lastError = [String: Date]()
    private var downloadRequests = [String: Date]()
    private var states = [String: State]()
    private var ready = false
    private var lastProbe = Date.distantPast

    private(set) var screenshotStatus = "尚未启用"
    private(set) var cameraStatus = "尚未启用"
    private(set) var sketchStatus = "尚未启用"
    private(set) var migrationStatus = "旧程序尚未迁移"
    private(set) var manualStatus = "尚未执行立即整理"
    private var manualRunning = false

    private struct Rule {
        let id: String
        let folder: String
        let prefix: String
        let delay: TimeInterval
        let interval: TimeInterval
    }
    private static let rules = [
        Rule(id: "screenshots", folder: "Screenshots", prefix: "截屏", delay: 3600, interval: 30),
        Rule(id: "camera", folder: "连续互通/iPad/互通相机", prefix: "iPad互通相机", delay: 60, interval: 5),
        Rule(id: "sketch", folder: "连续互通/iPad/速绘", prefix: "iPad速绘", delay: 60, interval: 5)
    ]
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp", "avif"]
    private struct State: Codable, Equatable {
        var boot: Int64 = 0
        var pending: [String: Date] = [:]
    }
    private var home: URL { fm.homeDirectoryForCurrentUser }
    private var root: URL { home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Pictures", isDirectory: true) }
    private var support: URL { home.appendingPathComponent("Library/Application Support/DeskCat/ImageOrganizer", isDirectory: true) }
    private var marker: URL { support.appendingPathComponent("legacy-migrated") }
    private func folder(_ r: Rule) -> URL { root.appendingPathComponent(r.folder, isDirectory: true) }
    private func enabled(_ r: Rule) -> Bool {
        let feature: DeskCatFeature
        switch r.id {
        case "screenshots": feature = .screenshotOrganizer
        case "camera": feature = .cameraOrganizer
        case "sketch": feature = .sketchOrganizer
        default: return false
        }
        return DeskCatFeatures.enabled(feature) && defaults.bool(forKey: "imageOrganizer." + r.id)
    }
    var screenshotsEnabled: Bool { enabled(Self.rules[0]) }
    var cameraEnabled: Bool { enabled(Self.rules[1]) }
    var sketchEnabled: Bool { enabled(Self.rules[2]) }
    func toggleScreenshots() { toggle(Self.rules[0]) }
    func toggleCamera() { toggle(Self.rules[1]) }
    func toggleSketch() { toggle(Self.rules[2]) }

    private func toggle(_ rule: Rule) {
        if enabled(rule) {
            defaults.set(false, forKey: "imageOrganizer." + rule.id)
            scanNow()
            return
        }
        let alert = NSAlert()
        alert.messageText = "启用 iCloud 图片整理"
        alert.informativeText = "DeskCat 将整理 \(rule.folder) 顶层图片，保留文件内容和扩展名。首次迁移会检查旧服务对应的两个 iCloud 目录权限，通过读写测试后停用旧 Python 服务，并保留其备份。尚未整理的图片也会进入延迟队列；到达处理时间后，仅对尚未下载的待整理图片请求 iCloud 下载。"
        alert.addButton(withTitle: "启用")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        defaults.set(true, forKey: "imageOrganizer." + rule.id)
        scanNow()
    }

    func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
    func openFolderPermissions() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
    }
    func openBackup() {
        NSWorkspace.shared.open(support)
    }

    func start() {
        queue.async { [self] in
            guard self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .seconds(5), leeway: .seconds(1))
            t.setEventHandler { [weak self = self] in self?.scan(force: false) }
            self.timer = t
            t.resume()
        }
    }
    func scanNow() { queue.async { self.scan(force: true) } }

    // Called from the existing DeskCat menu on the main thread.
    func organizeNow() {
        guard DeskCatFeatures.enabled(.imageOrganizeNow) else { return }
        guard !manualRunning else { return }
        guard Self.rules.contains(where: { enabled($0) }) else {
            manualStatus = "请先启用至少一个整理目录"
            return
        }
        let alert = NSAlert()
        alert.messageText = "立即整理已启用的图片目录？"
        alert.informativeText = "本次跳过 1 小时／60 秒延迟。仅下载需要整理的云端图片，下载完成后自动继续；正在写入的图片等待稳定，已命名的图片不会重复处理，也不会覆盖文件。"
        alert.addButton(withTitle: "立即整理")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manualRunning = true
        manualStatus = "正在整理…"
        queue.async {
            let result = self.scan(force: true, bypassDelay: true)
            DispatchQueue.main.async {
                self.manualRunning = false
                self.manualStatus = result.isEmpty ? "没有已启用的目录" : result
            }
        }
    }

    private func startEvents() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let paths = Self.rules.map { folder($0).path } as CFArray
        guard let s = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<DeskCatImageOrganizer>.fromOpaque(info).takeUnretainedValue().scan(force: false)
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        if FSEventStreamStart(s) { stream = s }
        else { FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }

    private func stopEvents() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
    }

    private func publish(_ r: Rule, _ status: String) {
        DispatchQueue.main.async {
            if r.id == "screenshots" { self.screenshotStatus = status }
            else if r.id == "camera" { self.cameraStatus = status }
            else if r.id == "sketch" { self.sketchStatus = status }
        }
    }
    private func migration(_ status: String) {
        DispatchQueue.main.async { self.migrationStatus = status }
    }
    private func report(_ key: String, _ error: Error) {
        let now = Date()
        if now.timeIntervalSince(lastError[key] ?? .distantPast) >= 300 {
            lastError[key] = now
            log.error("\(key, privacy: .public): \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func bootID() -> Int64 {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 { return Int64(value.tv_sec) }
        return 0
    }

    private static func name(prefix: String, date: Date, ext: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let h = c.hour ?? 0
        let part: String
        switch h {
        case 0...4: part = "凌晨"
        case 5...7: part = "早上"
        case 8...11: part = "上午"
        case 12: part = "中午"
        case 13...18: part = "下午"
        default: part = "晚上"
        }
        return prefix + String(format: "%04d-%02d-%02d ", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            + part + String(format: "%d.%02d.%02d", h % 12 == 0 ? 12 : h % 12, c.minute ?? 0, c.second ?? 0)
            + "." + ext
    }

    private static func alreadyNamed(_ file: URL, _ rule: Rule) -> Bool {
        // Preserve existing Chinese-formatted names, including legacy collision suffixes.
        let escaped = NSRegularExpression.escapedPattern(for: rule.prefix)
        let pattern = "^" + escaped + #"\s*\d{4}[-年]\d{1,2}[-月]\d{1,2}"#
        return file.lastPathComponent.range(of: pattern, options: .regularExpression) != nil
    }

    private static func exclusiveRename(_ from: URL, _ to: URL) throws {
        let result = from.path.withCString { src in
            to.path.withCString { dst in renamex_np(src, dst, UInt32(RENAME_EXCL)) }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func rename(_ file: URL, _ r: Rule, _ birth: Date) throws {
        let name = Self.name(prefix: r.prefix, date: birth, ext: file.pathExtension)
        let stem = (name as NSString).deletingPathExtension
        // Coordinate with iCloud/File Provider, then exclusively rename (never overwrite).
        var coordinateError: NSError?
        var operationError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: file, options: .forMoving, error: &coordinateError) { source in
            for n in 0..<10000 {
                let candidate = n == 0 ? name : "\(stem) (\(n)).\(file.pathExtension)"
                let dest = source.deletingLastPathComponent().appendingPathComponent(candidate)
                do { try Self.exclusiveRename(source, dest); return }
                catch let error as POSIXError where error.code == .EEXIST { continue }
                catch { operationError = error; return }
            }
            operationError = POSIXError(.EEXIST)
        }
        if let coordinateError { throw coordinateError }
        if let operationError { throw operationError }
    }

    private func stateURL(_ r: Rule) -> URL { support.appendingPathComponent(r.id + ".json") }
    private func load(_ r: Rule) throws -> State {
        if let state = states[r.id] { return state }
        let url = stateURL(r)
        let state = fm.fileExists(atPath: url.path) ? try JSONDecoder().decode(State.self, from: Data(contentsOf: url)) : State()
        states[r.id] = state
        return state
    }
    private func save(_ state: State, _ r: Rule) throws {
        guard states[r.id] != state else { return }
        try JSONEncoder().encode(state).write(to: stateURL(r), options: .atomic)
        states[r.id] = state
    }

    @discardableResult
    private func scan(force: Bool, bypassDelay: Bool = false) -> String {
        guard Self.rules.contains(where: { enabled($0) }) else {
            stopEvents()
            Self.rules.forEach { publish($0, "已关闭") }
            return "没有已启用的目录"
        }
        do {
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            if !ready {
                if !fm.fileExists(atPath: marker.path) {
                    guard force || Date().timeIntervalSince(lastProbe) >= 30 else { return "" }
                    lastProbe = Date()
                    try migrate()
                }
                ready = true
                migration("旧服务已停用 · 备份保留")
            }
            startEvents()
        } catch {
            report("migration", error)
            migration("迁移或授权失败 · " + error.localizedDescription)
            Self.rules.forEach { publish($0, enabled($0) ? "等待授权（重试扫描）" : "已关闭") }
            return "迁移或授权失败 · " + error.localizedDescription
        }
        var summary: [String] = []
        for r in Self.rules {
            guard enabled(r) else { publish(r, "已关闭"); continue }
            let now = Date()
            guard force || now.timeIntervalSince(lastScan[r.id] ?? .distantPast) >= r.interval else { continue }
            lastScan[r.id] = now
            do {
                let result = try scan(r, now, bypassDelay: bypassDelay)
                summary.append(r.folder + "：" + result)
            } catch {
                report(r.id, error)
                let status = "访问失败 · " + error.localizedDescription
                publish(r, status)
                summary.append(r.folder + "：" + status)
            }
        }
        return summary.joined(separator: "；")
    }

    private func scan(_ r: Rule, _ now: Date, bypassDelay: Bool) throws -> String {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey]
        let urls = try fm.contentsOfDirectory(at: folder(r), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var state = try load(r)
        let boot = Self.bootID()
        let rebooted = state.boot != 0 && boot != 0 && state.boot != boot
        var present = Set<String>()
        var candidates: [(URL, Date, String)] = []
        var waiting = 0
        var requested = 0
        var downloadFailed = 0
        var cloudPaths = Set<String>()
        for url in urls {
            guard Self.extensions.contains(url.pathExtension.lowercased()), !Self.alreadyNamed(url, r) else { continue }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let birth = values.creationDate else { continue }
            let key = url.lastPathComponent + "|" + String(birth.timeIntervalSince1970)
            present.insert(key)
            if state.pending[key] == nil { state.pending[key] = now }
            // Persist manual eligibility even when the actual file is still downloading.
            if bypassDelay || rebooted {
                state.pending[key] = min(state.pending[key] ?? now, now.addingTimeInterval(-r.delay))
            }
            let due = state.pending[key].map { now.timeIntervalSince($0) >= r.delay } ?? false
            if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current {
                waiting += 1
                cloudPaths.insert(url.path)
                if due && DeskCatFeatures.enabled(.cloudImageDownloads) {
                    if let error = values.ubiquitousItemDownloadingError {
                        downloadFailed += 1
                        report(r.id + ".download", error)
                    }
                    // Request only overdue or manually selected pending files; never the whole directory.
                    if values.ubiquitousItemIsDownloading != true &&
                        now.timeIntervalSince(downloadRequests[url.path] ?? .distantPast) >= 120 {
                        downloadRequests[url.path] = now
                        do {
                            try fm.startDownloadingUbiquitousItem(at: url)
                            requested += 1
                        } catch {
                            if values.ubiquitousItemDownloadingError == nil { downloadFailed += 1 }
                            report(r.id + ".download", error)
                        }
                    }
                }
                continue
            }
            if let modified = values.contentModificationDate, now.timeIntervalSince(modified) < 5 {
                waiting += 1; continue
            }
            guard due else { continue }
            candidates.append((url, birth, key))
        }
        let folderPrefix = folder(r).path + "/"
        downloadRequests = downloadRequests.filter { !$0.key.hasPrefix(folderPrefix) || cloudPaths.contains($0.key) }
        // Do not forget a pending item on a transient resource-value failure.
        let names = Set(urls.map { $0.lastPathComponent })
        state.pending = state.pending.filter { present.contains($0.key) || names.contains(String($0.key.split(separator: "|", omittingEmptySubsequences: false).dropLast().joined(separator: "|"))) }
        state.boot = boot
        try save(state, r)
        var renamed = 0
        var failed = 0
        for (file, birth, key) in candidates {
            do {
                try rename(file, r, birth)
                state.pending.removeValue(forKey: key)
                renamed += 1
            } catch {
                failed += 1
                report(r.id + ".rename", error)
            }
        }
        try save(state, r)
        if renamed > 0 { log.info("\(r.id, privacy: .public): renamed \(renamed)") }
        let status = "待处理 \(state.pending.count) · 同步等待 \(waiting) · 本次完成 \(renamed)" + (failed > 0 ? " · 失败 \(failed)" : "")
        let detail = status + (requested > 0 ? " · 已请求下载 \(requested)" : "") + (downloadFailed > 0 ? " · 下载异常 \(downloadFailed)" : "")
        publish(r, detail)
        return detail
    }

    private func probe(_ directory: URL) throws {
        _ = try fm.contentsOfDirectory(atPath: directory.path)
        let test = directory.appendingPathComponent(".DeskCat-probe-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: test, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: test) }
        let a = test.appendingPathComponent("a")
        let b = test.appendingPathComponent("b")
        let payload = Data([1,2,3])
        try payload.write(to: a, options: .withoutOverwriting)
        try Self.exclusiveRename(a, b)
        guard try Data(contentsOf: b) == payload else { throw POSIXError(.EIO) }
    }

    private func launchctl(_ args: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }

    private func migrate() throws {
        // No legacy removal until both actual directories pass a non-destructive write/rename test.
        guard Self.selfCheck() else { throw POSIXError(.EIO) }
        for r in Self.rules where r.id != "sketch" { try probe(folder(r)) }
        let backup = support.appendingPathComponent("LegacyBackup", isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        for (name, suffix) in [("ScreenshotRenamer", "screenshotrenamer"), ("iPadCameraRenamer", "ipadcamerarenamer")] {
            let label = "com.local." + suffix
            let service = "gui/\(getuid())/" + label
            if try launchctl(["print", service]) == 0 {
                _ = try launchctl(["bootout", service])
                guard try launchctl(["print", service]) != 0 else { throw POSIXError(.EBUSY) }
            }
            let paths = [
                home.appendingPathComponent("Library/LaunchAgents/" + label + ".plist"),
                home.appendingPathComponent("Library/Application Support/" + name),
                home.appendingPathComponent("Library/Logs/" + name + ".log")
            ]
            for path in paths where fm.fileExists(atPath: path.path) {
                var dest = backup.appendingPathComponent(path.lastPathComponent)
                if fm.fileExists(atPath: dest.path) { dest = backup.appendingPathComponent(UUID().uuidString + "-" + path.lastPathComponent) }
                try fm.moveItem(at: path, to: dest)
            }
        }
        try Data("migrated\n".utf8).write(to: marker, options: .atomic)
        log.info("Legacy services unloaded and removed from active locations; backup retained.")
    }

    static func selfCheck() -> Bool {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("DeskCatImageCheck-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.png")
            try Data([1,2,3]).write(to: a)
            try Data([4]).write(to: b)
            do { try exclusiveRename(a, b); return false }
            catch let error as POSIXError where error.code == .EEXIST {}
            guard try Data(contentsOf: a) == Data([1,2,3]), try Data(contentsOf: b) == Data([4]) else { return false }
            try fm.removeItem(at: b)
            try exclusiveRename(a, b)
            guard try Data(contentsOf: b) == Data([1,2,3]) else { return false }
            let now = Date()
            return rules.allSatisfy { rule in
                let filename = name(prefix: rule.prefix, date: now, ext: "png")
                return filename.hasPrefix(rule.prefix) && alreadyNamed(URL(fileURLWithPath: filename), rule)
            }
        } catch { return false }
    }
}
