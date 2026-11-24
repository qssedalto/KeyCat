import UniformTypeIdentifiers
import Cocoa
import SQLite3
import WebKit

private enum CatLibraryError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let s): return s }
    }
}

private struct CatClip: Sendable {
    let kind: String
    let format: String
    let preview: String
    let payload: Data
}

// Independent, local-only history. No content goes to statistics or backups.
private final class CatClipboardLibrary: @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "keycat.clipboard.history", qos: .utility)
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(url: URL) { self.url = url }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CatLibraryError.message("剪贴板数据库操作失败") }
    }
    private func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw CatLibraryError.message("剪贴板数据库查询失败") }
        return stmt
    }
    private func bind(_ stmt: OpaquePointer, _ i: Int32, _ text: String) {
        sqlite3_bind_text(stmt, i, text, -1, transient)
    }
    private func text(_ stmt: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
    }
    private func step(_ stmt: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw CatLibraryError.message("剪贴板数据库写入失败") }
    }
    private func work<T>(_ body: @escaping (OpaquePointer) throws -> T,
                         completion: @escaping @MainActor (Result<T, Error>) -> Void) {
        queue.async { [self] in
            let result = Result<T, Error> {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                var db: OpaquePointer?
                guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db else {
                    if let db { sqlite3_close(db) }
                    throw CatLibraryError.message("无法打开剪贴板数据库")
                }
                defer { sqlite3_close(db) }
                sqlite3_busy_timeout(db, 3000)
                try exec(db, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;")
                try exec(db, """
                    CREATE TABLE IF NOT EXISTS clips (
                        id TEXT PRIMARY KEY, created_ms INTEGER NOT NULL,
                        kind TEXT NOT NULL, format TEXT NOT NULL,
                        preview TEXT NOT NULL, payload BLOB NOT NULL,
                        favorite INTEGER NOT NULL DEFAULT 0 CHECK(favorite IN (0,1))
                    );
                    CREATE INDEX IF NOT EXISTS clips_order ON clips(favorite DESC,created_ms DESC);
                    PRAGMA user_version=1;
                    """)
                return try body(db)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
    private func prune(_ db: OpaquePointer) throws {
        let cutoff = Int64(Date().timeIntervalSince1970 * 1000) - 30 * 86_400_000
        try exec(db, "DELETE FROM clips WHERE favorite=0 AND created_ms<\(cutoff)")
        try exec(db, "DELETE FROM clips WHERE favorite=0 AND id NOT IN (SELECT id FROM clips WHERE favorite=0 ORDER BY created_ms DESC,id DESC LIMIT 100)")
    }
    func add(_ clip: CatClip, observedMS: Int64, completion: @escaping @MainActor (Result<Bool, Error>) -> Void) {
        work({ [self] db in
            try exec(db, "BEGIN IMMEDIATE")
            var committed = false
            defer { if !committed { try? exec(db, "ROLLBACK") } }
            let stmt = try prepare(db, "INSERT INTO clips(id,created_ms,kind,format,preview,payload) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, UUID().uuidString)
            sqlite3_bind_int64(stmt, 2, observedMS)
            bind(stmt, 3, clip.kind); bind(stmt, 4, clip.format); bind(stmt, 5, clip.preview)
            _ = clip.payload.withUnsafeBytes { sqlite3_bind_blob(stmt, 6, $0.baseAddress, Int32($0.count), transient) }
            try step(stmt)
            try prune(db)
            try exec(db, "COMMIT"); committed = true
            return true
        }, completion: completion)
    }
    func list(completion: @escaping @MainActor (Result<[[String: Any]], Error>) -> Void) {
        work({ [self] db in
            try prune(db)
            let stmt = try prepare(db, "SELECT id,created_ms,kind,preview,favorite,length(payload) FROM clips ORDER BY favorite DESC,created_ms DESC,id DESC LIMIT 150")
            defer { sqlite3_finalize(stmt) }
            var rows = [[String: Any]]()
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW {
                rows.append(["id": text(stmt, 0), "time": sqlite3_column_int64(stmt, 1), "kind": text(stmt, 2), "preview": text(stmt, 3), "favorite": sqlite3_column_int(stmt, 4) == 1, "bytes": sqlite3_column_int64(stmt, 5)])
                rc = sqlite3_step(stmt)
            }
            guard rc == SQLITE_DONE else { throw CatLibraryError.message("读取历史失败") }
            return rows
        }, completion: completion)
    }
    func get(_ id: String, completion: @escaping @MainActor (Result<CatClip, Error>) -> Void) {
        work({ [self] db in
            let stmt = try prepare(db, "SELECT kind,format,preview,payload FROM clips WHERE id=?")
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 3) else { throw CatLibraryError.message("该历史记录已不存在") }
            let length = Int(sqlite3_column_bytes(stmt, 3))
            guard length > 0, length <= 8 * 1024 * 1024 else { throw CatLibraryError.message("记录大小无效") }
            return CatClip(kind: text(stmt, 0), format: text(stmt, 1), preview: text(stmt, 2), payload: Data(bytes: bytes, count: length))
        }, completion: completion)
    }
    func change(_ action: String, id: String, completion: @escaping @MainActor (Result<Bool, Error>) -> Void) {
        work({ [self] db in
            switch action {
            case "favorite":
                let stmt = try prepare(db, "UPDATE clips SET favorite=1-favorite WHERE id=? AND (favorite=1 OR (SELECT COUNT(*) FROM clips WHERE favorite=1)<50)")
                defer { sqlite3_finalize(stmt) }
                bind(stmt, 1, id); try step(stmt)
                guard sqlite3_changes(db) > 0 else { throw CatLibraryError.message("收藏上限为 50 条，或记录已不存在") }
            case "delete":
                let stmt = try prepare(db, "DELETE FROM clips WHERE id=?")
                defer { sqlite3_finalize(stmt) }
                bind(stmt, 1, id); try step(stmt)
            case "clear": try exec(db, "DELETE FROM clips WHERE favorite=0")
            case "clearAll": try exec(db, "DELETE FROM clips")
            default: throw CatLibraryError.message("不支持的操作")
            }
            try prune(db)
            if action == "clear" || action == "clearAll" || action == "delete" {
                // Best effort cleanup; snapshots or other OS backups are separate.
                _ = sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
            }
            return true
        }, completion: completion)
    }
}

@MainActor
final class KeyCatArchiveController {
    private weak var app: AppDelegate?
    private let defaults = UserDefaults.standard
    private lazy var library: CatClipboardLibrary? = app.map { CatClipboardLibrary(url: $0.supportFile("KeyCatClipboard.sqlite")) }
    private var ignoredRevision: Int?
    private var timer: Timer?
    private var busy = false
    private var backupMessage = ""
    private var libraryMessage = ""
    private let backupBookmark = "keycatArchiveFolderBookmark"
    private let autoKey = "keycatArchiveAutomatic"
    private let historyKey = "keycatClipboardHistoryEnabled"
    private let categoryKeys = ["text": "keycatClipboardHistoryText", "files": "keycatClipboardHistoryFiles", "image": "keycatClipboardHistoryImages"]

    init(app: AppDelegate) { self.app = app }
    func start() { schedule() }

    private func report(_ result: [String: Any]) { app?.stats.archiveResult(result) }
    private func replyBackup() {
        report(["page": "backup", "busy": busy, "message": backupMessage,
                "folder": defaults.string(forKey: "keycatArchiveFolderPath") ?? "",
                "automatic": defaults.bool(forKey: autoKey),
                "lastBackup": defaults.double(forKey: "keycatArchiveLastBackup")])
    }
    private func replyClipboard() {
        let enabled = defaults.bool(forKey: historyKey)
        let types = categoryKeys.mapValues { defaults.bool(forKey: $0) }
        let state: [String: Any] = ["page": "clipboard", "enabled": enabled, "types": types, "message": libraryMessage]
        // An untouched installation must not create a clipboard database.
        guard let app, FileManager.default.fileExists(atPath: app.supportFile("KeyCatClipboard.sqlite").path) || enabled else {
            var result = state; result["rows"] = []; report(result); return
        }
        library?.list { [weak self] result in
            guard let self else { return }
            var response = state
            switch result {
            case .success(let rows): response["rows"] = rows
            case .failure(let error): response["rows"] = []; response["message"] = error.localizedDescription
            }
            // Use current permissions even if a list query raced a settings change.
            response["enabled"] = self.defaults.bool(forKey: self.historyKey)
            response["types"] = self.categoryKeys.mapValues { self.defaults.bool(forKey: $0) }
            self.report(response)
        }
    }

    // Called only by the already-confirmed pasteboard revision. No new monitor.
    func capture(_ kind: String, pasteboard: NSPasteboard, revision: Int) {
        guard defaults.bool(forKey: historyKey),
              let key = categoryKeys[kind], defaults.bool(forKey: key),
              app?.privacy == false, ignoredRevision != revision else { return }
        let observedMS = Int64(Date().timeIntervalSince1970 * 1000)
        // Allow HUD/animation to be dispatched first. Recheck consent/revision.
        DispatchQueue.main.async { [weak self] in
            self?.captureNow(kind, pasteboard: pasteboard, revision: revision, observedMS: observedMS)
        }
    }
    private func captureNow(_ kind: String, pasteboard pb: NSPasteboard, revision: Int, observedMS: Int64) {
        guard app?.privacy == false, defaults.bool(forKey: historyKey),
              let key = categoryKeys[kind], defaults.bool(forKey: key),
              pb.changeCount == revision, ignoredRevision != revision else { return }
        let denied = Set(["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"])
        let advertised = (pb.types ?? []).map(\.rawValue) + (pb.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
        guard denied.isDisjoint(with: advertised) else { return }
        let clip: CatClip?
        switch kind {
        case "text":
            if let text = pb.string(forType: .string), !text.isEmpty, text.utf8.count <= 1_048_576 {
                clip = CatClip(kind: kind, format: "public.utf8-plain-text", preview: String(text.prefix(400)), payload: Data(text.utf8))
            } else { clip = nil }
        case "files":
            let urls = (pb.pasteboardItems ?? []).compactMap { item -> URL? in
                guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL else { return nil }
                return url
            }
            if !urls.isEmpty, urls.count <= 128,
               let bytes = try? JSONSerialization.data(withJSONObject: urls.map(\.absoluteString)), bytes.count <= 1_048_576 {
                clip = CatClip(kind: kind, format: "public.file-url", preview: String(urls.map(\.lastPathComponent).joined(separator: "、").prefix(400)), payload: bytes)
            } else { clip = nil }
        case "image":
            let types = ["public.png", "public.jpeg", "public.heic", "public.heif", "public.tiff", "public.webp", "com.compuserve.gif"]
            if let format = types.first(where: { advertised.contains($0) }),
               let bytes = pb.data(forType: NSPasteboard.PasteboardType(format)), !bytes.isEmpty, bytes.count <= 8 * 1024 * 1024 {
                clip = CatClip(kind: kind, format: format, preview: "图片 · " + format, payload: bytes)
            } else { clip = nil }
        default: clip = nil
        }
        guard pb.changeCount == revision else { return }
        guard let clip else {
            libraryMessage = "该格式无法完整保存或超过大小限制，已跳过。"
            return
        }
        library?.add(clip, observedMS: observedMS) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: self.libraryMessage = "已保存到本地历史"
            case .failure(let error): self.libraryMessage = error.localizedDescription
            }
            if self.app?.stats.window?.isVisible == true { self.replyClipboard() }
        }
    }

    private func recopy(_ id: String) {
        library?.get(id) { [weak self] result in
            guard let self, self.app?.privacy == false else { return }
            switch result {
            case .failure(let error): self.libraryMessage = error.localizedDescription
            case .success(let clip):
                let pb = NSPasteboard.general
                var ok = false
                switch clip.kind {
                case "text":
                    if let text = String(data: clip.payload, encoding: .utf8) {
                        pb.clearContents(); ok = pb.setString(text, forType: .string)
                    }
                case "files":
                    if let raw = try? JSONSerialization.jsonObject(with: clip.payload) as? [String] {
                        let urls = raw.compactMap(URL.init(string:)).filter(\.isFileURL)
                        if !urls.isEmpty && urls.count == raw.count {
                            pb.clearContents(); ok = pb.writeObjects(urls.map { $0 as NSURL })
                        }
                    }
                case "image":
                    if ["public.png", "public.jpeg", "public.heic", "public.heif", "public.tiff", "public.webp", "com.compuserve.gif"].contains(clip.format) {
                        pb.clearContents(); ok = pb.setData(clip.payload, forType: NSPasteboard.PasteboardType(clip.format))
                    }
                default: break
                }
                if ok { self.ignoredRevision = pb.changeCount }
                self.libraryMessage = ok ? "已重新复制；请在目标软件中自行粘贴。" : "无法重新复制该记录。"
            }
            self.replyClipboard()
        }
    }
    private func confirm(_ title: String, _ detail: String) -> Bool {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: "继续"); alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }
    private func schedule() {
        timer?.invalidate(); timer = nil
        guard defaults.bool(forKey: autoKey), defaults.data(forKey: backupBookmark) != nil else { return }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backupNow() }
        }
        RunLoop.main.add(t, forMode: .common); timer = t
        if Date().timeIntervalSince1970 - defaults.double(forKey: "keycatArchiveLastBackup") > 3600 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.defaults.bool(forKey: self.autoKey) else { return }
                self.backupNow()
            }
        }
    }
    private func folderURL() throws -> URL {
        guard let bookmark = defaults.data(forKey: backupBookmark) else { throw CatLibraryError.message("请先选择备份文件夹") }
        var stale = false
        let url: URL
        if let scoped = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) { url = scoped }
        else { url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) }
        guard !stale else { throw CatLibraryError.message("文件夹授权过期，请重新选择") }
        return url
    }
    private func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true; panel.prompt = "使用此文件夹"
        panel.message = "请选择本地目录或 iCloud 云盘目录。只备份统计和猫咪记忆，不备份剪贴板历史。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data: Data
            if let scoped = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) { data = scoped }
            else { data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
            defaults.set(data, forKey: backupBookmark); defaults.set(url.path, forKey: "keycatArchiveFolderPath")
            defaults.set(0.0, forKey: "keycatArchiveLastBackup")
            backupMessage = "文件夹已选择，尚未创建备份。"
            schedule(); replyBackup()
        } catch { backupMessage = error.localizedDescription; replyBackup() }
    }
    private func deviceID() -> String {
        if let id = defaults.string(forKey: "keycatArchiveDeviceID"), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString; defaults.set(id, forKey: "keycatArchiveDeviceID"); return id
    }
    private func backupNow() {
        guard !busy, let app else { return }
        let root: URL
        do { root = try folderURL() } catch { backupMessage = error.localizedDescription; replyBackup(); return }
        busy = true; backupMessage = "正在生成一致性快照…"; replyBackup()
        let target = root.appendingPathComponent("KeyCat Backups", isDirectory: true)
            .appendingPathComponent(deviceID(), isDirectory: true).appendingPathComponent("KeyCatBackup.sqlite")
        let fallback = app.memoryJSON
        func write(_ memory: String) {
            app.inputStatistics.archiveBackup(to: target, scope: root, memory: memory) { [weak self] result in
                guard let self else { return }; self.busy = false
                switch result {
                case .success:
                    self.defaults.set(Date().timeIntervalSince1970, forKey: "keycatArchiveLastBackup")
                    self.backupMessage = "统计与猫咪记忆快照已保存。云盘上传进度由系统管理。"
                case .failure(let error): self.backupMessage = error.localizedDescription
                }
                self.replyBackup()
            }
        }
        if app.cats.isEmpty { write(fallback); return }
        app.main.webView.evaluateJavaScript("JSON.stringify(cat.archiveMemory())") { value, _ in
            let memory = value as? String ?? fallback
            write(memory)
        }
    }
    private func restore() {
        guard !busy, let app else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .database]; panel.message = "选择 KeyCatBackup.sqlite 快照"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        guard confirm("合并恢复备份？", "旧分钟记录与新毫秒事件分开合并；相同来源、时间及分类的计数取较大值，不覆盖已有数据。小猫记忆仍按每日快照合并。") else { return }
        busy = true; backupMessage = "正在验证并合并快照…"; replyBackup()
        app.inputStatistics.archiveRestore(from: source) { [weak self, weak app] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .failure(let error): self.backupMessage = error.localizedDescription; self.replyBackup()
            case .success(let memory):
                self.backupMessage = "统计已合并。"
                guard let app, let memory, !app.cats.isEmpty else { self.replyBackup(); return }
                self.busy = true
                app.main.webView.evaluateJavaScript("cat.restoreArchiveMemory(\(memory))") { value, _ in
                    self.busy = false
                    self.backupMessage = (value as? Bool == true) ? "统计和猫咪记忆已合并，重复恢复不会累加。" : "统计已合并，但猫咪记忆尚未合并；请在猫咪加载完成后再次恢复。"
                    self.replyBackup(); app.stats.refresh()
                }
            }
        }
    }
    private func exportCSV() {
        guard !busy, let app else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "KeyCatStatistics.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; backupMessage = "正在导出…"; replyBackup()
        app.inputStatistics.archiveCSV(to: url) { [weak self] result in
            guard let self else { return }; self.busy = false
            switch result {
            case .success: self.backupMessage = "CSV 已导出全部分钟级统计。"
            case .failure(let error): self.backupMessage = error.localizedDescription
            }
            self.replyBackup()
        }
    }
    func handle(_ request: [String: Any]) {
        guard let action = request["action"] as? String else { return }
        switch action {
        case "backupStatus": replyBackup()
        case "chooseFolder": chooseFolder()
        case "backupNow": backupNow()
        case "autoBackup":
            guard !busy else { return }
            let on = request["enabled"] as? Bool ?? false
            guard !on || defaults.data(forKey: backupBookmark) != nil else { backupMessage = "请先选择文件夹"; replyBackup(); return }
            defaults.set(on, forKey: autoKey); schedule(); replyBackup()
        case "restore": restore()
        case "csv": exportCSV()
        case "integrity":
            guard !busy, let app else { return }
            busy = true; replyBackup()
            app.inputStatistics.archiveIntegrity { [weak self] result in
                guard let self else { return }; self.busy = false
                switch result {
                case .success(let status): self.backupMessage = status == "ok" ? "SQLite 完整性检查：ok" : "完整性检查未通过：" + status
                case .failure(let error): self.backupMessage = error.localizedDescription
                }
                self.replyBackup()
            }
        case "reveal": if let app { NSWorkspace.shared.activateFileViewerSelecting([app.supportFile("KeyCatStatistics.sqlite")]) }
        case "clipboardStatus": replyClipboard()
        case "clipboardEnabled":
            let on = request["enabled"] as? Bool ?? false
            if on && !defaults.bool(forKey: historyKey) && !confirm("启用本地剪贴板历史？", "历史可能含密码、密钥、私密图片和文件路径。只启用你允许保存的类型；系统敏感标记只能尽力识别。历史默认不参与备份，不会上传。") { replyClipboard(); return }
            defaults.set(on, forKey: historyKey); replyClipboard()
        case "clipboardType":
            guard let kind = request["kind"] as? String, let key = categoryKeys[kind] else { return }
            defaults.set(request["enabled"] as? Bool ?? false, forKey: key); replyClipboard()
        case "recopy":
            if let id = request["id"] as? String { recopy(id) }
        case "favorite", "delete", "clear", "clearAll":
            if action == "clear" || action == "clearAll" {
                guard confirm("删除剪贴板历史？", action == "clear" ? "删除未收藏记录，保留收藏。" : "删除全部本地历史，包括收藏。此操作不可撤销。") else { return }
            }
            let id = request["id"] as? String ?? ""
            library?.change(action, id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: self.libraryMessage = "操作完成。"
                case .failure(let error): self.libraryMessage = error.localizedDescription
                }
                self.replyClipboard()
            }
        default: break
        }
    }
}
