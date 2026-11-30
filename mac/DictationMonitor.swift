import Cocoa
import CoreAudio
import Darwin

// Observe input-stream metadata only. Never open an audio input device.
@MainActor
final class DeskCatDictationMonitor {
    private weak var app: AppDelegate?
    private var timer: Timer?
    private var heldAt: TimeInterval?
    private var heldSource: UInt32?
    private var deadline: TimeInterval?
    private var inactiveAt: TimeInterval?
    private var unavailableAt: TimeInterval?
    private var lastPoll: TimeInterval = -100
    private var baseline: InputSnapshot?
    private var latest: InputSnapshot?
    private var restarted = Set<AudioObjectID>()
    private var confirmed = Set<AudioObjectID>()
    private var wasActiveAtPress = false
    private var classified = false
    private var siri = false
    private let threshold: TimeInterval = 0.8
    private let dictationConfirmationWindow: TimeInterval = 1.25
    private let siriConfirmationWindow: TimeInterval = 1.8
    private(set) var active = false

    private struct InputSnapshot {
        var running = Set<AudioObjectID>()
        var voice = Set<AudioObjectID>()
        var complete = true
    }

    init(app: AppDelegate) { self.app = app }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var voiceKeyHeld: Bool { heldAt != nil }

    func presentationScript() -> String {
        guard DeskCatFeatures.enabled(.dictation), let app, app.statusReports, !app.privacy, active else {
            return "cat.dictation(false,null,false,true)"
        }
        return "cat.dictation(true,null,\(siri))"
    }

    private func refreshPresentation() { app?.js(presentationScript()) }
    private func debug(_ text: String) {
        guard ProcessInfo.processInfo.environment["DESKCAT_ACTIVITY_DEBUG"] == "1" else { return }
        NSLog("DeskCat voice: %@", text)
    }

    func voiceKeyChanged(source: UInt32, down: Bool) {
        guard DeskCatFeatures.enabled(.dictation), let app, app.statusReports, !app.privacy else { stop(); return }
        if down {
            guard heldAt == nil else { return }
            heldAt = now
            heldSource = source
            classified = false
            wasActiveAtPress = active
            if !active {
                deadline = nil
                baseline = sample()
                latest = baseline
                restarted.removeAll()
                confirmed.removeAll()
                siri = false
                inactiveAt = nil
                unavailableAt = nil
            }
            lastPoll = -100
            app.statisticsSpecial("F5")
            app.keyEvents += 1
            app.js("cat.key('F5',true,null,true)")
            startTimer()
        } else {
            guard let started = heldAt, heldSource == source else { return }
            if !classified { classify(long: now - started >= threshold) }
            heldAt = nil
            heldSource = nil
            app.js("cat.key('F5',false)")
            stopTimerIfIdle()
        }
    }

    private func classify(long: Bool) {
        guard !classified else { return }
        classified = true
        // A second press during a confirmed session may stop it. Wait for
        // the real input stream to end; don't invent a second activation.
        if wasActiveAtPress { return }
        siri = long
        deadline = now + (long ? siriConfirmationWindow : dictationConfirmationWindow)
        // Do not display a pending bubble: only the observed outcome.
        debug(long ? "Siri requested" : "Dictation requested")
    }

    private func startTimer() {
        guard timer == nil else { return }
        let clock = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func stopTimerIfIdle() {
        if heldAt == nil && deadline == nil && !active {
            timer?.invalidate(); timer = nil
        }
    }

    private func tick() {
        guard let app, app.statusReports, !app.privacy else { stop(); return }
        let t = now
        if let start = heldAt {
            if t - start >= 5, !active {
                heldAt = nil; heldSource = nil
                app.js("cat.key('F5',false)")
            } else if t - start >= 30 { stop(); return }
            if t - start >= threshold { classify(long: true) }
        }
        if t - lastPoll >= 0.10, active || deadline != nil || (heldAt != nil && !classified) {
            lastPoll = t
            let current = sample()
            latest = current
            if let current, current.complete, let initial = baseline, initial.complete {
                // A stream which was already active must first be observed
                // inactive before being eligible as new evidence.
                restarted.formUnion(initial.voice.subtracting(current.running))
            }
            if active {
                if let current, current.complete {
                    unavailableAt = nil
                    if !confirmed.isDisjoint(with: current.voice) {
                        inactiveAt = nil
                    } else {
                        // Allow a handoff to another newly started Apple voice process.
                        let new = eligible(current)
                        if !new.isEmpty {
                            confirmed = new; inactiveAt = nil
                        } else {
                            if inactiveAt == nil { inactiveAt = t }
                            if t - (inactiveAt ?? t) >= 0.65 { endConfirmed() }
                        }
                    }
                } else {
                    inactiveAt = nil
                    if unavailableAt == nil { unavailableAt = t }
                    if t - (unavailableAt ?? t) >= 2 {
                        clearSession(silent: true)
                        app.systemFeedback("无法确认语音输入状态", kind: "voiceUnknown")
                    }
                }
            } else if deadline != nil, let current, current.complete {
                let new = eligible(current)
                if !new.isEmpty {
                    confirmed = new
                    active = true
                    deadline = nil
                    inactiveAt = nil
                    unavailableAt = nil
                    refreshPresentation()
                    debug("Confirmed new Apple voice input stream")
                }
            }
        }
        if let deadline, t >= deadline, !active {
            let intent = siri
            let initial = baseline
            let current = latest
            let unknown = initial?.complete != true || current?.complete != true
            // New unidentified input cannot prove it belongs to Siri/Dictation.
            let ambiguous = current.map { sample in
                !sample.voice.isEmpty || !sample.running.subtracting(initial?.running ?? []).subtracting(sample.voice).isEmpty
            } ?? false
            clearSession(silent: true)
            // Distinguish a confirmed absence of a new stream from an unreadable state.
            let label = unknown || ambiguous
                ? (intent ? "Siri 未确认" : "听写未确认")
                : (intent ? "Siri 启动失败" : "听写启动失败")
            app.systemFeedback(label, kind: intent ? "siriFailed" : "voiceFailed")
            debug("No attributable voice input before deadline")
        }
        stopTimerIfIdle()
    }

    private func eligible(_ current: InputSnapshot) -> Set<AudioObjectID> {
        guard let baseline, baseline.complete else { return [] }
        return current.voice.subtracting(baseline.running).union(current.voice.intersection(restarted))
    }

    private func endConfirmed() {
        let wasSiri = siri
        clearSession(silent: true)
        app?.systemFeedback(wasSiri ? "Siri 语音输入已结束" : "已停止听写", kind: wasSiri ? "siriEnded" : "voiceEnded")
        debug("Confirmed voice input ended")
    }

    private func clearSession(silent: Bool) {
        active = false; siri = false; deadline = nil; baseline = nil; latest = nil
        inactiveAt = nil; unavailableAt = nil; restarted.removeAll(); confirmed.removeAll()
        app?.js("cat.dictation(false,null,false,\(silent))")
    }

    func press() { voiceKeyChanged(source: 0, down: true) }
    func stop() {
        let wasHeld = heldAt != nil
        heldAt = nil; heldSource = nil; classified = false; wasActiveAtPress = false
        clearSession(silent: true)
        timer?.invalidate(); timer = nil
        if wasHeld { app?.js("cat.key('F5',false)") }
    }

    private func sample() -> InputSnapshot? {
        if #available(macOS 14.2, *) { return Self.activeInput() }
        return nil
    }

    @available(macOS 14.2, *)
    private static func activeInput() -> InputSnapshot? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        guard size % UInt32(stride) == 0 else { return nil }
        if size == 0 { return InputSnapshot() }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &list, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr, Int(size) <= ids.count * stride else { return nil }
        var result = InputSnapshot()
        var input = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        for id in ids.prefix(Int(size) / stride) {
            var running: UInt32 = 0
            var length = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &input, 0, nil, &length, &running) == noErr else {
                result.complete = false; continue
            }
            guard running != 0 else { continue }
            result.running.insert(id)
            if isAppleVoiceProcess(id) { result.voice.insert(id) }
        }
        return result
    }

    @available(macOS 14.2, *)
    private static func isAppleVoiceProcess(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var length = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &length, &pid) == noErr, pid > 0 else { return false }
        // Attribute only Apple system voice services, not any arbitrary app
        // with an active microphone. Paths are inspected but never logged.
        var bytes = [CChar](repeating: 0, count: 4096)
        let capacity = UInt32(bytes.count)
        let count = bytes.withUnsafeMutableBytes { raw in
            proc_pidpath(pid, raw.baseAddress, capacity)
        }
        let path = count > 0 ? String(cString: bytes) : (NSRunningApplication(processIdentifier: pid)?.executableURL?.path ?? "")
        guard path.hasPrefix("/System/Library/") || path.hasPrefix("/System/Applications/") || path.hasPrefix("/usr/libexec/") else { return false }
        let name = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        let services: Set<String> = ["corespeechd", "corespeechd_system", "assistantd", "dictationim", "dictation", "speechrecognitiond", "speechrecognitionserver", "siri", "siriinferenced", "sirincservice", "siriaudio", "sirispeechrecognition", "siriactivation", "localspeechrecognition", "localspeechrecognitionservice"]
        if services.contains(name) { return true }
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() ?? ""
        return ["com.apple.siri", "com.apple.assistant", "com.apple.corespeech", "com.apple.dictation", "com.apple.speechrecognition", "com.apple.speech.recognition"].contains { bundle == $0 || bundle.hasPrefix($0 + ".") }
    }
}
