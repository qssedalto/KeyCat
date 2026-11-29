import Foundation

// Control the separately installed, signed OJD app through its documented CLI.
// No shell, no PATH search, no downloaded executable, no signing modification.
enum NintendoOJDAction: String {
    case start, stop, status, claim, release, steam, apple, generic, steamNative, applyMapping, deactivateMapping
    var command: [String]? {
        switch self {
        case .start: return ["service","start"]
        case .stop: return ["service","stop"]
        case .status, .steamNative, .applyMapping, .deactivateMapping: return nil
        case .claim: return ["controller","claim","057E:2069"]
        case .release: return ["controller","release","057E:2069"]
        case .steam: return ["virtual","set","sdl-compatible","057E:2069"]
        case .apple: return ["virtual","set","game-controller-compatible","057E:2069"]
        case .generic: return ["virtual","set","generic","057E:2069"]
        }
    }
}

enum NintendoOJDService {
    static let cli = "/usr/local/bin/ojd"
    static var installed: Bool { FileManager.default.isExecutableFile(atPath:cli) }

    // Call only on a background queue. CLI requests have a bounded 5s timeout.
    static func execute(_ action: NintendoOJDAction, mappingID: UUID, letters: Bool, extras: [String:String]) -> (text: String, success: Bool) {
        guard installed else { return ("未找到 /usr/local/bin/ojd。请安装官方签名版 OJD，并在 OJD 设置中安装 CLI。",false) }
        func call(_ arguments: [String]) -> (Int32,String) {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath:cli)
            process.arguments = arguments + ["--timeout","5","--no-color","--no-input"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            do {
                try process.run()
                // Drain before wait to avoid pipe-buffer deadlock.
                let bytes = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let string = String(decoding:bytes.prefix(32000),as:UTF8.self)
                return (process.terminationStatus,string.trimmingCharacters(in:.whitespacesAndNewlines))
            } catch {
                return (-1,"启动失败：\(error.localizedDescription)")
            }
        }
        var lines: [String] = []
        @discardableResult func append(_ args: [String]) -> Bool {
            let (code, output) = call(args)
            lines.append("$ ojd " + args.joined(separator:" ") + "\n" + output + "\n[exit \(code)]")
            return code == 0
        }
        var ok = true
        if action == .steamNative {
            ok = append(["service","start"]) && append(["virtual","set","game-controller-compatible","057E:2069"])
        } else if action == .applyMapping {
            // Validate the entire replacement before importing; no partial edits to other profiles.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KeyCat-OJD-"+UUID().uuidString,isDirectory:true)
            defer { try? FileManager.default.removeItem(at:dir) }
            do {
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                let file = dir.appendingPathComponent("profile.json")
                let doc = NintendoOJDMapping.document(id:mappingID,letters:letters,extras:extras)
                try JSONSerialization.data(withJSONObject:doc,options:[.sortedKeys,.prettyPrinted]).write(to:file,options:.atomic)
                ok = append(["profile","validate",file.path]) &&
                     append(["profile","import",file.path]) &&
                     append(["profile","activate",mappingID.uuidString])
                if ok { lines.append("KeyCat 映射已激活；其他配置未删除。") }
            } catch { ok = false; lines.append("配置文件失败：\(error.localizedDescription)") }
        } else if action == .deactivateMapping {
            ok = append(["profile","deactivate",mappingID.uuidString])
        } else if let command = action.command { ok = append(command) }
        if action == .applyMapping || action == .deactivateMapping {
            append(["profile","list"])
        } else {
            append(["status"])
            if action != .stop {
                append(["virtual","show"])
                append(["controller","show","057E:2069"])
            }
        }
        return (lines.joined(separator:"\n\n"),ok)
    }
}
