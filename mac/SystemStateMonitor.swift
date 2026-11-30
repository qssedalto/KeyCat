import Cocoa
import ApplicationServices
import CoreGraphics

// Read-only, in-process system state monitoring. No screen recording or input injection.
@MainActor
final class DeskCatSystemStateMonitor {
    private weak var app: AppDelegate?
    private var lastPoll: TimeInterval = -100
    private var lastFocusPoll: TimeInterval = -100
    private var lastUIPoll: TimeInterval = -100
    private var lastSpotlightPoll: TimeInterval = -100
    private var focus: String?
    private var focusWasCustom = false
    private var readWasCustom = false
    private var focusKnown = false
    private var focusRequestedUntil: TimeInterval = 0
    private var mission: Bool?
    private var missionUntil: TimeInterval = 0
    private var spotlight: Bool?
    private var spotlightUntil: TimeInterval = 0
    private var spotlightRequested = false
    private var spotlightMissingSince: TimeInterval?
    private var spotlightRects: [CGRect] = []
    private var spotlightOriginPID: pid_t?
    private var spotlightLastTrigger: TimeInterval = -100
    private var tokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var locked = false
    private var sleeping = false
    private var activeSession = true
    private var snapshot: [UInt32: Window] = [:]
    private var snapshotAt: TimeInterval = -100
    private var windowAppsAt: TimeInterval = -100
    private var windowApps = Set<pid_t>()
    private var windowQueryInFlight = false
    private var windowQueryEpoch = 0
    private let windowQueryQueue = DispatchQueue(label: "DeskCat.window-snapshot", qos: .utility)
    private var hiddenWindows: [UInt32: Window] = [:]
    private var desktopPending: DesktopPending?
    private var desktopClickUntil: TimeInterval = 0
    private let musicBundles = ["com.apple.Music", "com.spotify.client"]
    private var musicStates: [String: String] = [:]
    private var musicRevisions: [String: Int] = [:]
    private var lastMusicCheck: TimeInterval = -100
    private var lastMusicQuery: TimeInterval = -100
    private var musicQueryInFlight = false
    private var musicEpoch = 0
    private(set) var musicPlaying = false
    private var mediaGeneration = 0
    private var mediaRequestedUntil: TimeInterval = 0
    private var lastFocusDebug = false
    private var focusReadError = ""
    private var focusSignal: Bool?
    private var focusSignalAt: TimeInterval = -100
    private var focusSignalApplied = false
    private var wasEnabled = false
    private struct Window {
        let pid: pid_t
        let rect: CGRect
        let visible: Bool
    }
    private struct DesktopPending {
        let before: [UInt32: Window]
        let restoring: Bool
        let deadline: TimeInterval
        var matchedSince: TimeInterval?
    }
    init(app: AppDelegate) { self.app = app }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var enabled: Bool {
        guard let app else { return false }
        return app.statusReports && !app.privacy && !locked && !sleeping && activeSession
    }
    var desktopTransition: Bool { enabled && (desktopPending != nil || now < desktopClickUntil) }
    private func say(_ text: String, _ kind: String = "system") {
        guard enabled else { return }
        app?.systemFeedback(text, kind: kind)
    }
    private func debug(_ text: String) {
        if ProcessInfo.processInfo.environment["DESKCAT_ACTIVITY_DEBUG"] == "1" {
            NSLog("DeskCat system: %@", text)
        }
    }
    func start() {
        guard tokens.isEmpty, workspaceTokens.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            tokens.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name.rawValue == "com.apple.screenIsLocked" {
                        // The cat is not visible on the lock screen; no completion bubble.
                        self.locked = true
                    } else { self.locked = false }
                    self.reset()
                }
            })
        }
        for name in ["_NSDoNotDisturbEnabledNotification", "_NSDoNotDisturbDisabledNotification"] {
            tokens.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.enabled else { return }
                    self.focusSignal = note.name.rawValue == "_NSDoNotDisturbEnabledNotification"
                    self.focusSignalAt = self.now
                    self.focusSignalApplied = false
                    self.lastFocusPoll = -100
                }
            })
        }
        // Player-provided state changes are read-only and need no Apple Events permission.
        for (notification, bundle) in [("com.apple.Music.playerInfo", "com.apple.Music"), ("com.apple.iTunes.playerInfo", "com.apple.Music"), ("com.spotify.client.PlaybackStateChanged", "com.spotify.client")] {
            tokens.append(center.addObserver(forName: Notification.Name(notification), object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.enabled,
                          !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
                          let state = (note.userInfo?["Player State"] as? String)?.lowercased() else { return }
                    self.updateMusicState(state, bundle: bundle)
                    if self.mediaRequestedUntil > self.now, self.reportMedia(state, bundle: bundle) {
                        self.mediaRequestedUntil = 0
                        self.mediaGeneration += 1
                    }
                }
            })
        }
        let ws = NSWorkspace.shared.notificationCenter
        // App roster changes invalidate the cached LaunchServices properties.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            workspaceTokens.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowAppsAt = -100; self?.windowQueryEpoch += 1 }
            })
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceTokens.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch note.name {
                    case NSWorkspace.willSleepNotification: self.sleeping = true
                    case NSWorkspace.didWakeNotification: self.sleeping = false
                    case NSWorkspace.sessionDidResignActiveNotification: self.activeSession = false
                    case NSWorkspace.sessionDidBecomeActiveNotification: self.activeSession = true
                    default: break
                    }
                    self.reset()
                }
            })
        }
        reset()
    }
    func stop() {
        for token in tokens { DistributedNotificationCenter.default().removeObserver(token) }
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        tokens.removeAll(); workspaceTokens.removeAll()
        reset()
        clearMusicState()
    }
    private func reset() {
        snapshot.removeAll(); snapshotAt = -100
        windowApps.removeAll(); windowAppsAt = -100; windowQueryEpoch += 1
        hiddenWindows.removeAll(); desktopPending = nil; desktopClickUntil = 0
        focusKnown = false; focus = nil; focusRequestedUntil = 0; focusWasCustom = false; readWasCustom = false
        focusSignal = nil; focusSignalAt = -100; focusSignalApplied = false
        mission = nil; spotlight = nil; missionUntil = 0; spotlightUntil = 0
        spotlightRequested = false; spotlightMissingSince = nil; spotlightRects.removeAll()
        spotlightOriginPID = nil; spotlightLastTrigger = -100
        app?.spotlightFeedback(false)
        mediaGeneration += 1; mediaRequestedUntil = 0
    }
    // Known, readable assertion records only; never write private system databases.
    private func readFocus() -> (known: Bool, name: String?) {
        focusReadError = ""
        readWasCustom = false
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB")
        func root(_ file: String) -> [String: Any]? {
            do {
                let bytes = try Data(contentsOf: dir.appendingPathComponent(file))
                guard bytes.count <= 4_000_000,
                      let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                    focusReadError = file + ": invalid format"; return nil
                }
                if let rows = object["data"] as? [[String: Any]], let first = rows.first { return first }
                if let row = object["data"] as? [String: Any] { return row }
                if object["storeAssertionRecords"] != nil || object["modeConfigurations"] != nil { return object }
                focusReadError = file + ": unrecognized schema"; return nil
            } catch {
                let e = error as NSError
                focusReadError = file + ": " + e.domain + " code=" + String(e.code)
                return nil
            }
        }
        guard let assertions = root("Assertions.json") else { return (false, nil) }
        // Some versions omit the records field entirely when no assertion exists.
        // Require a recognized assertion-store schema, not an arbitrary empty dictionary.
        let records: [[String: Any]]
        if let array = assertions["storeAssertionRecords"] as? [[String: Any]] { records = array }
        else if assertions["storeAssertionRecords"] == nil,
                assertions["storeAssertionInvalidationRecords"] != nil { records = [] }
        else { focusReadError = "Assertions.json: records schema unknown"; return (false, nil) }
        if records.isEmpty { return (true, nil) }
        let identifiers = Set(records.compactMap { record -> String? in
            let details = (record["assertionDetails"] as? [String: Any]) ?? record
            return (details["assertionDetailsModeIdentifier"] as? String) ?? (details["modeIdentifier"] as? String)
        })
        guard identifiers.count == 1, let id = identifiers.first else {
            focusReadError = "Assertions.json: active mode ambiguous"; return (false, nil)
        }
        if id == "com.apple.donotdisturb.mode.default" { return (true, "勿扰模式") }
        // Only a positively identified non-system mode is optional. Unknown or
        // built-in Apple modes keep their existing behavior.
        readWasCustom = !id.hasPrefix("com.apple.")
        if let configs = root("ModeConfigurations.json")?["modeConfigurations"] as? [String: Any],
           let config = configs[id] as? [String: Any], let mode = config["mode"] as? [String: Any],
           let name = mode["name"] as? String, !name.isEmpty { return (true, String(name.prefix(24))) }
        let builtins = ["com.apple.focus.work": "工作", "com.apple.focus.personal": "个人", "com.apple.focus.sleep": "睡眠", "com.apple.donotdisturb.mode.work": "工作", "com.apple.donotdisturb.mode.personal": "个人", "com.apple.donotdisturb.mode.sleep": "睡眠", "com.apple.donotdisturb.mode.driving": "驾驶"]
        return (true, builtins[id] ?? "专注模式")
    }
    private func pollFocus() {
        let state = readFocus()
        let t = now
        let recentSignal = t - focusSignalAt < 3 ? focusSignal : nil
        // Give the file a chance to catch up with the notification. Do not
        // treat an F6 press as proof of a state change.
        if let signal = recentSignal, t - focusSignalAt < 0.45,
           !state.known || (state.name != nil) != signal { return }
        if state.known, recentSignal == nil || (state.name != nil) == recentSignal {
            lastFocusDebug = false
            let upgrading = recentSignal != nil && focusSignalApplied && focus == "专注模式" && state.name != nil
            let allowCurrent = !readWasCustom || DeskCatFeatures.enabled(.customFocus)
            let allowPrevious = !focusWasCustom || DeskCatFeatures.enabled(.customFocus)
            if focusKnown, state.name != focus, !upgrading {
                if let name = state.name { if allowCurrent { say("已打开" + name, "focus") } }
                else if let previous = focus, allowPrevious { say("已关闭" + previous, "focusOff") }
                focusRequestedUntil = 0
            } else if !focusKnown, recentSignal != nil || (focusRequestedUntil > 0 && t >= focusRequestedUntil) {
                if allowCurrent { say(state.name.map { "已打开" + $0 } ?? "专注模式未开启", state.name == nil ? "focusOff" : "focus") }
                focusRequestedUntil = 0
            } else if focusRequestedUntil > 0, t >= focusRequestedUntil {
                if allowCurrent { say(state.name.map { $0 + "已打开" } ?? "专注模式未开启", state.name == nil ? "focusOff" : "focus") }
                focusRequestedUntil = 0
            }
            if recentSignal != nil { focusSignalApplied = true }
            focus = state.name; focusWasCustom = readWasCustom; focusKnown = true
            return
        }
        if !lastFocusDebug {
            let reason = focusReadError.isEmpty ? "state awaiting synchronization" : focusReadError
            debug("Focus read: " + reason)
            // No private mode names, notification payloads or database contents in diagnostics.
            if !focusReadError.isEmpty { app?.log("Focus read: " + reason) }
            lastFocusDebug = true
        }
        // A real OS notification provides on/off evidence even if TCC denies
        // the database. It cannot identify which custom Focus mode is active.
        if let signal = recentSignal, !focusSignalApplied {
            let next: String? = signal ? "专注模式" : nil
            if !focusKnown || (focus != nil) != signal || focusRequestedUntil > 0 {
                say(signal ? "已打开专注模式" : "已关闭专注模式", signal ? "focus" : "focusOff")
            }
            focus = next; focusWasCustom = false; focusKnown = true; focusSignalApplied = true; focusRequestedUntil = 0
            return
        }
        if focusRequestedUntil > 0, t >= focusRequestedUntil {
            focusRequestedUntil = 0
            say("未能确认专注状态", "focusUnknown")
        }
    }
    private func attr(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
    private func missionControlState() -> Bool? {
        guard AXIsProcessTrusted() else { return nil }
        var readable = false
        for id in ["com.apple.WindowManager", "com.apple.dock"] {
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            let root = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.07)
            guard let children = attr(root, "AXChildren") as? [AXUIElement] else { continue }
            readable = true
            for child in children.prefix(32) {
                let identifier = attr(child, "AXIdentifier") as? String
                if identifier == "mc.display" { return true }
                if identifier == "mc", let sub = attr(child, "AXChildren") as? [AXUIElement],
                   sub.contains(where: { (attr($0, "AXIdentifier") as? String) == "mc.display" }) { return true }
            }
        }
        return readable ? false : nil
    }
    private func spotlightState() -> Bool? {
        let pids = Set(NSWorkspace.shared.runningApplications.filter {
            let id = ($0.bundleIdentifier ?? "").lowercased()
            return id == "com.apple.spotlight" || id.hasPrefix("com.apple.spotlight.")
        }.map(\.processIdentifier))
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let rects = rows.compactMap { row -> CGRect? in
            let ownerName = (row[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            guard let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                  pids.contains(owner.int32Value) || ownerName == "spotlight" || ownerName == "聚焦",
                  let b = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.width >= 220, rect.height >= 35,
                  ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.05 else { return nil }
            return rect
        }
        if !rects.isEmpty { spotlightRects = rects; return true }
        return pids.isEmpty ? nil : false
    }
    private func closeSpotlight(confirmed: Bool) {
        guard spotlightRequested || spotlight == true else { return }
        spotlightRequested = false; spotlight = false; spotlightUntil = 0
        spotlightMissingSince = nil; spotlightRects.removeAll(); spotlightOriginPID = nil
        app?.spotlightFeedback(false, closed: confirmed)
    }
    private func triggerSpotlight() {
        guard DeskCatFeatures.enabled(.spotlight) else { return }
        guard now - spotlightLastTrigger >= 0.15 else { return }
        spotlightLastTrigger = now
        if spotlightRequested || spotlight == true {
            // The second shortcut is a user request to dismiss. Stop the
            // persistent card immediately; do not claim closure without evidence.
            closeSpotlight(confirmed: false)
            say("退出聚焦", "spotlight")
            return
        }
        spotlightRequested = true; spotlight = nil; spotlightMissingSince = nil
        spotlightOriginPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        spotlightUntil = now + 1.2
        app?.spotlightFeedback(true)
    }
    private func pollSpotlight() {
        guard DeskCatFeatures.enabled(.spotlight) else { closeSpotlight(confirmed: false); return }
        guard spotlightRequested || spotlight == true else { return }
        let current = spotlightState()
        if current == true {
            spotlight = true; spotlightMissingSince = nil; spotlightUntil = 0
        } else if spotlight == true, current != true {
            if spotlightMissingSince == nil { spotlightMissingSince = now }
            if now - (spotlightMissingSince ?? now) >= (current == false ? 0.18 : 0.75) { closeSpotlight(confirmed: current == false) }
        } else if now >= spotlightUntil, let old = spotlightOriginPID,
                  let currentPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  old != currentPID, current != true {
            let id = NSRunningApplication(processIdentifier: currentPID)?.bundleIdentifier?.lowercased() ?? ""
            if !id.hasPrefix("com.apple.spotlight") { closeSpotlight(confirmed: false) }
        }
    }
    private func pollUI() {
        if DeskCatFeatures.enabled(.missionControl) && (missionUntil > 0 || mission == true) {
            if let current = missionControlState() {
                if current != (mission ?? false) {
                    say(current ? "进入了调度中心" : "退出了调度中心", "mission")
                    missionUntil = 0
                }
                mission = current
            }
            if missionUntil > 0, now >= missionUntil {
                missionUntil = 0; say("调度中心", "mission")
            }
        }
    }

    private func refreshWindows(at t: TimeInterval) {
        guard !windowQueryInFlight, let primary = NSScreen.screens.first else { return }
        let screens = NSScreen.screens.map { screen in
            CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        }
        // Only AppKit roster access stays on the main actor. Do not query each
        // running application's LaunchServices properties every snapshot.
        if t - windowAppsAt >= 2 {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            windowApps = Set(NSWorkspace.shared.runningApplications.compactMap { running in
                let pid = running.processIdentifier
                return pid != ownPID && running.activationPolicy == .regular && !running.isHidden ? pid : nil
            })
            windowAppsAt = t
        }
        let apps = windowApps
        let epoch = windowQueryEpoch
        windowQueryInFlight = true
        windowQueryQueue.async { [weak self] in
            let current = Self.windows(apps: apps, screens: screens)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.windowQueryInFlight = false
                guard self.enabled, DeskCatFeatures.enabled(.showDesktop), self.app?.screenshots.isCapturing != true,
                      self.windowQueryEpoch == epoch, self.now - t < 0.8,
                      let current else { return }
                self.checkDesktop(current)
                self.snapshot = current
                self.snapshotAt = t
            }
        }
    }
    // Only value snapshots cross the queue boundary; never access AppKit here.
    private nonisolated static func windows(apps: Set<pid_t>, screens: [CGRect]) -> [UInt32: Window]? {
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var result: [UInt32: Window] = [:]
        for row in rows {
            guard let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, apps.contains(pid),
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let b = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary), rect.width >= 100, rect.height >= 70 else { continue }
            let area = screens.map { $0.intersection(rect) }.filter { !$0.isNull }.map { $0.width * $0.height }.max() ?? 0
            let visible = (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true && area >= 0.18 * rect.width * rect.height
            result[id] = Window(pid: pid, rect: rect, visible: visible)
        }
        return result
    }
    func desktopClick(at point: CGPoint) {
        guard DeskCatFeatures.enabled(.showDesktop) else { return }
        if enabled, (spotlightRequested || spotlight == true) {
            if !spotlightRects.isEmpty, !spotlightRects.contains(where: { $0.contains(point) }) {
                closeSpotlight(confirmed: false)
            } else if spotlightRects.isEmpty, spotlightState() != true {
                // Without a readable panel, a click is a dismissal hint only.
                closeSpotlight(confirmed: false)
            }
        }
        guard enabled, mission != true, now - snapshotAt < 0.8 else { return }
        let visible = snapshot.filter { $0.value.visible }
        // Require an exposed part of the desktop, not a normal app window or menu bar.
        guard let primary = NSScreen.screens.first, NSScreen.screens.contains(where: { screen in
            let v = screen.visibleFrame
            return CGRect(x: v.minX, y: primary.frame.maxY - v.maxY, width: v.width, height: v.height).contains(point)
        }), !visible.values.contains(where: { $0.rect.contains(point) }) else { return }
        // Finder desktop / wallpaper only. Do not interpret arbitrary overlay clicks as Show Desktop.
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit {
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success else { return }
            let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            guard ["com.apple.finder", "com.apple.dock", "com.apple.WindowManager", "com.apple.wallpaper.agent"].contains(id) else { return }
            let role = attr(hit, "AXRole") as? String ?? ""
            guard !["AXButton", "AXMenuItem", "AXMenuBarItem", "AXImage", "AXCell", "AXRow"].contains(role) else { return }
        }
        armDesktop()
    }
    private func armDesktop() {
        guard DeskCatFeatures.enabled(.showDesktop) else { return }
        guard enabled, desktopPending == nil else { return }
        let restoring = !hiddenWindows.isEmpty
        let before = restoring ? hiddenWindows : snapshot.filter { $0.value.visible }
        guard !before.isEmpty else { return }
        desktopPending = DesktopPending(before: before, restoring: restoring, deadline: now + 1.7, matchedSince: nil)
        desktopClickUntil = now + 0.4
    }
    private func checkDesktop(_ current: [UInt32: Window]) {
        guard var p = desktopPending else {
            if !hiddenWindows.isEmpty, hiddenWindows.keys.allSatisfy({ current[$0]?.visible == true || current[$0] == nil }) { hiddenWindows.removeAll() }
            return
        }
        guard now <= p.deadline else { desktopPending = nil; return }
        // Same window IDs must still exist; disappearance by closing/hiding is not Show Desktop.
        let matches = p.before.filter { id, old in
            guard let next = current[id], next.pid == old.pid else { return false }
            return next.visible == p.restoring
        }.count
        guard matches == p.before.count else { p.matchedSince = nil; desktopPending = p; return }
        if let since = p.matchedSince, now - since >= 0.15 {
            desktopPending = nil; desktopClickUntil = now + 0.35
            if p.restoring { hiddenWindows.removeAll(); say("已恢复窗口", "desktop") }
            else { hiddenWindows = p.before; say("已显示桌面", "desktop") }
        } else if p.matchedSince == nil { p.matchedSince = now; desktopPending = p }
    }
    // Called by the existing frame timer. Only active sessions query WindowServer.
    func pollSpotlightFast() {
        guard enabled, spotlightRequested || spotlight == true,
              now - lastSpotlightPoll >= 0.10 else { return }
        lastSpotlightPoll = now
        pollSpotlight()
    }
    func poll() {
        guard enabled else {
            if wasEnabled { reset(); wasEnabled = false }
            return
        }
        if !wasEnabled { reset(); wasEnabled = true }
        guard app?.screenshots.isCapturing != true else { return }
        let t = now
        guard t - lastPoll >= 0.17 else { return }; lastPoll = t
        if t - lastFocusPoll >= (focusRequestedUntil > 0 ? 0.2 : 1.0) { lastFocusPoll = t; pollFocus() }
        if t - lastUIPoll >= 0.3 { lastUIPoll = t; pollUI() }
        let windowInterval: TimeInterval = desktopPending == nil ? 0.4 : 0.17
        if DeskCatFeatures.enabled(.showDesktop), t - snapshotAt >= windowInterval { refreshWindows(at: t) }
    }
    func shortcut(_ code: Int, flags: CGEventFlags) {
        guard enabled else { return }
        if code == 36 || code == 76, spotlightRequested, spotlight != true {
            // An unobservable Spotlight session cannot be confirmed after Return.
            closeSpotlight(confirmed: false)
        }
        if code == 53, spotlightRequested || spotlight == true {
            closeSpotlight(confirmed: false)
            say("退出聚焦", "spotlight")
        }
        let physicalFn = app?.heldModifiers.contains(63) == true || CGEventSource.keyState(.combinedSessionState, key: 63)
        if (physicalFn && (code == 4 || code == 103)) || (code == 99 && flags.contains(.maskCommand)) { armDesktop() }
        if code == 126 && flags.contains(.maskControl) && !flags.contains(.maskCommand) && !flags.contains(.maskAlternate) { function("F3") }
        if code == 49 && flags.contains(.maskCommand) && !flags.contains(.maskAlternate) && !flags.contains(.maskControl) { function("F4") }
        if code == 12 && flags.contains(.maskControl) && flags.contains(.maskCommand) { return }
    }
    func function(_ code: String) {
        guard enabled else { return }
        switch code {
        case "F3":
            if CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) { armDesktop() }
            else { missionUntil = now + 1.4 }
        case "F4": triggerSpotlight()
        case "F6": focusRequestedUntil = now + 2.2; lastFocusPoll = -100
        case "F8": mediaFeedback()
        case "ScreenLock": say("锁定屏幕？长按以执行", "lock")
        default: break
        }
    }
    private func publishMusicState() {
        let playing = enabled && DeskCatFeatures.enabled(.musicPlayback) && musicStates.values.contains("playing")
        guard playing != musicPlaying else { return }
        musicPlaying = playing
        app?.publishMusicPresentation()
    }
    private func clearMusicState() {
        musicEpoch += 1
        musicQueryInFlight = false
        musicStates.removeAll()
        musicRevisions.removeAll()
        lastMusicQuery = -100
        publishMusicState()
    }
    private func updateMusicState(_ state: String, bundle: String) {
        guard DeskCatFeatures.enabled(.musicPlayback), ["playing", "paused", "stopped"].contains(state) else { return }
        musicRevisions[bundle, default: 0] += 1
        musicStates[bundle] = state
        publishMusicState()
    }
    // Notifications are the primary source. A low-frequency read-only query is
    // allowed only under the existing, explicit media automation preference.
    func pollMusicPlayback() {
        guard enabled, DeskCatFeatures.enabled(.musicPlayback) else {
            if !musicStates.isEmpty || musicPlaying || musicQueryInFlight { clearMusicState() }
            return
        }
        guard now - lastMusicCheck >= 1 else { return }
        lastMusicCheck = now
        let running = musicBundles.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        for bundle in musicBundles where !running.contains(bundle) {
            if musicStates.removeValue(forKey: bundle) != nil { musicRevisions[bundle, default: 0] += 1 }
        }
        publishMusicState()
        guard !running.isEmpty, !musicQueryInFlight,
              UserDefaults.standard.bool(forKey: "systemMediaAutomation"),
              now - lastMusicQuery >= 15 else { return }
        lastMusicQuery = now
        musicQueryInFlight = true
        let epoch = musicEpoch
        let revisions = musicRevisions
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var states: [String: String] = [:]
            for id in running {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", "if application id \"\(id)\" is running then", "-e",
                               "tell application id \"\(id)\" to get player state as text", "-e", "end if"]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { continue }
                let deadline = Date().addingTimeInterval(2)
                while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.04) }
                if p.isRunning { p.terminate(); continue }
                guard p.terminationStatus == 0 else { continue }
                states[id] = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let result = states
            DispatchQueue.main.async { [weak self] in
                guard let self, self.musicEpoch == epoch else { return }
                self.musicQueryInFlight = false
                guard self.enabled, UserDefaults.standard.bool(forKey: "systemMediaAutomation") else { return }
                for (id, state) in result where self.musicRevisions[id, default: 0] == revisions[id, default: 0] {
                    guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
                    self.updateMusicState(state, bundle: id)
                }
            }
        }
    }
    @discardableResult
    private func reportMedia(_ state: String, bundle: String) -> Bool {
        guard enabled, let app else { return false }
        updateMusicState(state, bundle: bundle)
        let name = bundle == "com.apple.Music" ? "音乐" : "Spotify"
        switch state {
        case "playing": app.systemFeedback("正在播放", kind: "playing", detail: name)
        case "paused": app.systemFeedback("已暂停播放", kind: "paused", detail: name)
        case "stopped": app.systemFeedback("已停止播放", kind: "stopped", detail: name)
        default: return false
        }
        return true
    }
    private func mediaFeedback() {
        guard DeskCatFeatures.enabled(.mediaFeedback) || DeskCatFeatures.enabled(.musicPlayback) else { return }
        mediaGeneration += 1
        let generation = mediaGeneration
        mediaRequestedUntil = now + 3.5
        let supported = ["com.apple.Music", "com.spotify.client"]
        let running = supported.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        // Prefer player notification. Query the sole supported player only when authorized.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.enabled, self.mediaGeneration == generation else { return }
            guard running.count == 1, (UserDefaults.standard.object(forKey: "systemMediaAutomation") as? Bool ?? false) else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                    guard let self, self.enabled, self.mediaGeneration == generation else { return }
                    self.mediaRequestedUntil = 0
                    self.say("无法读取播放状态", "media")
                }
                return
            }
            let id = running[0]
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", "if application id \"\(id)\" is running then", "-e", "tell application id \"\(id)\" to get player state as text", "-e", "end if"]
                let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
                var state = ""
                if (try? p.run()) != nil {
                    let deadline = Date().addingTimeInterval(2)
                    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.04) }
                    if p.isRunning { p.terminate() }
                    else { state = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "" }
                }
                let finalState = state
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.enabled, self.mediaGeneration == generation else { return }
                    self.mediaRequestedUntil = 0
                    if !self.reportMedia(finalState, bundle: id) { self.say("无法读取播放状态", "media") }
                }
            }
        }
    }
}
