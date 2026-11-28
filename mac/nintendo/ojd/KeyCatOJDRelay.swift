import Foundation
import Darwin

// Public OJD virtual-feed JSON contract, verified against upstream 7c152a67.
// No OJD code is embedded and no restricted entitlement is requested.
struct OJDFrame: Codable, Equatable {
    var buttons: [String]
    var dpad: [String]
    var axes: [String: Double]

    static let buttonMap: [String:String] = [
        "B": "South",
        "A": "East",
        "Y": "West",
        "X": "North",
        "L": "LeftShoulder",
        "R": "RightShoulder",
        "-": "Back",
        "+": "Start",
        "L3": "LeftStickClick",
        "R3": "RightStickClick",
        "Home": "Guide",
        "Capture": "Capture",
        "GL": "LeftPaddle1",
        "GR": "RightPaddle1",
        "C": "Auxiliary1"
    ]
    static let directionMap: [String:String] = [
        "Up": "DpadUp",
        "Down": "DpadDown",
        "Left": "DpadLeft",
        "Right": "DpadRight"
    ]
    static let axisNames = ["LeftStickX","LeftStickY","RightStickX","RightStickY"]
    static let neutral = make([], [0,0,0,0])

    static func make(_ pressed: Set<String>, _ input: [Double], nativeY: Bool = false) -> Self {
        var axes: [String:Double] = [:]
        for (i,name) in axisNames.enumerated() {
            let v = input.count == 4 && input[i].isFinite ? input[i] : 0
            let y = i % 2 == 1 && !nativeY ? -v : v
            // Quantize slightly to avoid flooding the downstream queue with tiny jitter.
            axes[name] = (max(-1,min(1,y))*1024).rounded()/1024
        }
        axes["LeftTrigger"] = pressed.contains("ZL") ? 1 : 0
        axes["RightTrigger"] = pressed.contains("ZR") ? 1 : 0
        var directions = pressed
        if pressed.contains("Up") && pressed.contains("Down") { directions.remove("Up"); directions.remove("Down") }
        if pressed.contains("Left") && pressed.contains("Right") { directions.remove("Left"); directions.remove("Right") }
        return Self(buttons: pressed.compactMap { buttonMap[$0] }.sorted(),
                    dpad: directions.compactMap { directionMap[$0] }.sorted(), axes: axes)
    }

    static func test() -> Bool {
        var ok = true
        func check(_ label: String, _ pass: Bool) {
            print("\(pass ? "PASS" : "FAIL") \(label)")
            ok = ok && pass
        }
        check("neutral", neutral.buttons.isEmpty && neutral.dpad.isEmpty && neutral.axes.values.allSatisfy{$0 == 0})
        for (physical, logical) in buttonMap.sorted(by:{$0.key < $1.key}) {
            check(physical, make([physical],[0,0,0,0]).buttons == [logical])
        }
        for (physical, logical) in directionMap.sorted(by:{$0.key < $1.key}) {
            check(physical, make([physical],[0,0,0,0]).dpad == [logical])
        }
        check("ZL", make(["ZL"],[0,0,0,0]).axes["LeftTrigger"] == 1)
        check("ZR", make(["ZR"],[0,0,0,0]).axes["RightTrigger"] == 1)
        let combo = make(["B","R","ZL","Up","Right"],[1,1,-1,-1])
        check("combo", combo.buttons == ["RightShoulder","South"] && combo.dpad == ["DpadRight","DpadUp"] &&
              combo.axes["LeftStickY"] == -1 && combo.axes["RightStickY"] == 1 && combo.axes["LeftTrigger"] == 1)
        check("opposite directions", make(["Up","Down","Left","Right"],[0,0,0,0]) == neutral)
        check("invalid axes", make([], [.nan,.infinity,0,0]) == neutral)
        check("native Y", make([], [0,1,0,-1],nativeY:true).axes["LeftStickY"] == 1)
        let encoder = JSONEncoder()
        check("JSON roundtrip", (try? JSONDecoder().decode(Self.self,from:encoder.encode(combo))) == combo)
        return ok
    }
}

private struct PhysicalMessage: Decodable {
    let kind: String
    let device: String?
    let hex: String?
    var state: NintendoUSB09State? {
        guard let hex, hex.utf8.count == 128 else { return nil }
        let chars = Array(hex.utf8)
        var bytes: [UInt8] = []
        func nibble(_ c: UInt8) -> UInt8? {
            if c >= 48 && c <= 57 { return c-48 }
            if c >= 97 && c <= 102 { return c-87 }
            if c >= 65 && c <= 70 { return c-55 }
            return nil
        }
        for i in stride(from:0,to:128,by:2) {
            guard let a = nibble(chars[i]), let b = nibble(chars[i+1]) else { return nil }
            bytes.append(a*16+b)
        }
        return NintendoUSB09State.decode(bytes)
    }
}

private enum RelayFailure: Error { case arguments, outputClosed, inputFailed, readerExited(Int32), readerPipeFailed(Int16) }

@main
struct KeyCatOJDRelay {
    static func main() {
        do { try run() } catch { fputs("OJD relay failed: \(error)\n",stderr); exit(1) }
    }
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--self-test"] { if !OJDFrame.test() { exit(1) }; return }
        guard args.isEmpty || args == ["--native-y"] else { throw RelayFailure.arguments }
        let nativeY = args.contains("--native-y")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let calibration = NintendoStickCalibration()
        let helper = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
            .deletingLastPathComponent().appendingPathComponent("NintendoHIDStream")
        let proc = Process(), pipe = Pipe()
        proc.executableURL = helper
        proc.standardOutput = pipe
        proc.standardError = FileHandle.standardError
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }
        let fd = pipe.fileHandleForReading.fileDescriptor
        // Never block behind a stalled downstream consumer or queue stale frames indefinitely.
        signal(SIGPIPE,SIG_IGN)
        let flags = fcntl(STDOUT_FILENO,F_GETFL)
        guard flags >= 0, fcntl(STDOUT_FILENO,F_SETFL,flags | O_NONBLOCK) >= 0 else { throw RelayFailure.outputClosed }
        func send(_ frame: OJDFrame) throws {
            var data = try encoder.encode(frame)
            data.append(10)
            let n = data.withUnsafeBytes { Darwin.write(STDOUT_FILENO,$0.baseAddress!,data.count) }
            guard n == data.count else { throw RelayFailure.outputClosed }
        }
        try send(.neutral)
        defer { try? send(.neutral) }
        var selected: String?, lastReport: Double?
        var pending = Data(), current = OJDFrame.neutral, sent = OJDFrame.neutral
        var lastSent = ProcessInfo.processInfo.systemUptime
        var lastNotice = lastSent
        var readerReady = false
        var attached = Set<String>()
        var buffer = [UInt8](repeating:0,count:4096)
        fputs("KeyCat OJD relay: waiting for shared USB 057E:2069 reports.\n",stderr)
        while true {
            // Check downstream even when the physical device is absent.
            var fds = [pollfd(fd:fd,events:Int16(POLLIN),revents:0),
                       pollfd(fd:STDOUT_FILENO,events:0,revents:0)]
            let result = fds.withUnsafeMutableBufferPointer { Darwin.poll($0.baseAddress,nfds_t($0.count),8) }
            if result < 0 { if errno == EINTR { continue }; throw RelayFailure.inputFailed }
            if fds[1].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { throw RelayFailure.outputClosed }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress!, $0.count) }
                if n == 0 { proc.waitUntilExit(); throw RelayFailure.readerExited(proc.terminationStatus) }
                if n < 0 { if errno == EINTR { continue }; throw RelayFailure.inputFailed }
                pending.append(contentsOf:buffer.prefix(n))
                while let end = pending.firstIndex(of:10) {
                    let line = Data(pending[..<end]); pending.removeSubrange(...end)
                    guard let msg = try? JSONDecoder().decode(PhysicalMessage.self,from:line) else { continue }
                    if msg.kind == "ready" { readerReady=true; fputs("HID_READER_READY\n",stderr); continue }
                    guard let id = msg.device else { continue }
                    if msg.kind == "connected" { attached.insert(id); fputs("HID_ATTACHED: \(id)\n",stderr) }
                    if msg.kind == "disconnected" { attached.remove(id) }
                    if msg.kind == "disconnected" && selected == id {
                        selected=nil; lastReport=nil; current = .neutral
                        fputs("PHYSICAL_DISCONNECTED\n",stderr)
                    } else if msg.kind == "report", let state = msg.state, selected == nil || selected == id {
                        if selected == nil { selected=id; fputs("PHYSICAL_ACTIVE\n",stderr) }
                        lastReport=ProcessInfo.processInfo.systemUptime
                        current=OJDFrame.make(Set(state.buttons),calibration.normalized(state.axes),nativeY:nativeY)
                    }
                }
                if pending.count > 8192 { pending.removeAll() }
            } else if fds[0].revents & Int16(POLLERR | POLLNVAL) != 0 {
                throw RelayFailure.readerPipeFailed(fds[0].revents)
            } else if fds[0].revents & Int16(POLLHUP) != 0 {
                proc.waitUntilExit(); throw RelayFailure.readerExited(proc.terminationStatus)
            }
            let now=ProcessInfo.processInfo.systemUptime
            if let last=lastReport,now-last > 0.25 {
                selected=nil; lastReport=nil; current = .neutral
                fputs("PHYSICAL_TIMEOUT: neutral\n",stderr)
            }
            if selected == nil && now-lastNotice >= 3 {
                fputs("WAITING: readerReady=\(readerReady) attached=\(attached.count); check USB reports, shared access and Input Monitoring.\n",stderr)
                lastNotice=now
            }
            // OJD plays a frame for >=8 ms. Sample newest state at <=100 Hz, no edge backlog.
            if current != sent && now-lastSent >= 0.010 {
                try send(current); sent=current; lastSent=now
            }
        }
    }
}
