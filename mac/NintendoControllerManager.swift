import Foundation
import WebKit

// All public calls and event delivery must run on the main thread.
// Helper is bundled in Contents/MacOS, not downloaded or executed from PATH.
final class NintendoControllerManager {
    private struct Message: Decodable { let kind: String; let device: String?; let hex: String? }
    private var monitor: Process?, activation: Process?, pipe: Pipe?, timer: Timer?
    private var generation = UUID(), data = Data()
    private var device: String?, connected = Set<String>(), attempted = false
    private var attachedAt = 0.0, lastReport: Double?, state: NintendoUSB09State?
    private var axesDirty = false, announced = false
    private var useOJD = false
    private var passiveUSB = false
    var calibration = NintendoStickCalibration()
    var onEvent: (([String: Any]) -> Void)?
    // Wire to existing statistics privacy gates; only physical new down edges arrive here.
    var onButtonDown: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start(ojd: Bool = false, passive: Bool = false) {
        precondition(Thread.isMainThread)
        guard monitor == nil else { return }
        let token = UUID(); generation = token
        guard let root = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        let process = Process(), output = Pipe()
        useOJD = ojd
        passiveUSB = !ojd && passive
        if ojd {
            let cli = "/usr/local/bin/ojd"
            guard FileManager.default.isExecutableFile(atPath: cli) else {
                onDiagnostic?("OJD CLI not installed at /usr/local/bin/ojd"); return
            }
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["controller","watch","--all","--json","--timeout","5"]
            onDiagnostic?("OJD input subscription; native HID and USB activation disabled")
        } else {
            process.executableURL = root.appendingPathComponent("NintendoHIDStream")
            if passiveUSB { onDiagnostic?("Steam direct experiment: shared HID observer only; USB activation disabled") }
        }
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
        }
    }
    private func readerEnded() {
        let retry = useOJD, passive = passiveUSB
        stop()
        let token = generation
        if retry || passive {
            DispatchQueue.main.asyncAfter(deadline: .now()+3) { [weak self] in
                guard let self = self, self.generation == token else { return }
                self.start(ojd:retry,passive:passive)
            }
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
            if useOJD {
                if let event = try? JSONDecoder().decode(NintendoOJDWatch.self,from:line) { receiveOJD(event) }
            } else if let m = try? JSONDecoder().decode(Message.self, from: line) { receive(m) }
        }
        if data.count > 8192 { data.removeAll(); onDiagnostic?("Malformed helper output") }
    }
    private func receive(_ m: Message) {
        guard let id = m.device else { return }
        switch m.kind {
        case "connected":
            connected.insert(id)
            if device == nil { select(id) }
        case "disconnected":
            connected.remove(id)
            if device == id { resetDevice(); device = nil; if let next = connected.sorted().first { select(next) } }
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
    private func receiveOJD(_ event: NintendoOJDWatch) {
        let object = event.object
        guard object.isNintendoUSB else { return }
        let id = object.id
        switch event.type {
        case "ADDED":
            connected.insert(id)
            if device == nil { select(id) }
        case "DELETED":
            connected.remove(id)
            if device == id {
                resetDevice(); device = nil
                if let next = connected.sorted().first { select(next) }
            }
        case "MODIFIED":
            connected.insert(id)
            if device == nil { select(id) }
            guard device == id, let input = object.input else { return }
            if input.connection?.isConnected == false { resetDevice(); return }
            accept(input.state(previousMask:state?.mask))
        default: break
        }
    }
    private func accept(_ next: NintendoUSB09State) {
        lastReport = now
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
        device = id; attachedAt = now; attempted = false; lastReport = nil
    }
    private func resetDevice() {
        if announced { emit(["kind":"disconnected"]) }
        state = nil; lastReport = nil; axesDirty = false; announced = false
    }
    private func tick() {
        guard device != nil else { return }
        // OJD emits changes only; unchanged or held controls are not a timeout.
        if !useOJD, let last = lastReport, now-last > 1.5 {
            resetDevice(); attempted = true
            onDiagnostic?("Input timed out; waiting for reports or reconnection")
        }
        if !useOJD && !passiveUSB && lastReport == nil && !attempted && now-attachedAt > 1 && connected.count == 1 && activation == nil {
            attempted = true; activate()
        }
        if axesDirty, let s = state {
            axesDirty = false; emit(["kind":"sticks", "raw":s.axes, "axes":calibration.normalized(s.axes)])
        }
    }
    private func activate() {
        guard let root = Bundle.main.executableURL?.deletingLastPathComponent() else { return }
        let p = Process(); p.executableURL = root.appendingPathComponent("NintendoUSBInterface1")
        p.arguments = ["--activate-hid-once"]
        p.standardOutput = FileHandle.standardError; p.standardError = FileHandle.standardError
        p.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.activation === ended else { return }
                self.activation = nil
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
        webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('keycat-controller', {detail: \(json)}))", completionHandler: nil)
    }
}
