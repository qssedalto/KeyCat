import Foundation
import CoreHID
import Darwin

private enum ProbeError: Error { case unsupportedReport, reportTooLarge, invalidArguments, createFailed }

private final class Delegate: HIDVirtualDeviceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest = VirtualGamepadReport.neutral

    func update(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        latest = data
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType,
                          id: HIDReportID?, data: Data) throws {
        // Input-only: never claim rumble, LED or feature-report support.
        throw ProbeError.unsupportedReport
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType,
                          id: HIDReportID?, maxSize: size_t) throws -> Data {
        guard type == .input else { throw ProbeError.unsupportedReport }
        lock.lock(); defer { lock.unlock() }
        guard latest.count <= maxSize else { throw ProbeError.reportTooLarge }
        return latest
    }
}

private struct PhysicalMessage: Decodable {
    let kind: String
    let device: String?
    let hex: String?

    var decoded: NintendoUSB09State? {
        guard let hex, hex.utf8.count == 128 else { return nil }
        let a = Array(hex.utf8)
        func nibble(_ c: UInt8) -> UInt8? {
            if c >= 48 && c <= 57 { return c - 48 }
            if c >= 97 && c <= 102 { return c - 87 }
            if c >= 65 && c <= 70 { return c - 55 }
            return nil
        }
        var b: [UInt8] = []
        b.reserveCapacity(64)
        for i in stride(from:0,to:128,by:2) {
            guard let hi = nibble(a[i]), let lo = nibble(a[i+1]) else { return nil }
            b.append(hi * 16 + lo)
        }
        return NintendoUSB09State.decode(b)
    }
}

private enum RelayEvent: Sendable {
    case line(Data), tick, end
}

// One consumer dispatches reports serially. Full input snapshots, not button-edge queues.
// The bounded buffer prevents stale input from building up if the system stalls.
private func events(from handle: FileHandle) -> AsyncStream<RelayEvent> {
    AsyncStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos:.userInitiated))
        timer.schedule(deadline:.now()+0.1,repeating:0.1)
        timer.setEventHandler { continuation.yield(.tick) }
        timer.resume()
        continuation.onTermination = { _ in timer.cancel() }
        DispatchQueue.global(qos:.userInitiated).async {
            var pending = Data()
            do {
                while let chunk = try handle.read(upToCount:4096), !chunk.isEmpty {
                    pending.append(chunk)
                    while let end = pending.firstIndex(of:10) {
                        let line = Data(pending[..<end])
                        pending.removeSubrange(...end)
                        continuation.yield(.line(line))
                    }
                    if pending.count > 8192 { pending.removeAll() }
                }
            } catch { print("Physical reader ended: \(error)") }
            continuation.yield(.end)
            continuation.finish()
        }
    }
}

@main
struct VirtualGamepadProbe {
    static func main() async {
        do { try await run() }
        catch {
            fputs("FAILED: \(error)\n",stderr)
            exit(1)
        }
    }

    static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--self-test"] {
            if !VirtualGamepadReport.selfTest() { exit(1) }
            return
        }
        guard let mode = args.first, ["--probe","--relay"].contains(mode),
              args.dropFirst().allSatisfy({ $0 == "--native-y" }),
              args.count <= 2 else {
            print("Usage: KeyCatVirtualGamepad --self-test | --probe | --relay [--native-y]")
            throw ProbeError.invalidArguments
        }
        // Local experimental identity only. Do not ship this VID/PID or impersonate Xbox/Nintendo.
        let props = HIDVirtualDevice.Properties(descriptor:VirtualGamepadReport.descriptor,
            vendorID:1,productID:0x4B43,product:"KeyCat Virtual Gamepad",manufacturer:"KeyCat")
        guard let device = HIDVirtualDevice(properties:props) else {
            fputs("Virtual HID creation denied/failed. Check authorized signing entitlement; do not disable SIP.\n",stderr)
            throw ProbeError.createFailed
        }
        let delegate = Delegate()
        await device.activate(delegate:delegate)

        func send(_ report: Data) async throws {
            try await device.dispatchInputReport(data:report,timestamp:SuspendingClock.now)
            delegate.update(report)
        }
        try await send(VirtualGamepadReport.neutral)
        print("VIRTUAL_CREATED: neutral report accepted; verify independently with hidutil and Steam.")
        fflush(stdout)
        if mode == "--probe" {
            print("Neutral-only probe for 45 seconds. No physical input is forwarded.")
            fflush(stdout)
            try await Task.sleep(for:.seconds(45))
            try await send(VirtualGamepadReport.neutral)
            return
        }

        let own = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
        let helper = own.deletingLastPathComponent().appendingPathComponent("NintendoHIDStream")
        let proc = Process(), pipe = Pipe()
        proc.executableURL = helper
        proc.standardOutput = pipe; proc.standardError = FileHandle.standardError
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }

        let stream = events(from:pipe.fileHandleForReading)
        let calibration = NintendoStickCalibration()
        let invertY = !args.contains("--native-y")
        var selected: String?
        var lastReport: TimeInterval?
        var lastSent = VirtualGamepadReport.neutral
        var count = 0
        var lastPrint = ProcessInfo.processInfo.systemUptime
        print("RELAY_READY: USB 057E:2069 only, shared read; Ctrl-C stops.")
        fflush(stdout)
        do {
            loop: for await event in stream {
                let now = ProcessInfo.processInfo.systemUptime
                switch event {
                case .end:
                    break loop
                case .tick:
                    if let last = lastReport, now-last > 0.25 {
                        if lastSent != VirtualGamepadReport.neutral { try await send(VirtualGamepadReport.neutral) }
                        lastSent = VirtualGamepadReport.neutral; selected = nil; lastReport = nil
                        print("PHYSICAL_TIMEOUT: neutral"); fflush(stdout)
                    }
                    if now-lastPrint >= 2 {
                        print("reports=\(count) physical=\(selected == nil ? "waiting" : "active")")
                        fflush(stdout); lastPrint=now
                    }
                case .line(let line):
                    guard let msg = try? JSONDecoder().decode(PhysicalMessage.self,from:line),
                          let id = msg.device else { continue }
                    if msg.kind == "disconnected", selected == id {
                        try await send(VirtualGamepadReport.neutral)
                        selected=nil;lastReport=nil;lastSent=VirtualGamepadReport.neutral
                        print("PHYSICAL_DISCONNECTED: neutral");fflush(stdout)
                        continue
                    }
                    guard msg.kind == "report", let input=msg.decoded, selected == nil || selected == id else { continue }
                    if selected == nil { selected=id;print("PHYSICAL_ACTIVE");fflush(stdout) }
                    lastReport=now;count += 1
                    let report=VirtualGamepadReport.encode(buttons:Set(input.buttons),axes:calibration.normalized(input.axes),invertY:invertY)
                    if report != lastSent {
                        try await send(report)
                        lastSent=report
                    }
                }
            }
            try await send(VirtualGamepadReport.neutral)
        } catch {
            try? await send(VirtualGamepadReport.neutral)
            throw error
        }
    }
}
