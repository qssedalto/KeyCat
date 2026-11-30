import Cocoa
import CoreAudio
import CoreGraphics
import Darwin
import CoreFoundation

@MainActor
extension AppDelegate {
    // Generate actual Apple SF Symbols on the running Mac, never bundle or
    // download third-party lookalikes. The JS page caches the rendered PNGs.
    func feedbackSymbolCatalogScript() -> String {
        // Match the physical Magic Keyboard legends (outline symbols).
        let names: [String: String] = [
            "brightness": "sun.max", "brightnessDown": "sun.min",
            "volume": "speaker.wave.2", "volumeDown": "speaker.wave.1", "volumeUp": "speaker.wave.3",
            "muted": "speaker", "focus": "moon", "focusOff": "moon", "focusUnknown": "moon",
            "playing": "play.fill", "paused": "pause.fill", "stopped": "stop.fill",
            "previous": "backward", "next": "forward", "media": "playpause",
            "spotlight": "magnifyingglass", "mission": "rectangle.3.group",
            "desktop": "desktopcomputer", "lock": "lock", "siri": "siri",
            "voice": "mic", "voicePending": "mic", "siriPending": "siri", "siriFailed": "siri",
            "voiceFailed": "mic.slash", "voiceUnknown": "mic.slash",
            "voiceEnded": "mic.slash", "siriEnded": "siri",
            "close": "xmark.rectangle", "switch": "arrow.left.arrow.right",
            "folder": "folder", "window": "macwindow", "system": "info.circle",
            "clipboardCopy": "checkmark.circle.fill", "clipboardPaste": "doc.on.clipboard"
        ]
        var catalog: [String: String] = [:]
        for (kind, name) in names {
            let cacheKey = "feedback-symbol:" + name
            if let cached = functionSymbolCache[cacheKey] {
                catalog[kind] = cached
                continue
            }
            // Use the user's exact supplied geometric SVG, not a stale external icon.
            if name == "siri" {
                catalog[kind] = "data:image/svg+xml;base64,PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiPz4KPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjEwMCA5OCAyMDAgMjAwIiB3aWR0aD0iNTEyIiBoZWlnaHQ9IjUxMiI+CiAgPHRpdGxlPk1vbm9jaHJvbWUgU2lyaSBiZXRhIHN5bWJvbCAtIHRyYWNlZCBmcm9tIHN1cHBsaWVkIHJlZmVyZW5jZTwvdGl0bGU+CiAgPGRlc2M+VGhyZWUgY2xvc2VkIGN1YmljIEJlemllciBjb250b3VycyBmaXR0ZWQgdG8gaW1hZ2UgZWRnZXMuIFRyYW5zcGFyZW50IGJhY2tncm91bmQ7IG5vIGdsb3csIHNoYWRpbmcgb3IgYXBwIHRpbGUuPC9kZXNjPgogIDxwYXRoIGZpbGw9IiMwMDAwMDAiIGZpbGwtcnVsZT0iZXZlbm9kZCIgZD0iTSAyOTAuNzg3IDE5Ny45NTEgQyAyOTAuNjE1IDIyMS41MjggMjgwLjM1OCAyNDUuMDExIDI2My4yOTkgMjYyLjA2MyBDIDI0Ni4yMzMgMjc5LjEyMCAyMjIuMzYwIDI4OS43NDEgMTk5LjE4MiAyODkuNTc0IEMgMTUyLjcxMSAyODkuMjM5IDEwOS4wMzcgMjQ1LjUzNiAxMDcuOTc2IDE5OC41MDYgQyAxMDcuNDQwIDE3NC43NjAgMTE3Ljc2OCAxNTAuMTY1IDEzNC45NTggMTMzLjA3OCBDIDE1Mi4wODYgMTE2LjA1MSAxNzYuMDI3IDEwNi40NzcgMTk5LjgyMiAxMDYuNjI4IEMgMjIzLjU3NiAxMDYuNzc5IDI0Ny4xODMgMTE2LjYyMSAyNjQuMDI1IDEzMy40NjAgQyAyODAuODgyIDE1MC4zMTQgMjkwLjk2MCAxNzQuMTgwIDI5MC43ODcgMTk3Ljk1MSBaIE0gMTk5Ljg0NiAxMjIuMTM1IEMgMjMyLjAyOCAxMjIuNDc3IDI2NS4xOTEgMTQ2LjI3OCAyNjguOTI4IDE4MC4wNDYgQyAyNjkuODU3IDE4OC40NDIgMjY4Ljk2NyAxOTcuNDU0IDI2My44OTkgMjAyLjYzOSBDIDI1OC45NzggMjA3LjY3MiAyNTAuMTIxIDIwOS4wOTcgMjQxLjk2MiAyMDguNjMyIEMgMjI1LjQ1NSAyMDcuNjkxIDIxMS44MDkgMTk5LjAxNCAxOTYuODY3IDE5My40NzYgQyAxODEuNzY3IDE4Ny44NzggMTY1LjM0MyAxODUuNDg2IDE1MC4wMjQgMTkzLjU3OSBDIDE0NS45NzUgMTk1LjcxOCAxNDIuMDA0IDE5OC41ODkgMTM4LjMxMCAxOTkuNDM3IEMgMTM1LjAwMyAyMDAuMTk3IDEzMS45MTkgMTk5LjMzNSAxMjkuOTcxIDE5Ny4zOTAgQyAxMjUuODM0IDE5My4yNTkgMTI2LjgyMyAxODQuMjQzIDEyOS4xODkgMTc1LjkzNCBDIDEzOC40MjkgMTQzLjQ3NCAxNjguNjc4IDEyMS44MDIgMTk5Ljg0NiAxMjIuMTM1IFogTSAxNjQuNDExIDIwOC4yNDMgQyAxODcuNjA0IDIwNC42NjIgMjA4LjQ4MiAyMjMuNTc5IDIzMi45MDEgMjI1LjAwNSBDIDIzOC45NzIgMjI1LjM1OSAyNDUuMjYyIDIyNC42MzIgMjUwLjI4MyAyMjYuMzcwIEMgMjUzLjAwNSAyMjcuMzEyIDI1NS4zNTMgMjI4Ljk3OCAyNTYuMjQ2IDIzMS41MzUgQyAyNTYuOTg5IDIzMy42NjYgMjU2LjcyMSAyMzYuNDE1IDI1Ni4wOTIgMjM4Ljk3NyBDIDI1My4zMDMgMjUwLjMzNyAyNDMuNDA2IDI1OC4wMTUgMjMyLjQxNyAyNjMuMTc2IEMgMjEwLjUwNyAyNzMuNDY3IDE4NC4yNTggMjczLjc1MSAxNjQuNDExIDI2MS41ODIgQyAxNTQuNjc1IDI1NS42MTIgMTQ2LjQ3OSAyNDYuNjQ3IDE0NC45NTkgMjM0LjU5MCBDIDE0NC4xNzIgMjI4LjM1MiAxNDUuMTczIDIyMS4yODYgMTQ4LjYzMiAyMTYuNTI5IEMgMTUyLjIwMCAyMTEuNjIzIDE1OC4zODQgMjA5LjE3MyAxNjQuNDExIDIwOC4yNDMgWiIvPgo8L3N2Zz4K"
                catalog[kind + ":color"] = "1"
                continue
            }
            let fallbackNames: [String]
            switch kind {
            case "voiceFailed", "voiceUnknown", "voiceEnded": fallbackNames = ["mic.slash.fill", "xmark.circle"]
            case "mission": fallbackNames = ["rectangle.3.group.fill", "macwindow"]
            case "volume", "volumeDown", "volumeUp": fallbackNames = ["speaker.wave.2.fill", "speaker"]
            case "previous": fallbackNames = ["backward.fill"]
            case "next": fallbackNames = ["forward.fill"]
            default: fallbackNames = ["info.circle"]
            }
            guard let original = ([name] + fallbackNames).lazy.compactMap({
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)
            }).first else { continue }
            let image = original.withSymbolConfiguration(.init(pointSize: 64, weight: .medium)) ?? original
            let rendered = NSImage(size: NSSize(width: 96, height: 96), flipped: false) { rect in
                let scale = min(80 / max(image.size.width, 1), 80 / max(image.size.height, 1))
                let w = image.size.width * scale, h = image.size.height * scale
                image.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
                return true
            }
            guard let tiff = rendered.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { continue }
            let uri = "data:image/png;base64," + png.base64EncodedString()
            functionSymbolCache[cacheKey] = uri
            catalog[kind] = uri
        }
        guard let data = try? JSONSerialization.data(withJSONObject: catalog),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return "cat.feedbackSymbols(\(json))"
    }

    func systemFeedback(_ message: String, kind: String = "system", value: Int? = nil, detail: String? = nil) {
        guard DeskCatFeatures.allowsFeedback(kind), (kind.hasPrefix("focus") || DeskCatFeatures.enabled(.systemFeedbackOverlay)), statusReports, !privacy, !cats.isEmpty, main.pageReady else { return }
        let payload: [Any] = [message, kind, value.map { $0 as Any } ?? NSNull(), detail.map { $0 as Any } ?? NSNull()]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        main.js("cat.systemActivity(...\(json))")
    }
    func spotlightFeedback(_ visible: Bool, closed: Bool = false) {
        guard (!visible || (DeskCatFeatures.enabled(.spotlight) && DeskCatFeatures.enabled(.systemFeedbackOverlay))), !cats.isEmpty, main.pageReady else { return }
        main.js("cat.spotlightActivity(\(visible),\(closed))")
    }
    func systemFunctionFeedback(_ code: String) {
        guard !privacy else { return }
        switch code {
        case "F1", "F2", "F10", "F11", "F12": adjustmentMonitor.request(code)
        case "F3", "F4", "F6", "F8", "ScreenLock": systemStateMonitor.function(code)
        case "F7": systemFeedback("上一首", kind: "previous")
        case "F9": systemFeedback("下一首", kind: "next")
        default: break
        }
    }
}

// Read the same preference domain as `defaults read`, without a child process.
// Synchronize on a utility queue to refresh changes made by MonitorControl.
private func readMonitorControlLevels() -> [String: Double] {
    let domain = "app.monitorcontrol.MonitorControl" as CFString
    _ = CFPreferencesAppSynchronize(domain)
    guard let prefs = CFPreferencesCopyMultiple(nil, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] else { return [:] }
    var result: [String: Double] = [:]
    for (key, raw) in prefs where key.hasPrefix("value16(") && key.hasSuffix(")") {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
        let value = number.doubleValue
        if value.isFinite, value >= 0, value <= 1 { result[key] = value }
    }
    return result
}

// Tracks MonitorControl's normalized control values, not measured luminance.
// Exact active-display name + ID matching excludes disconnected display history.
@MainActor
private final class DeskCatMonitorControlBrightness {
    struct Reading: Equatable {
        let key: String
        let value: Double
        var percent: Int { Int((value * 100).rounded()) }
    }
    private let queue = DispatchQueue(label: "com.local.keycat.monitorcontrol-brightness", qos: .utility)
    private var inFlight = false
    private var generation = 0
    private var lastRequest: TimeInterval = -100
    private var lastAppCheck: TimeInterval = -100
    private var running = false
    private(set) var readings: [CGDirectDisplayID: Reading] = [:]
    private var sampledAt: TimeInterval = -100

    func reset() {
        generation &+= 1
        readings.removeAll()
        sampledAt = -100
        lastRequest = -100
        lastAppCheck = -100
        running = false
    }

    func values(at t: TimeInterval) -> [CGDirectDisplayID: Int] {
        guard running, t - sampledAt < 2 else { return [:] }
        return readings.mapValues { $0.percent }
    }

    func poll(now t: TimeInterval, active: Bool, changed: @escaping ([CGDirectDisplayID: Int]) -> Void) {
        if t - lastAppCheck >= 1 {
            lastAppCheck = t
            running = !NSRunningApplication.runningApplications(withBundleIdentifier: "app.monitorcontrol.MonitorControl").isEmpty
            if !running { readings.removeAll(); sampledAt = -100 }
        }
        guard running, !inFlight, t - lastRequest >= (active ? 0.12 : 0.5) else { return }
        lastRequest = t
        inFlight = true
        let token = generation
        queue.async { [weak self] in
            let prefs = readMonitorControlLevels()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inFlight = false
                guard self.generation == token, self.running else { return }
                var next: [CGDirectDisplayID: Reading] = [:]
                for screen in NSScreen.screens {
                    guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
                    let name = screen.localizedName.filter { !$0.isWhitespace }
                    let prefix = "value16(" + name
                    let suffix = "@\(id))"
                    let exact = prefix + "\(CGDisplayVendorNumber(id))\(CGDisplayModelNumber(id))" + suffix
                    if let value = prefs[exact] {
                        next[id] = Reading(key: exact, value: value)
                    } else {
                        // Require the full remaining identifier to be numeric.
                        let matches = prefs.filter { key, _ in
                            guard key.hasPrefix(prefix), key.hasSuffix(suffix), key.count > prefix.count + suffix.count else { return false }
                            return key.dropFirst(prefix.count).dropLast(suffix.count).allSatisfy { $0.isASCII && $0.isNumber }
                        }
                        if matches.count == 1, let match = matches.first {
                            next[id] = Reading(key: match.key, value: match.value)
                        }
                    }
                }
                let previous = self.readings
                self.readings = next
                self.sampledAt = ProcessInfo.processInfo.systemUptime
                var differences: [CGDirectDisplayID: Int] = [:]
                for (id, reading) in next {
                    if let old = previous[id], old.key == reading.key, old.percent != reading.percent {
                        differences[id] = reading.percent
                    }
                }
                if !differences.isEmpty { changed(differences) }
            }
        }
    }
}

// Audio and native brightness are sampled during an adjustment; MonitorControl
// is also watched at a low rate for its menu-bar slider changes.
@MainActor
final class DeskCatAdjustmentMonitor {
    private weak var app: AppDelegate?
    private var code: String?
    private var deadline: TimeInterval = 0
    private var lastPoll: TimeInterval = -100
    private var lastReport: TimeInterval = -100
    private var lastSignature: String?
    private var initialDisplays: [CGDirectDisplayID: Int] = [:]
    private var selectedDisplay: CGDirectDisplayID?
    private var requestedAt: TimeInterval = 0
    private let monitorControl = DeskCatMonitorControlBrightness()
    private var monitorControlEnabled = false
    private var brightnessAdjustment: Bool { code == "F1" || code == "F2" }
    private func displayName(_ id: CGDirectDisplayID) -> String? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }?.localizedName
    }
    private func reportMonitorControl(_ changed: [CGDirectDisplayID: Int]) {
        guard let app, app.statusReports, !app.privacy, !changed.isEmpty else { return }
        if let key = code, key != "F1", key != "F2", now <= deadline { return }
        if changed.count == 1, let entry = changed.first {
            if brightnessAdjustment { selectedDisplay = entry.key }
            report("显示屏亮度", code == "F1" ? "brightnessDown" : "brightness", entry.value, displayName(entry.key))
        } else {
            selectedDisplay = nil
            let list = changed.keys.sorted().compactMap { id in changed[id].map { "\(displayName(id) ?? String(id)) \($0)%" } }.joined(separator: " / ")
            report("显示屏亮度", "brightness", nil, list)
        }
    }
    private typealias BrightnessGetter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private static let brightnessGetter: BrightnessGetter? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL),
              let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: BrightnessGetter.self)
    }()
    init(app: AppDelegate) { self.app = app }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func finishAdjustment() { code = nil; lastSignature = nil; initialDisplays.removeAll(); selectedDisplay = nil }
    func reset() {
        finishAdjustment()
        if monitorControlEnabled { monitorControl.reset(); monitorControlEnabled = false }
    }
    func request(_ key: String) {
        guard (["F1", "F2"].contains(key) ? DeskCatFeatures.enabled(.systemBrightness) : DeskCatFeatures.enabled(.systemVolume)) else { return }
        guard let app, app.statusReports, !app.privacy else { return }
        let t = now
        if code == nil || t > deadline || (code != key && !(brightnessAdjustment && (key == "F1" || key == "F2"))) {
            lastSignature = nil; lastReport = -100; requestedAt = t
            if key == "F1" || key == "F2" { initialDisplays = displayValues(); selectedDisplay = nil }
        }
        code = key
        deadline = t + 1.6
    }
    private func device() -> AudioDeviceID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: AudioDeviceID = 0; var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &value) == noErr, value != 0 else { return nil }
        return value
    }
    private func volume(_ id: AudioDeviceID) -> Int? {
        // Virtual main volume ('vmvc'), then physical master or channel average.
        for selector: AudioObjectPropertySelector in [0x766d7663, kAudioDevicePropertyVolumeScalar] {
            var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
            var readings: [Float] = []
            for channel: UInt32 in (selector == 0x766d7663 ? [0] : [0, 1, 2]) {
                a.mElement = channel
                var value: Float = 0; var size = UInt32(MemoryLayout<Float>.size)
                if AudioObjectHasProperty(id, &a), AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, value.isFinite {
                    readings.append(value); if channel == 0 { break }
                }
            }
            if !readings.isEmpty { return Int((max(0, min(1, readings.reduce(0,+) / Float(readings.count))) * 100).rounded()) }
        }
        return nil
    }
    private func muted(_ id: AudioDeviceID) -> Bool? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
        var readings: [Bool] = []
        for channel: UInt32 in [0, 1, 2] {
            a.mElement = channel
            var value: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectHasProperty(id, &a), AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr {
                if channel == 0 { return value != 0 }; readings.append(value != 0)
            }
        }
        return readings.isEmpty ? nil : readings.allSatisfy { $0 }
    }
    private func displayValues() -> [CGDirectDisplayID: Int] {
        var result = monitorControl.values(at: now)
        guard let getter = Self.brightnessGetter else { return result }
        for screen in NSScreen.screens {
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
            // MonitorControl's control level takes priority on matched displays.
            guard result[id] == nil else { continue }
            var value: Float = -1
            if getter(id, &value) == 0, value.isFinite, value >= 0, value <= 1 {
                result[id] = Int((value * 100).rounded())
            }
        }
        return result
    }
    private func report(_ text: String, _ kind: String, _ value: Int? = nil, _ detail: String? = nil) {
        let signature = "\(text)|\(kind)|\(value ?? -1)|\(detail ?? "")"
        // New values update the same bubble; unchanged values do not animate repeatedly.
        guard signature != lastSignature else { return }
        lastSignature = signature; lastReport = now
        app?.systemFeedback(text, kind: kind, value: value, detail: detail)
    }
    func poll() {
        guard let app, app.statusReports, !app.privacy else { reset(); return }
        let t = now
        monitorControlEnabled = DeskCatFeatures.enabled(.monitorControl)
        if code != nil, t > deadline { finishAdjustment() }
        if DeskCatFeatures.enabled(.monitorControl) {
            monitorControl.poll(now: t, active: brightnessAdjustment) { [weak self] changed in self?.reportMonitorControl(changed) }
        }
        guard let key = code else { return }
        guard t - lastPoll >= 0.10, t - requestedAt >= 0.07 else { return }
        lastPoll = t
        if key == "F1" || key == "F2" {
            let values = displayValues()
            let changed = values.keys.filter { id in initialDisplays[id].map { $0 != values[id] } ?? false }
            if changed.count == 1 { selectedDisplay = changed.first }
            else if changed.count > 1 { selectedDisplay = nil }
            let matched = monitorControl.values(at: t)
            let id = selectedDisplay ?? (changed.count > 1 ? nil : (matched.count == 1 ? matched.keys.first : (values.count == 1 ? values.keys.first : nil)))
            if let id, let value = values[id] {
                let name = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }?.localizedName
                report("显示屏亮度", key == "F1" ? "brightnessDown" : "brightness", value, matched[id] != nil || values.count > 1 ? name : nil)
            } else if changed.count > 1 {
                let list = changed.sorted().compactMap { id in values[id].map { "\($0)%" } }.joined(separator: " / ")
                report("显示屏亮度", "brightness", nil, list)
            } else if t - requestedAt >= 0.9 {
                report("显示屏亮度", "brightness", nil, "无法确认亮度")
            }
            return
        }
        guard let id = device() else { if t - requestedAt > 0.4 { report("声音", "volume", nil, "无法读取输出设备") }; return }
        let value = volume(id)
        let mute = muted(id)
        if key == "F10" {
            if let mute { report(mute ? "已静音" : "已取消静音", mute ? "muted" : "volume", mute ? 0 : value) }
            else if t - requestedAt > 0.4 { report("静音状态不可用", "volume", value) }
        } else if let value { report(mute == true ? "已静音" : "音量", mute == true ? "muted" : (key == "F11" ? "volumeDown" : "volumeUp"), value) }
        else if t - requestedAt > 0.4 { report("音量", "volume", nil, "当前设备不提供音量读数") }
    }
}
