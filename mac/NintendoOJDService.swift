import Foundation

// Control the separately installed, signed OJD app through its documented CLI.
// No shell, no PATH search, no downloaded executable, no signing modification.
enum NintendoOJDAction: String {
    case start, stop, status, claim, release, steam, apple, generic
    var command: [String]? {
        switch self {
        case .start: return ["service","start"]
        case .stop: return ["service","stop"]
        case .status: return nil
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
    static func execute(_ action: NintendoOJDAction) -> String {
        guard installed else { return "未找到 /usr/local/bin/ojd。请安装官方签名版 OJD，并在 OJD 设置中安装 CLI。" }
        func call(_ arguments: [String]) -> (Int32,String) {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath:cli)
            process.arguments = arguments + ["--timeout","5","--no-color"]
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
        func append(_ args: [String]) {
            let (code, output) = call(args)
            lines.append("$ ojd " + args.joined(separator:" ") + "\n" + output + "\n[exit \(code)]")
        }
        if let command = action.command { append(command) }
        append(["status"])
        if action != .stop {
            append(["virtual","show"])
            append(["controller","show","057E:2069"])
        }
        return lines.joined(separator:"\n\n")
    }
}
