import UniformTypeIdentifiers
import Cocoa
import SQLite3
import CryptoKit
import ImageIO
import CoreGraphics
import Darwin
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
    private let queue = DispatchQueue(label: "deskcat.clipboard.history", qos: .utility)
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(url: URL) { self.url = url }

    private var originalsRoot: URL {
        DeskCatLegacy.originalsRoot
    }

    private func originalExtension(
        kind: String,
        format: String
    ) -> String {

        if kind == "text" {
            return "txt"
        }

        if kind == "files" {
            return "json"
        }

        let formats = [
            "public.png": "png",
            "public.jpeg": "jpg",
            "public.heic": "heic",
            "public.heif": "heif",
            "public.tiff": "tiff",
            "public.webp": "webp",
            "com.compuserve.gif": "gif"
        ]

        return formats[format] ?? "bin"
    }

    private func originalURL(
        id: String,
        createdMS: Int64,
        kind: String,
        format: String
    ) throws -> URL {

        guard UUID(uuidString: id) != nil else {
            throw CatLibraryError.message(
                "无效的剪贴板记录标识"
            )
        }

        let date = Date(
            timeIntervalSince1970:
                Double(createdMS) / 1000
        )

        let formatter = DateFormatter()

        formatter.locale = Locale(
            identifier: "en_US_POSIX"
        )

        formatter.timeZone = TimeZone(
            secondsFromGMT: 0
        )

        formatter.dateFormat = "yyyy-MM-dd"

        let day = formatter.string(from: date)

        formatter.dateFormat = "HHmmss"

        let time = formatter.string(from: date)

        let ext = originalExtension(
            kind: kind,
            format: format
        )

        return originalsRoot
            .appendingPathComponent(
                day,
                isDirectory: true
            )
            .appendingPathComponent(
                "\(time)-\(id).\(ext)"
            )
    }

    // The UUID belongs to the record directory, not the human-readable file name.
    private func namedOriginalFolder(_ legacy: URL) -> URL {
        legacy.deletingPathExtension().appendingPathExtension("original")
    }

    private func readableOriginalStem(_ payload: Data, kind: String, legacy: URL) -> String {
        var title = ""
        if kind == "text" {
            if let content = String(data: payload, encoding: .utf8) {
                title = content.split(whereSeparator: { $0.isNewline }).first(where: {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }).map(String.init) ?? ""
            }
        } else if kind == "files" {
            if let urls = try? JSONDecoder().decode([String].self, from: payload),
               let first = urls.first, let source = URL(string: first), source.isFileURL {
                title = source.lastPathComponent + (urls.count > 1 ? " 等\(urls.count)项" : "") + " - 文件路径"
            }
        } else if kind == "image" {
            title = "图片-" + String(legacy.lastPathComponent.prefix(6))
        }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var clean = ""
        for character in title {
            let value = String(character)
            let part = value.unicodeScalars.contains(where: { forbidden.contains($0) }) ? "_" : value
            if clean.utf8.count + part.utf8.count > 120 { break }
            clean += part
        }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if clean.isEmpty { clean = kind == "text" ? "剪贴板文本" : (kind == "files" ? "文件路径" : "剪贴板原件") }
        return clean
    }

    // V24: persistent per-record names; no UUID directory for text, image or URL mirrors.
    private var screenshotIndex: [URL] = []
    private var screenshotIndexAt = Date.distantPast
    private var screenshotDigests: [String: String] = [:]
    private var screenshotPixelDigests: [String: String] = [:]

    private func mirrorType(_ item: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return nil }
    }
    private func mirrorDirectory(_ item: URL) throws {
        if let type = try mirrorType(item) {
            guard type == .typeDirectory else { throw fileArchiveError("原件目录不是普通目录") }
        } else {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
    }
    private func mirrorDay(_ legacy: URL) throws -> URL {
        let parent = originalsRoot.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw fileArchiveError("外置原件目录不可用，SQLite 数据仍保留") }
        try mirrorDirectory(originalsRoot)
        let day = legacy.deletingLastPathComponent()
        try mirrorDirectory(day)
        return day
    }
    private func mirrorNameKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    private func mappedMirror(_ db: OpaquePointer, id: String, role: String, day: URL) throws -> URL? {
        let stmt = try prepare(db, "SELECT day,name FROM clip_mirror_names WHERE clip_id=? AND role=?")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, id); bind(stmt, 2, role)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else { throw fileArchiveError("原件名称索引读取失败") }
        let name = text(stmt, 1)
        guard text(stmt, 0) == day.lastPathComponent, validArchiveName(name), !name.hasPrefix(".") else { throw fileArchiveError("原件名称索引无效") }
        return day.appendingPathComponent(name)
    }
    private func reserveMirror(_ db: OpaquePointer, id: String, role: String, day: URL, preferred: String) throws -> URL {
        if let existing = try mappedMirror(db, id: id, role: role, day: day) { return existing }
        guard validArchiveName(preferred), !preferred.hasPrefix("."), preferred.utf8.count <= 220 else { throw fileArchiveError("原件名称无效") }
        let path = preferred as NSString
        let ext = path.pathExtension
        let stem = ext.isEmpty ? preferred : path.deletingPathExtension
        let query = try prepare(db, "SELECT 1 FROM clip_mirror_names WHERE day=? AND name_key=?")
        defer { sqlite3_finalize(query) }
        let insert = try prepare(db, "INSERT INTO clip_mirror_names(clip_id,role,day,name,name_key) VALUES(?,?,?,?,?)")
        defer { sqlite3_finalize(insert) }
        for n in 1...1_000_000 {
            let name = n == 1 ? preferred : stem + " (\(n))" + (ext.isEmpty ? "" : "." + ext)
            let target = day.appendingPathComponent(name)
            // Never adopt an unowned file, even if its content matches another record.
            if try mirrorType(target) != nil { continue }
            sqlite3_reset(query); sqlite3_clear_bindings(query)
            bind(query, 1, day.lastPathComponent); bind(query, 2, mirrorNameKey(name))
            let rc = sqlite3_step(query)
            if rc == SQLITE_ROW { continue }
            guard rc == SQLITE_DONE else { throw fileArchiveError("原件名称冲突查询失败") }
            bind(insert, 1, id); bind(insert, 2, role); bind(insert, 3, day.lastPathComponent); bind(insert, 4, name); bind(insert, 5, mirrorNameKey(name))
            try step(insert)
            return target
        }
        throw fileArchiveError("原件重名数量过多")
    }
    private func screenshotCandidates() -> [URL] {
        if Date().timeIntervalSince(screenshotIndexAt) < 15 { return screenshotIndex }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        var roots = [home.appendingPathComponent("Desktop"), home.appendingPathComponent("Pictures"), home.appendingPathComponent("Pictures/Screenshots"), home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Screenshots"), home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Downloads"), URL(fileURLWithPath: "/Volumes/Macintosh SSD/Screenshots")]
        let configured = UserDefaults.standard.string(forKey: "deskcatScreenshotSearchFolder")
        if let configured, !configured.isEmpty { roots.insert(URL(fileURLWithPath: (configured as NSString).expandingTildeInPath), at: 0) }
        #if os(macOS)
        if let defaults = UserDefaults(suiteName: "com.apple.screencapture"), let location = defaults.string(forKey: "location"), !location.isEmpty { roots.append(URL(fileURLWithPath: (location as NSString).expandingTildeInPath)) }
        #endif
        for root in roots {
            if let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) { candidates.append(contentsOf: items) }
        }
        #if os(macOS)
        // Spotlight returns names only; no full-disk recursive traversal or explicit cloud download.
        let task = Process(); let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["-0", "kMDItemFSName == \"SCR-*.png\"cd"]
        task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        if (try? task.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
            if task.terminationStatus == 0 {
                for piece in data.split(separator: 0) { if let path = String(data: piece, encoding: .utf8) { candidates.append(URL(fileURLWithPath: path)) } }
            }
        }
        #endif
        var seen = Set<String>()
        screenshotIndex = candidates.filter { item in
            let name = item.lastPathComponent
            return name.range(of: "^SCR-[0-9]{8}-.+\\.png$", options: [.regularExpression, .caseInsensitive]) != nil && !within(item, originalsRoot) && !within(item, url.deletingLastPathComponent()) && seen.insert(item.standardizedFileURL.path).inserted
        }.sorted { $0.path < $1.path }
        screenshotIndexAt = Date()
        return screenshotIndex
    }
    #if os(macOS)
    private func screenshotPixels(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int, let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0, width <= 8192, height <= 8192, width * height <= 16_000_000,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == height,
              let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        context.setBlendMode(.copy); context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        guard let bytes = context.data else { return nil }
        var hash = SHA256(); hash.update(data: Data("\(width)x\(height):".utf8)); hash.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: width * height * 4))
        return digestString(hash.finalize())
    }
    #endif
    private func matchingScreenshot(_ payload: Data, createdMS: Int64) -> String? {
        let fm = FileManager.default
        let all = screenshotCandidates()
        var exact = Set<String>()
        func localKey(_ item: URL, exactSize: Bool) -> String? {
            guard let attrs = try? fm.attributesOfItem(atPath: item.path), attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0, size <= 50 * 1024 * 1024,
                  !exactSize || size == Int64(payload.count), locallyAvailable(item),
                  let modified = attrs[.modificationDate] as? Date else { return nil }
            return item.path + "\u{0}" + String(size) + "\u{0}" + String(modified.timeIntervalSince1970)
        }
        func digest(_ data: Data) -> String {
            var hash = SHA256(); hash.update(data: data); return digestString(hash.finalize())
        }
        if screenshotDigests.count > 4096 { screenshotDigests.removeAll() }
        if screenshotPixelDigests.count > 4096 { screenshotPixelDigests.removeAll() }
        let expected = digest(payload)
        for item in all {
            guard let key = localKey(item, exactSize: true) else { continue }
            if screenshotDigests[key] == nil, let bytes = try? Data(contentsOf: item), localKey(item, exactSize: true) == key { screenshotDigests[key] = digest(bytes) }
            if screenshotDigests[key] == expected { exact.insert(item.lastPathComponent) }
        }
        if exact.count == 1 { return exact.first }
        if !exact.isEmpty { return nil } // Ambiguous distinct names: do not guess.
        #if os(macOS)
        // PNG may be re-encoded by the pasteboard. Only identical decoded sRGB pixels qualify.
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd"
        let date = Date(timeIntervalSince1970: Double(createdMS) / 1000)
        var dates = Set<String>()
        for offset in [-86400.0, 0, 86400.0] { dates.insert(formatter.string(from: date.addingTimeInterval(offset))) }
        let nearby = all.filter { item in dates.contains(String(item.lastPathComponent.dropFirst(4).prefix(8))) }
        guard nearby.count <= 120, let pixelDigest = screenshotPixels(payload) else { return nil }
        var matches = Set<String>()
        for item in nearby {
            guard let key = localKey(item, exactSize: false) else { continue }
            if screenshotPixelDigests[key] == nil, let bytes = try? Data(contentsOf: item), localKey(item, exactSize: false) == key { screenshotPixelDigests[key] = screenshotPixels(bytes) ?? "invalid" }
            if screenshotPixelDigests[key] == pixelDigest { matches.insert(item.lastPathComponent) }
            if matches.count > 1 { return nil }
        }
        return matches.count == 1 ? matches.first : nil
        #else
        return nil
        #endif
    }
    private func exportOriginalRow(_ stmt: OpaquePointer) throws {
        guard let db = sqlite3_db_handle(stmt) else { throw fileArchiveError("数据库句柄无效") }
        let id = text(stmt, 0), createdMS = sqlite3_column_int64(stmt, 1), kind = text(stmt, 2), format = text(stmt, 3)
        let length = Int(sqlite3_column_bytes(stmt, 4))
        guard length > 0, let bytes = sqlite3_column_blob(stmt, 4) else { throw fileArchiveError("原件数据为空") }
        let payload = Data(bytes: bytes, count: length)
        let legacy = try originalURL(id: id, createdMS: createdMS, kind: kind, format: format)
        let day = try mirrorDay(legacy), fm = FileManager.default
        let oldFolder = namedOriginalFolder(legacy)
        let oldName = readableOriginalStem(payload, kind: kind, legacy: legacy) + "." + legacy.pathExtension
        let oldNamed = oldFolder.appendingPathComponent(oldName)
        let target: URL
        if let mapped = try mappedMirror(db, id: id, role: "blob", day: day) { target = mapped }
        else {
            let preferred = kind == "image" && format == "public.png" ? (matchingScreenshot(payload, createdMS: createdMS) ?? oldName) : oldName
            target = try reserveMirror(db, id: id, role: "blob", day: day, preferred: preferred)
        }
        if let type = try mirrorType(target) {
            guard type == .typeRegular, try Data(contentsOf: target, options: .mappedIfSafe) == payload else { throw fileArchiveError("原件内容已变更，未覆盖，SQLite 仍保留") }
        } else {
            let stage = day.appendingPathComponent(".deskcat-naming-" + UUID().uuidString)
            defer { try? fm.removeItem(at: stage) }
            try payload.write(to: stage, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
            guard try Data(contentsOf: stage, options: .mappedIfSafe) == payload else { throw fileArchiveError("原件写入校验失败") }
            try fm.moveItem(at: stage, to: target)
        }
        guard try Data(contentsOf: target, options: .mappedIfSafe) == payload else { throw fileArchiveError("原件校验失败") }
        // Only remove byte-identical generated copies. Never touch a user's edited copy.
        func removeIdentical(_ old: URL) throws {
            if let type = try mirrorType(old), type == .typeRegular, try Data(contentsOf: old, options: .mappedIfSafe) == payload { try fm.removeItem(at: old) }
        }
        try removeIdentical(legacy)
        if try mirrorType(oldFolder) == .typeDirectory {
            try removeIdentical(oldNamed)
            if try fm.contentsOfDirectory(atPath: oldFolder.path).isEmpty { try fm.removeItem(at: oldFolder) }
        }
    }

    private func exportOriginal(
        _ db: OpaquePointer,
        id: String
    ) throws {

        let stmt = try prepare(
            db,
            """
            SELECT id,created_ms,kind,format,payload
            FROM clips WHERE id=?
            """
        )

        defer {
            sqlite3_finalize(stmt)
        }

        bind(stmt, 1, id)

        guard sqlite3_step(stmt) == SQLITE_ROW
        else {
            throw CatLibraryError.message(
                "未找到待导出的剪贴板记录"
            )
        }

        try exportOriginalRow(stmt)
    }

    func backfillOriginals(
        completion: @escaping @MainActor
            (Result<Int, Error>) -> Void
    ) {

        work({ [self] db in

            let stmt = try prepare(
                db,
                """
                SELECT id,created_ms,kind,format,payload
                FROM clips
                ORDER BY created_ms,id
                """
            )

            defer {
                sqlite3_finalize(stmt)
            }

            var count = 0
            var failures = 0

            var rc = sqlite3_step(stmt)

            while rc == SQLITE_ROW {

                do {
                    if text(stmt, 2) == "files" {
                        let length = Int(sqlite3_column_bytes(stmt, 4))
                        if length > 0, let bytes = sqlite3_column_blob(stmt, 4) {
                            try recoverLegacyFileSelection(db, id: text(stmt, 0), payload: Data(bytes: bytes, count: length))
                        }
                        _ = try materializeFileArchives(db, id: text(stmt, 0), createdMS: sqlite3_column_int64(stmt, 1))
                    }
                    try exportOriginalRow(stmt)
                    count += 1
                } catch {
                    failures += 1

                    NSLog(
                        "DeskCat original export failed: %@",
                        error.localizedDescription
                    )
                }

                rc = sqlite3_step(stmt)
            }

            guard rc == SQLITE_DONE else {
                throw CatLibraryError.message(
                    "原件历史扫描失败"
                )
            }

            if failures > 0 {
                throw CatLibraryError.message(
                    "原件已校验 \(count) 条，失败 \(failures) 条；数据库仍完整保留"
                )
            }

            return count

        }, completion: completion)
    }

    // Resolve files affected by an explicit user deletion.

    private func originalsForDeletion(
        _ db: OpaquePointer,
        action: String,
        id: String
    ) throws -> [URL] {

        let condition: String

        switch action {
        case "delete":
            condition = "WHERE id=?"
        case "clear":
            condition = "WHERE favorite=0"
        case "clearAll":
            condition = ""
        default:
            return []
        }

        let stmt = try prepare(
            db,
            """
            SELECT id,created_ms,kind,format
            FROM clips \(condition)
            """
        )

        defer {
            sqlite3_finalize(stmt)
        }

        if action == "delete" {
            bind(stmt, 1, id)
        }

        var paths = [URL]()

        var rc = sqlite3_step(stmt)

        while rc == SQLITE_ROW {

            paths.append(
                try originalURL(
                    id: text(stmt, 0),
                    createdMS: sqlite3_column_int64(stmt, 1),
                    kind: text(stmt, 2),
                    format: text(stmt, 3)
                )
            )

            let oldOriginal = try originalURL(
                id: text(stmt, 0), createdMS: sqlite3_column_int64(stmt, 1),
                kind: text(stmt, 2), format: text(stmt, 3)
            )
            paths.append(namedOriginalFolder(oldOriginal))
            let day = oldOriginal.deletingLastPathComponent()
            if let mapped = try mappedMirror(db, id: text(stmt, 0), role: "blob", day: day) { paths.append(mapped) }
            if let mapped = try mappedMirror(db, id: text(stmt, 0), role: "archive", day: day) { paths.append(mapped) }
            if text(stmt, 2) == "files" {
                paths.append(try archiveFolder(text(stmt, 0), sqlite3_column_int64(stmt, 1)))
            }
            rc = sqlite3_step(stmt)
        }

        guard rc == SQLITE_DONE else {
            throw CatLibraryError.message(
                "无法读取待删除原件"
            )
        }

        return paths
    }

    // File selections are archived as separate tar streams, not as a single large BLOB.
    private func fileArchiveSchema(_ db: OpaquePointer) throws {
        try exec(db, "PRAGMA foreign_keys=ON")
        try exec(db, """
            CREATE TABLE IF NOT EXISTS clip_file_archives (
                clip_id TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL, name TEXT NOT NULL,
                byte_count INTEGER NOT NULL DEFAULT 0, sha256 TEXT NOT NULL DEFAULT '',
                PRIMARY KEY(clip_id,ordinal)
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS clip_file_chunks (
                clip_id TEXT NOT NULL, ordinal INTEGER NOT NULL, chunk_no INTEGER NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY(clip_id,ordinal,chunk_no),
                FOREIGN KEY(clip_id,ordinal) REFERENCES clip_file_archives(clip_id,ordinal) ON DELETE CASCADE
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS clip_mirror_names (
                clip_id TEXT NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                role TEXT NOT NULL, day TEXT NOT NULL, name TEXT NOT NULL, name_key TEXT NOT NULL,
                PRIMARY KEY(clip_id,role), UNIQUE(day,name_key)
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS clip_legacy_recovery (
                clip_id TEXT PRIMARY KEY REFERENCES clips(id) ON DELETE CASCADE,
                source_count INTEGER NOT NULL, archived_count INTEGER NOT NULL,
                attempted_ms INTEGER NOT NULL
            ) WITHOUT ROWID;
            """)
    }

    private func fileArchiveError(_ message: String) -> CatLibraryError { .message(message) }
    private func digestString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
    private func within(_ child: URL, _ parent: URL) -> Bool {
        let c = child.standardizedFileURL.resolvingSymlinksInPath().path
        let p = parent.standardizedFileURL.resolvingSymlinksInPath().path
        return c == p || c.hasPrefix(p == "/" ? "/" : p + "/")
    }
    private func validArchiveName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
    private func archiveFolder(_ id: String, _ createdMS: Int64) throws -> URL {
        try originalURL(id: id, createdMS: createdMS, kind: "files", format: "public.file-url")
            .deletingPathExtension().appendingPathExtension("files")
    }
    private func slot(_ ordinal: Int) -> String { String(format: "%06d", ordinal + 1) }

    // Recover only the exact recorded local path; never search by name or request a cloud download.
    private func locallyAvailable(_ root: URL) -> Bool {
        let fm = FileManager.default
        func check(_ item: URL) -> Bool {
            do {
                let type = try fm.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
                guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else { return false }
                #if os(macOS)
                var info = stat()
                guard item.path.withCString({ Darwin.lstat($0, &info) }) == 0,
                      (info.st_flags & 0x40000000) == 0 else { return false } // SF_DATALESS
                if type != .typeSymbolicLink {
                    let values = try item.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
                    if values.isUbiquitousItem == true {
                        guard let status = values.ubiquitousItemDownloadingStatus,
                              status == .current || status == .downloaded else { return false }
                    }
                }
                #endif
                return true
            } catch { return false }
        }
        guard check(root) else { return false }
        guard (try? fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType) == .typeDirectory else { return true }
        var failed = false
        guard let items = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in failed = true; return false }) else { return false }
        for case let item as URL in items {
            if !check(item) { items.skipDescendants(); return false }
        }
        return !failed
    }

    // The original clips row and its URL JSON remain unchanged. An attempt marker prevents repeat recovery.
    private func recoverLegacyFileSelection(_ db: OpaquePointer, id: String, payload: Data) throws {
        let check = try prepare(db, "SELECT EXISTS(SELECT 1 FROM clip_file_archives WHERE clip_id=?), EXISTS(SELECT 1 FROM clip_legacy_recovery WHERE clip_id=?)")
        bind(check, 1, id); bind(check, 2, id)
        let rc = sqlite3_step(check)
        let done = rc == SQLITE_ROW && (sqlite3_column_int(check, 0) != 0 || sqlite3_column_int(check, 1) != 0)
        sqlite3_finalize(check)
        guard rc == SQLITE_ROW else { throw fileArchiveError("历史归档状态读取失败") }
        guard !done else { return }
        let raw = try JSONDecoder().decode([String].self, from: payload)
        try exec(db, "SAVEPOINT legacy_recovery")
        var complete = false
        defer {
            if !complete {
                try? exec(db, "ROLLBACK TO legacy_recovery")
                try? exec(db, "RELEASE legacy_recovery")
            }
        }
        var archived = 0
        for (ordinal, value) in raw.enumerated() {
            guard let source = URL(string: value), source.isFileURL,
                  (source.host == nil || source.host == "" || source.host == "localhost"),
                  source.path.hasPrefix("/"), source.path != "/",
                  !within(url, source), !within(originalsRoot, source),
                  !within(source, url.deletingLastPathComponent()), !within(source, originalsRoot),
                  locallyAvailable(source) else { continue }
            try exec(db, "SAVEPOINT legacy_one")
            do {
                try archiveFileSelection(db, id: id, payload: JSONEncoder().encode([value]), ordinalOffset: ordinal)
                try exec(db, "RELEASE legacy_one")
                archived += 1
            } catch {
                let code = sqlite3_errcode(db) & 0xff
                try exec(db, "ROLLBACK TO legacy_one")
                try exec(db, "RELEASE legacy_one")
                // A storage/SQL failure is not a missing source. Leave this record eligible for retry.
                guard code == SQLITE_OK || code == SQLITE_ROW || code == SQLITE_DONE else { throw error }
                // A file may have disappeared or become unreadable during capture. Skip that selection.
            }
        }
        let mark = try prepare(db, "INSERT INTO clip_legacy_recovery(clip_id,source_count,archived_count,attempted_ms) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(mark) }
        bind(mark, 1, id); sqlite3_bind_int64(mark, 2, Int64(raw.count)); sqlite3_bind_int64(mark, 3, Int64(archived))
        sqlite3_bind_int64(mark, 4, Int64(Date().timeIntervalSince1970 * 1000))
        try step(mark)
        try exec(db, "RELEASE legacy_recovery")
        complete = true
        NSLog("DeskCat historical file recovery: %d archived, %d skipped", archived, raw.count - archived)
    }

    private func archiveFileSelection(_ db: OpaquePointer, id: String, payload: Data, ordinalOffset: Int = 0) throws {
        let raw = try JSONDecoder().decode([String].self, from: payload)
        let sources = raw.compactMap(URL.init(string:)).filter(\.isFileURL)
        guard !sources.isEmpty, sources.count == raw.count else { throw fileArchiveError("文件引用无效") }
        let meta = try prepare(db, "INSERT INTO clip_file_archives(clip_id,ordinal,name) VALUES(?,?,?)")
        defer { sqlite3_finalize(meta) }
        let chunk = try prepare(db, "INSERT INTO clip_file_chunks(clip_id,ordinal,chunk_no,data) VALUES(?,?,?,?)")
        defer { sqlite3_finalize(chunk) }
        let finish = try prepare(db, "UPDATE clip_file_archives SET byte_count=?,sha256=? WHERE clip_id=? AND ordinal=?")
        defer { sqlite3_finalize(finish) }
        for (index, source) in sources.enumerated() {
            let ordinal = ordinalOffset + index
            let name = source.lastPathComponent
            guard validArchiveName(name), source.path != "/",
                  !within(url, source), !within(originalsRoot, source),
                  !within(source, url.deletingLastPathComponent()), !within(source, originalsRoot) else {
                throw fileArchiveError("不允许归档 DeskCat 自身的数据目录或其上级目录")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
            let type = attrs[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeDirectory || type == .typeSymbolicLink else {
                throw fileArchiveError("不支持该特殊文件类型")
            }
            sqlite3_reset(meta); sqlite3_clear_bindings(meta)
            bind(meta, 1, id); sqlite3_bind_int64(meta, 2, Int64(ordinal)); bind(meta, 3, name)
            try step(meta)
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-cf", "-", "-C", source.deletingLastPathComponent().path, "--", name]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let reader = pipe.fileHandleForReading
            // Close the parent's write end so the reader observes EOF.
            try? pipe.fileHandleForWriting.close()
            defer {
                try? reader.close()
                if process.isRunning { process.terminate(); process.waitUntilExit() }
            }
            var hash = SHA256(), count: Int64 = 0, index: Int64 = 0
            while true {
                var bytes = Data()
                while bytes.count < 1_048_576 {
                    guard let part = try reader.read(upToCount: 1_048_576 - bytes.count), !part.isEmpty else { break }
                    bytes.append(part)
                }
                if bytes.isEmpty { break }
                hash.update(data: bytes); count += Int64(bytes.count)
                sqlite3_reset(chunk); sqlite3_clear_bindings(chunk)
                bind(chunk, 1, id); sqlite3_bind_int64(chunk, 2, Int64(ordinal)); sqlite3_bind_int64(chunk, 3, index)
                let rc = bytes.withUnsafeBytes { sqlite3_bind_blob(chunk, 4, $0.baseAddress, Int32($0.count), transient) }
                guard rc == SQLITE_OK else { throw fileArchiveError("归档分块绑定失败") }
                try step(chunk); index += 1
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0, count > 0 else { throw fileArchiveError("文件归档读取失败（文件可能已移动、无权限或正在修改）") }
            sqlite3_reset(finish); sqlite3_clear_bindings(finish)
            sqlite3_bind_int64(finish, 1, count); bind(finish, 2, digestString(hash.finalize()))
            bind(finish, 3, id); sqlite3_bind_int64(finish, 4, Int64(ordinal)); try step(finish)
        }
    }

    private struct FileArchiveEntry {
        let ordinal: Int
        let name: String
        let bytes: Int64
        let digest: String
    }
    private func fileArchiveEntries(_ db: OpaquePointer, id: String) throws -> [FileArchiveEntry] {
        let stmt = try prepare(db, "SELECT ordinal,name,byte_count,sha256 FROM clip_file_archives WHERE clip_id=? ORDER BY ordinal")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, id)
        var result = [FileArchiveEntry](), rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let entry = FileArchiveEntry(ordinal: Int(sqlite3_column_int64(stmt, 0)), name: text(stmt, 1), bytes: sqlite3_column_int64(stmt, 2), digest: text(stmt, 3))
            guard entry.ordinal >= 0, (result.last.map { entry.ordinal > $0.ordinal } ?? true), validArchiveName(entry.name), entry.bytes > 0, entry.digest.count == 64 else { throw fileArchiveError("文件归档元数据无效") }
            result.append(entry); rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else { throw fileArchiveError("读取文件归档失败") }
        return result
    }
    private func writeArchiveStream(_ db: OpaquePointer, id: String, entry: FileArchiveEntry, target: URL) throws {
        let stmt = try prepare(db, "SELECT chunk_no,data FROM clip_file_chunks WHERE clip_id=? AND ordinal=? ORDER BY chunk_no")
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, id); sqlite3_bind_int64(stmt, 2, Int64(entry.ordinal))
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw fileArchiveError("无法创建临时归档") }
        let writer = try FileHandle(forWritingTo: target)
        defer { try? writer.close() }
        var hash = SHA256(), size: Int64 = 0, index: Int64 = 0, rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let length = Int(sqlite3_column_bytes(stmt, 1))
            guard sqlite3_column_int64(stmt, 0) == index, length > 0, length <= 1_048_576,
                  let ptr = sqlite3_column_blob(stmt, 1) else { throw fileArchiveError("文件归档分块损坏") }
            let bytes = Data(bytes: ptr, count: length)
            try writer.write(contentsOf: bytes); hash.update(data: bytes)
            size += Int64(length); index += 1; rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE, size == entry.bytes, digestString(hash.finalize()) == entry.digest else { throw fileArchiveError("文件归档 SHA-256 校验失败") }
        try writer.synchronize()
    }
    // A tree fingerprint checks the exported regular files, names, empty directories and links.
    private func treeFingerprint(_ root: URL) throws -> String {
        let fm = FileManager.default
        var hash = SHA256()
        func field(_ value: String) {
            let bytes = Data(value.utf8)
            var n = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &n) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        func walk(_ item: URL, relative: String) throws {
            let attrs = try fm.attributesOfItem(atPath: item.path)
            let type = attrs[.type] as? FileAttributeType
            field(relative)
            if type == .typeSymbolicLink {
                field("link"); field(try fm.destinationOfSymbolicLink(atPath: item.path))
            } else if type == .typeDirectory {
                field("dir")
                let children = try fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }
                for child in children { try walk(child, relative: relative + "/" + child.lastPathComponent) }
            } else if type == .typeRegular {
                field("file")
                let reader = try FileHandle(forReadingFrom: item)
                defer { try? reader.close() }
                var fileHash = SHA256()
                while let part = try reader.read(upToCount: 1_048_576), !part.isEmpty { fileHash.update(data: part) }
                field(digestString(fileHash.finalize()))
            } else { throw fileArchiveError("归档包含不支持的特殊文件") }
        }
        try walk(root, relative: "")
        return digestString(hash.finalize())
    }
    private func materializeFileArchives(_ db: OpaquePointer, id: String, createdMS: Int64) throws -> [URL]? {
        let entries = try fileArchiveEntries(db, id: id)
        guard !entries.isEmpty else { return nil } // No archived file was available.
        let fm = FileManager.default, oldFolder = try archiveFolder(id, createdMS)
        let parent = try mirrorDay(oldFolder)
        let first = entries[0].name
        let stem = first.utf8.count <= 180 && !first.hasPrefix(".") ? first : "文件归档"
        let title = stem + (entries.count > 1 ? " 等\(entries.count)项" : "") + ".files"
        let folder = try reserveMirror(db, id: id, role: "archive", day: parent, preferred: title)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: originalsRoot.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else { throw fileArchiveError("外置原件目录不可用，SQLite 归档仍保留") }
        func roots(_ base: URL) -> [URL] { entries.map { base.appendingPathComponent(slot($0.ordinal), isDirectory: true).appendingPathComponent($0.name) } }
        let markerName = ".deskcat-sha256.json"
        let existingFolder = try mirrorType(folder) != nil ? folder : oldFolder
        if let type = try mirrorType(existingFolder) {
            guard type == .typeDirectory else { throw fileArchiveError("原件目录不是普通目录") }
            let currentMarker = existingFolder.appendingPathComponent(markerName)
            let markerURL = fm.fileExists(atPath: currentMarker.path) ? currentMarker : existingFolder.appendingPathComponent(".keycat-sha256.json")
            guard try mirrorType(markerURL) == .typeRegular else { throw fileArchiveError("归档校验清单无效") }
            let marker = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: markerURL))
            for (entry, root) in zip(entries, roots(existingFolder)) {
                guard try mirrorType(root.deletingLastPathComponent()) == .typeDirectory,
                      marker["archive-\(entry.ordinal)"] == entry.digest,
                      marker["tree-\(entry.ordinal)"] == (try treeFingerprint(root)) else { throw fileArchiveError("独立原件已修改或损坏；SQLite 仍保留，请移走该原件目录后重新导出") }
            }
            // Move the previously verified V21–V23 directory, never delete its contents.
            if existingFolder != folder { try fm.moveItem(at: existingFolder, to: folder) }
            return roots(folder)
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = parent.appendingPathComponent(".deskcat-pending-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
        var marker = [String: String]()
        for entry in entries {
            let archive = stage.appendingPathComponent(".stream-\(entry.ordinal).tar")
            try writeArchiveStream(db, id: id, entry: entry, target: archive)
            let destination = stage.appendingPathComponent(slot(entry.ordinal), isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xf", archive.path, "-C", destination.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw fileArchiveError("原件解包失败，SQLite 归档仍保留") }
            let root = destination.appendingPathComponent(entry.name)
            marker["archive-\(entry.ordinal)"] = entry.digest
            marker["tree-\(entry.ordinal)"] = try treeFingerprint(root)
            try fm.removeItem(at: archive)
        }
        try JSONEncoder().encode(marker).write(to: stage.appendingPathComponent(markerName), options: .atomic)
        try fm.moveItem(at: stage, to: folder)
        return roots(folder)
    }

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
                try fileArchiveSchema(db)
                return try body(db)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func add(_ clip: CatClip, observedMS: Int64, completion: @escaping @MainActor (Result<Bool, Error>) -> Void) {
        work({ [self] db in
            try exec(db, "BEGIN IMMEDIATE")
            var committed = false
            defer { if !committed { try? exec(db, "ROLLBACK") } }
            let stmt = try prepare(db, "INSERT INTO clips(id,created_ms,kind,format,preview,payload) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(stmt) }
            let clipID = UUID().uuidString
            bind(stmt, 1, clipID)
            sqlite3_bind_int64(stmt, 2, observedMS)
            bind(stmt, 3, clip.kind); bind(stmt, 4, clip.format); bind(stmt, 5, clip.preview)
            _ = clip.payload.withUnsafeBytes { sqlite3_bind_blob(stmt, 6, $0.baseAddress, Int32($0.count), transient) }
            try step(stmt)
            var captureFailure: String?
            if clip.kind == "files" {
                try exec(db, "SAVEPOINT capture_file_archive")
                do {
                    try archiveFileSelection(db, id: clipID, payload: clip.payload)
                    try exec(db, "RELEASE capture_file_archive")
                } catch {
                    try exec(db, "ROLLBACK TO capture_file_archive")
                    try exec(db, "RELEASE capture_file_archive")
                    captureFailure = error.localizedDescription
                }
            }
            try exec(db, "COMMIT"); committed = true

            do {
                if DeskCatFeatures.enabled(.clipboardMirror) {
                    try exportOriginal(db, id: clipID)
                    if clip.kind == "files" && captureFailure == nil {
                        _ = try materializeFileArchives(db, id: clipID, createdMS: observedMS)
                    }
                }
            } catch {
                throw CatLibraryError.message(
                    "SQLite 已保存，但原件导出失败：" +
                    error.localizedDescription
                )
            }
            if let captureFailure {
                throw CatLibraryError.message("仅保存文件路径，文件本体归档失败：" + captureFailure)
            }

            return true
        }, completion: completion)
    }
    func list(completion: @escaping @MainActor (Result<[[String: Any]], Error>) -> Void) {
        work({ [self] db in
            let stmt = try prepare(db, "SELECT id,created_ms,kind,preview,favorite,length(payload)+COALESCE((SELECT SUM(byte_count) FROM clip_file_archives WHERE clip_id=clips.id),0),EXISTS(SELECT 1 FROM clip_file_archives WHERE clip_id=clips.id),EXISTS(SELECT 1 FROM clip_legacy_recovery WHERE clip_id=clips.id AND archived_count>0 AND archived_count<source_count) FROM clips ORDER BY favorite DESC,created_ms DESC,id DESC")
            defer { sqlite3_finalize(stmt) }
            var rows = [[String: Any]]()
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW {
                rows.append(["id": text(stmt, 0), "time": sqlite3_column_int64(stmt, 1), "kind": text(stmt, 2), "preview": text(stmt, 3), "favorite": sqlite3_column_int(stmt, 4) == 1, "bytes": sqlite3_column_int64(stmt, 5), "fileArchived": sqlite3_column_int(stmt, 6) == 1, "fileArchivePartial": sqlite3_column_int(stmt, 7) == 1])
                rc = sqlite3_step(stmt)
            }
            guard rc == SQLITE_DONE else { throw CatLibraryError.message("读取历史失败") }
            return rows
        }, completion: completion)
    }
    func get(_ id: String, completion: @escaping @MainActor (Result<CatClip, Error>) -> Void) {
        work({ [self] db in
            let stmt = try prepare(db, "SELECT kind,format,preview,payload,created_ms FROM clips WHERE id=?")
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 3) else { throw CatLibraryError.message("该历史记录已不存在") }
            let length = Int(sqlite3_column_bytes(stmt, 3))
            guard length > 0, length <= 50 * 1024 * 1024 else { throw CatLibraryError.message("记录大小无效") }
            let kind = text(stmt, 0)
            let format = text(stmt, 1), preview = text(stmt, 2)
            if kind == "files", let urls = try materializeFileArchives(db, id: id, createdMS: sqlite3_column_int64(stmt, 4)) {
                return CatClip(kind: kind, format: format, preview: preview, payload: try JSONEncoder().encode(urls.map(\.absoluteString)))
            }
            return CatClip(kind: kind, format: format, preview: preview, payload: Data(bytes: bytes, count: length))
        }, completion: completion)
    }
    func change(_ action: String, id: String, completion: @escaping @MainActor (Result<Bool, Error>) -> Void) {
        work({ [self] db in
            let originalPaths = try originalsForDeletion(
                db,
                action: action,
                id: id
            )

            if action == "delete" || action == "clear" || action == "clearAll" {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: originalsRoot.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else {
                    throw CatLibraryError.message("外置原件目录不可用，未删除数据库记录")
                }
            }
            switch action {
            case "favorite":
                let stmt = try prepare(db, "UPDATE clips SET favorite=1-favorite WHERE id=? AND (favorite=1 OR (SELECT COUNT(*) FROM clips WHERE favorite=1)<99999999999999999)")
                defer { sqlite3_finalize(stmt) }
                bind(stmt, 1, id); try step(stmt)
                guard sqlite3_changes(db) > 0 else { throw CatLibraryError.message("收藏上限为 99999999999999999 条，或记录已不存在") }
            case "delete":
                let stmt = try prepare(db, "DELETE FROM clips WHERE id=?")
                defer { sqlite3_finalize(stmt) }
                bind(stmt, 1, id); try step(stmt)
            case "clear": try exec(db, "DELETE FROM clips WHERE favorite=0")
            case "clearAll": try exec(db, "DELETE FROM clips")
            default: throw CatLibraryError.message("不支持的操作")
            }
            if action == "clear" || action == "clearAll" || action == "delete" {
                // Best effort cleanup; snapshots or other OS backups are separate.
                _ = sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)

                let fm = FileManager.default
                var failed = 0

                for path in originalPaths {
                    if fm.fileExists(atPath: path.path) {
                        do {
                            try fm.removeItem(at: path)
                        } catch {
                            failed += 1
                            NSLog(
                                "DeskCat original deletion failed: %@",
                                error.localizedDescription
                            )
                        }
                    }
                }

                if failed > 0 {
                    throw CatLibraryError.message(
                        "数据库记录已删除，但部分原件删除失败，请手动检查"
                    )
                }
            }
            return true
        }, completion: completion)
    }
}

@MainActor
final class DeskCatArchiveController {
    private weak var app: AppDelegate?
    private let defaults = UserDefaults.standard
    private lazy var library: CatClipboardLibrary? = app.map { CatClipboardLibrary(url: $0.supportFile("DeskCatClipboard.sqlite")) }
    private var ignoredRevision: Int?
    private var timer: Timer?
    private var busy = false
    private var backupMessage = ""
    private var libraryMessage = ""
    private let backupBookmark = "deskcatArchiveFolderBookmark"
    private let autoKey = "deskcatArchiveAutomatic"
    private let historyKey = "deskcatClipboardHistoryEnabled"
    private let categoryKeys = ["text": "deskcatClipboardHistoryText", "files": "deskcatClipboardHistoryFiles", "image": "deskcatClipboardHistoryImages"]

    init(app: AppDelegate) { self.app = app }
    private var originalsBackfillStarted = false

    private func startOriginalBackfill() {

        guard DeskCatFeatures.enabled(.clipboardMirror), !originalsBackfillStarted,
              let app,
              !app.privacy,
              FileManager.default.fileExists(
                atPath: app.supportFile(
                    "DeskCatClipboard.sqlite"
                ).path
              )
        else {
            return
        }

        originalsBackfillStarted = true

        library?.backfillOriginals { [weak self] result in

            switch result {

            case .success(let count):
                NSLog(
                    "DeskCat original files verified: %d",
                    count
                )

            case .failure(let error):

                self?.libraryMessage =
                    error.localizedDescription

                NSLog(
                    "DeskCat original backfill: %@",
                    error.localizedDescription
                )
            }
        }
    }

    func start() {
        schedule()
        startOriginalBackfill()
    }

    func refreshOptionalPolicy() {
        if !DeskCatFeatures.enabled(.clipboardMirror) { originalsBackfillStarted = false }
        start()
    }

    private func report(_ result: [String: Any]) { app?.stats.archiveResult(result) }
    private func replyBackup() {
        report(["page": "backup", "busy": busy, "message": backupMessage,
                "folder": defaults.string(forKey: "deskcatArchiveFolderPath") ?? "",
                "automatic": defaults.bool(forKey: autoKey),
                "lastBackup": defaults.double(forKey: "deskcatArchiveLastBackup")])
    }
    private func replyClipboard() {
        startOriginalBackfill()
        let enabled = defaults.bool(forKey: historyKey)
        let types = categoryKeys.mapValues { defaults.bool(forKey: $0) }
        let state: [String: Any] = ["page": "clipboard", "enabled": enabled, "types": types, "message": libraryMessage]
        // An untouched installation must not create a clipboard database.
        guard let app, FileManager.default.fileExists(atPath: app.supportFile("DeskCatClipboard.sqlite").path) || enabled else {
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
        guard DeskCatFeatures.allowsClipboard(kind), defaults.bool(forKey: historyKey),
              let key = categoryKeys[kind], defaults.bool(forKey: key),
              app?.privacy == false, ignoredRevision != revision else { return }
        let observedMS = Int64(Date().timeIntervalSince1970 * 1000)
        // Allow HUD/animation to be dispatched first. Recheck consent/revision.
        DispatchQueue.main.async { [weak self] in
            self?.captureNow(kind, pasteboard: pasteboard, revision: revision, observedMS: observedMS)
        }
    }
    private func captureNow(_ kind: String, pasteboard pb: NSPasteboard, revision: Int, observedMS: Int64) {
        guard DeskCatFeatures.allowsClipboard(kind), app?.privacy == false, defaults.bool(forKey: historyKey),
              let key = categoryKeys[kind], defaults.bool(forKey: key),
              pb.changeCount == revision, ignoredRevision != revision else { return }
        let denied = Set(["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"])
        let advertised = (pb.types ?? []).map(\.rawValue) + (pb.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
        guard denied.isDisjoint(with: advertised) else { return }
        let clip: CatClip?
        switch kind {
        case "text":
            if let text = pb.string(forType: .string), !text.isEmpty, text.utf8.count <= 20 * 1024 * 1024 {
                clip = CatClip(kind: kind, format: "public.utf8-plain-text", preview: String(text.prefix(400)), payload: Data(text.utf8))
            } else { clip = nil }
        case "files":
            let urls = (pb.pasteboardItems ?? []).compactMap { item -> URL? in
                guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL else { return nil }
                return url
            }
            if !urls.isEmpty,
               let bytes = try? JSONSerialization.data(withJSONObject: urls.map(\.absoluteString)), bytes.count <= 1_048_576 {
                clip = CatClip(kind: kind, format: "public.file-url", preview: String(urls.map(\.lastPathComponent).joined(separator: "、").prefix(400)), payload: bytes)
            } else { clip = nil }
        case "image":
            let types = ["public.png", "public.jpeg", "public.heic", "public.heif", "public.tiff", "public.webp", "com.compuserve.gif"]
            if let format = types.first(where: { advertised.contains($0) }),
               let bytes = pb.data(forType: NSPasteboard.PasteboardType(format)), !bytes.isEmpty, bytes.count <= 50 * 1024 * 1024 {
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
        guard DeskCatFeatures.enabled(.autoBackup), defaults.bool(forKey: autoKey), defaults.data(forKey: backupBookmark) != nil else { return }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backupNow() }
        }
        RunLoop.main.add(t, forMode: .common); timer = t
        if Date().timeIntervalSince1970 - defaults.double(forKey: "deskcatArchiveLastBackup") > 3600 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, DeskCatFeatures.enabled(.autoBackup), self.defaults.bool(forKey: self.autoKey) else { return }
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
            defaults.set(data, forKey: backupBookmark); defaults.set(url.path, forKey: "deskcatArchiveFolderPath")
            defaults.set(0.0, forKey: "deskcatArchiveLastBackup")
            backupMessage = "文件夹已选择，尚未创建备份。"
            schedule(); replyBackup()
        } catch { backupMessage = error.localizedDescription; replyBackup() }
    }
    private func deviceID() -> String {
        if let id = defaults.string(forKey: "deskcatArchiveDeviceID"), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString; defaults.set(id, forKey: "deskcatArchiveDeviceID"); return id
    }
    private func backupNow() {
        guard DeskCatFeatures.enabled(.backup), !busy, let app else { return }
        let root: URL
        do { root = try folderURL() } catch { backupMessage = error.localizedDescription; replyBackup(); return }
        busy = true; backupMessage = "正在生成一致性快照…"; replyBackup()
        let target = root.appendingPathComponent("DeskCat Backups", isDirectory: true)
            .appendingPathComponent(deviceID(), isDirectory: true).appendingPathComponent("DeskCatBackup.sqlite")
        let fallback = app.memoryJSON
        func write(_ memory: String) {
            app.inputStatistics.archiveBackup(to: target, scope: root, memory: memory) { [weak self] result in
                guard let self else { return }; self.busy = false
                switch result {
                case .success:
                    self.defaults.set(Date().timeIntervalSince1970, forKey: "deskcatArchiveLastBackup")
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
        guard DeskCatFeatures.enabled(.restoreBackup), !busy, let app else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .database]; panel.message = "选择 DeskCatBackup.sqlite 快照"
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
        guard DeskCatFeatures.enabled(.csvExport), !busy, let app else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "DeskCatStatistics.csv"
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
            guard DeskCatFeatures.enabled(.databaseIntegrity), !busy, let app else { return }
            busy = true; replyBackup()
            app.inputStatistics.archiveIntegrity { [weak self] result in
                guard let self else { return }; self.busy = false
                switch result {
                case .success(let status): self.backupMessage = status == "ok" ? "SQLite 完整性检查：ok" : "完整性检查未通过：" + status
                case .failure(let error): self.backupMessage = error.localizedDescription
                }
                self.replyBackup()
            }
        case "reveal": if DeskCatFeatures.enabled(.databaseReveal), let app { NSWorkspace.shared.activateFileViewerSelecting([app.supportFile("DeskCatStatistics.sqlite")]) }
        case "clipboardStatus": replyClipboard()
        case "clipboardEnabled":
            let on = request["enabled"] as? Bool ?? false
            if on && !defaults.bool(forKey: historyKey) && !confirm("启用本地剪贴板历史？", "历史可能含密码、密钥、私密图片和文件路径。只启用你允许保存的类型；系统敏感标记只能尽力识别。历史默认不参与备份，不会上传。") { replyClipboard(); return }
            defaults.set(on, forKey: historyKey); replyClipboard()
        case "clipboardType":
            guard let kind = request["kind"] as? String, let key = categoryKeys[kind] else { return }
            defaults.set(request["enabled"] as? Bool ?? false, forKey: key); replyClipboard()
        case "recopy":
            guard DeskCatFeatures.enabled(.clipboardOperations) else { return }
            if let id = request["id"] as? String { recopy(id) }
        case "favorite", "delete", "clear", "clearAll":
            guard DeskCatFeatures.enabled(.clipboardOperations) else { return }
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
