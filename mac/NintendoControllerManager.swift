import Foundation
import WebKit

// All public calls and event delivery must run on the main thread.
// Helper is bundled in Contents/MacOS, not downloaded or executed from PATH.
final class NintendoControllerManager {
    private struct Message: Decodable { let kind: String; let device: String?; let hex: String? }
    private var monitor: Process?, activation: Process?, pipe: Pipe?, timer: Timer?
    private var generation = UUID(), data = Data()
    private var device: String?, connected = Set<String>()
    // Registry IDs identify each attachment; keep the activation guard across reader restarts.
    private var attemptedDevice: String?
    private var activationFailures = 0
    private var nextActivationCheck = 0.0
    private var attachedAt = 0.0, lastReport: Double?, state: NintendoUSB09State?
    private var axesDirty = false, announced = false
    var calibration = NintendoStickCalibration()
    // Router grants USB initialization only when OJD has been confirmed stopped.
    var allowActivation = false
    var onEvent: (([String: Any]) -> Void)?
    // Wire to existing statistics privacy gates; only physical new down edges arrive here.
    var onButtonDown: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start() {
        precondition(Thread.isMainThread)
        guard monitor == nil else { return }
        let token = UUID(); generation = token
        guard let root = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        let process = Process(), output = Pipe()
        process.executableURL = root.appendingPathComponent("NintendoHIDStream")
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.generation == token else { return }
                if chunk.isEmpty { self.readerEnded(); return }
                self.consume(chunk)
            }
        }
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.generation == token else { return }
                self.onDiagnostic?("Controller reader exited: \(p.terminationStatus)")
                self.readerEnded()
            }
        }
        do {
            try process.run(); monitor = process; pipe = output
            let t = Timer(timeInterval: 1.0/60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common); timer = t
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            onDiagnostic?("HID helper launch failed: \(error)")
            readerEnded()
        }
    }
    private func readerEnded(delay: TimeInterval = 3) {
        stop()
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now()+delay) { [weak self] in
            guard let self = self, self.generation == token else { return }
            self.start()
        }
    }
    func stop() {
        precondition(Thread.isMainThread)
        generation = UUID(); timer?.invalidate(); timer = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let p = monitor, p.isRunning { p.terminate() }
        // Do not interrupt a verified one-shot USB request mid-transaction. Its timeout is bounded.
        monitor = nil; pipe = nil; data.removeAll(); connected.removeAll()
        resetDevice(); device = nil
    }
    private func consume(_ chunk: Data) {
        data.append(chunk)
        while let end = data.firstIndex(of: 10) {
            let line = Data(data[..<end]); data.removeSubrange(...end)
            if let m = try? JSONDecoder().decode(Message.self, from: line) { receive(m) }
        }
        if data.count > 8192 { data.removeAll(); onDiagnostic?("Malformed helper output") }
    }
    private func receive(_ m: Message) {
        guard let id = m.device else { return }
        switch m.kind {
        case "openFailed":
            if device == nil {
                onDiagnostic?("Shared HID open failed; retrying")
                readerEnded()
            }
        case "connected":
            connected.insert(id)
            if device == nil { select(id) }
        case "disconnected":
            connected.remove(id)
            if attemptedDevice == id { attemptedDevice = nil; activationFailures = 0; nextActivationCheck = 0 }
            if device == id {
                resetDevice(); device = nil
                if let next = connected.sorted().first { select(next) }
                else {
                    // Rebuild the HID manager after removal rather than relying on a stale callback registration.
                    onDiagnostic?("USB removed; rebuilding shared HID observer")
                    readerEnded(delay:0.5)
                }
            }
        case "report":
            guard device == id, let hex = m.hex, hex.utf8.count == 128 else { return }
            let chars = Array(hex.utf8)
            func nibble(_ c: UInt8) -> UInt8? {
                if c >= 48 && c <= 57 { return c-48 }; if c >= 97 && c <= 102 { return c-87 }; return nil
            }
            var bytes: [UInt8] = []; bytes.reserveCapacity(64)
            for i in stride(from: 0, to: 128, by: 2) {
                guard let a = nibble(chars[i]), let b = nibble(chars[i+1]) else { return }; bytes.append(a*16+b)
            }
            guard let next = NintendoUSB09State.decode(bytes) else { return }
            accept(next)
        default: break
        }
    }
    private func accept(_ next: NintendoUSB09State) {
        lastReport = now
        // Valid reports cancel pending initialization; do not write to a healthy stream.
        attemptedDevice = device; activationFailures = 0; nextActivationCheck = now+2
        if let old = state {
            for edge in next.edges(from: old.mask) {
                emit(["kind":"button", "name":edge.name, "down":edge.down])
                if edge.down { onButtonDown?(edge.name) }
            }
        } else {
            // A held button at attachment is a snapshot, not a counted physical edge.
            announced = true; emit(["kind":"connected"])
            emit(["kind":"snapshot", "buttons":next.buttons])
        }
        state = next; axesDirty = true
    }
    private func select(_ id: String) {
        device = id; attachedAt = now; lastReport = nil
        if attemptedDevice != id {
            attemptedDevice = id; activationFailures = 0; nextActivationCheck = now+2
        }
    }
    private func resetDevice() {
        if announced { emit(["kind":"disconnected"]) }
        state = nil; lastReport = nil; axesDirty = false; announced = false
    }
    private func tick() {
        guard let id = device else { return }
        if let last = lastReport, now-last > 1.5 {
            resetDevice()
            attachedAt = now; nextActivationCheck = now+1
            onDiagnostic?("Input timed out; waiting briefly for valid HID reports")
        }
        if lastReport == nil {
            if now-attachedAt >= 8 && activation == nil {
                onDiagnostic?("No valid HID reports for 8 seconds; rebuilding shared observer")
                readerEnded(delay:1)
                return
            }
            // Steam may enumerate the device without initializing USB report 0x09.
            // The helper refuses exclusive owners, opens only interface 1 without seize,
            // and verifies the single known activation response before closing.
            if allowActivation && now >= nextActivationCheck && attemptedDevice == id && activationFailures < 2 && connected.count == 1 && activation == nil {
                activationFailures += 1; nextActivationCheck = now+4
                activate()
            }
        }
        if axesDirty, let s = state {
            axesDirty = false; emit(["kind":"sticks", "raw":s.axes, "axes":calibration.normalized(s.axes)])
        }
    }
    private func activate() {
        guard let root = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        let requestedDevice = device
        let p = Process(); p.executableURL = root.appendingPathComponent("NintendoUSBInterface1")
        p.arguments = ["--activate-hid-once"]
        p.standardOutput = FileHandle.standardError; p.standardError = FileHandle.standardError
        p.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.activation === ended else { return }
                self.activation = nil
                // Never retry a successful command for an attachment unless a valid
                // stream subsequently starts and later stalls. Wait for reports instead.
                if self.device == requestedDevice && ended.terminationStatus == 0 && self.lastReport == nil {
                    self.activationFailures = 2
                }
                self.onDiagnostic?("USB activation exit \(ended.terminationStatus); valid HID reports determine success")
            }
        }
        do { try p.run(); activation = p } catch { onDiagnostic?("USB activation launch failed: \(error)") }
    }
    private func emit(_ e: [String: Any]) { onEvent?(e) }
    func sendSnapshot() {
        precondition(Thread.isMainThread)
        guard let s = state else { emit(["kind":"disconnected"]); return }
        emit(["kind":"connected"]); emit(["kind":"snapshot", "buttons":s.buttons]); axesDirty = true
    }
    // Example bridge, invoke from onEvent. Existing WebKit loading/ready gates still apply.
    static func send(_ event: [String: Any], to webView: WKWebView) {
        guard let d = try? JSONSerialization.data(withJSONObject: event), let json = String(data:d,encoding:.utf8) else { return }
        webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('deskcat-controller', {detail: \(json)}))", completionHandler: nil)
    }
}
