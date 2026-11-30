import Cocoa
import CoreGraphics

// Optional, game-scoped keyboard fallback. No virtual controller, daemon or SDL dependency.
@MainActor
final class NintendoGameKeyboard {
    static let marker: Int64 = 0x4B4341544A4F59
    private static let bindings: [String:Int] = [
        "B":6, "Y":7, "A":0, "X":2, // jump Z, attack X, bind A, Needolin D
        "L":48, "R":3, "ZL":1, "ZR":8, // map Tab, skill F, harpoon S, sprint C
        "+":53, "-":34, "R3":9, // pause Esc, inventory I, challenge V
        "Left":123, "Right":124, "Down":125, "Up":126,
        "GL":7, "GR":6, "C":46 // attack, jump, full map M
    ]
    private var sent = Set<Int>()
    private var target: pid_t?
    private var armed = false
    private var x = 0, y = 0

    static var permitted: Bool { CGPreflightPostEventAccess() }
    static func requestPermission() { _ = CGRequestPostEventAccess() }

    private static func gamePID() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !app.isTerminated else { return nil }
        // Match the actual Steam game directory or exact app/executable name.
        let urls = [app.bundleURL, app.executableURL].compactMap { $0 }
        let normalize: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        let allowed = ["hollowknightsilksong","silksong"]
        let matches = urls.contains { url in
            let parts = url.pathComponents
            if let i = parts.firstIndex(where: { $0.lowercased() == "steamapps" }),
               parts.count > i+2, parts[i+1].lowercased() == "common",
               allowed.contains(normalize(parts[i+2])) { return true }
            return allowed.contains(normalize(url.deletingPathExtension().lastPathComponent))
        }
        return matches ? app.processIdentifier : nil
    }

    private func post(_ key: Int, down: Bool, pid: pid_t) -> Bool {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down) else { return false }
        event.setIntegerValueField(.eventSourceUserData,value:Self.marker)
        // Target the game process, never the currently focused unrelated application.
        event.postToPid(pid)
        return true
    }

    func releaseAll() {
        if let pid = target, NSRunningApplication(processIdentifier:pid)?.isTerminated == false {
            for key in sent.sorted() { _ = post(key,down:false,pid:pid) }
        }
        sent.removeAll(); target = nil; armed = false; x = 0; y = 0
    }

    private func direction(_ value: Double, prior: Int) -> Int {
        if value >= 0.45 { return 1 }
        if value <= -0.45 { return -1 }
        if prior == 1 && value >= 0.30 { return 1 }
        if prior == -1 && value <= -0.30 { return -1 }
        return 0
    }

    static func mappedButton(_ button: String, swapAB: Bool, swapXY: Bool) -> String {
        switch button {
        case "A" where swapAB: return "B"
        case "B" where swapAB: return "A"
        case "X" where swapXY: return "Y"
        case "Y" where swapXY: return "X"
        default: return button
        }
    }

    func update(enabled: Bool, connected: Bool, buttons: Set<String>, axes: [Double], swapAB: Bool, swapXY: Bool) {
        guard enabled, connected, Self.permitted, let pid = Self.gamePID() else {
            if target != nil { releaseAll() }
            return
        }
        if target != pid { releaseAll(); target = pid }
        guard axes.count == 4 else { releaseAll(); return }
        x = direction(axes[0],prior:x); y = direction(axes[1],prior:y)
        var desired = Set(buttons.compactMap { Self.bindings[Self.mappedButton($0,swapAB:swapAB,swapXY:swapXY)] })
        if x < 0 { desired.insert(123) }; if x > 0 { desired.insert(124) }
        if y < 0 { desired.insert(125) }; if y > 0 { desired.insert(126) }
        // After gaining focus/reconnecting, require a neutral controller before sending keys.
        guard armed else { if desired.isEmpty { armed = true }; return }
        for key in sent.subtracting(desired).sorted() {
            if post(key,down:false,pid:pid) { sent.remove(key) }
        }
        for key in desired.subtracting(sent).sorted() {
            if post(key,down:true,pid:pid) { sent.insert(key) }
        }
    }
}
