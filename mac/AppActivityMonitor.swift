import ApplicationServices
import Cocoa
import CoreGraphics
import Carbon

@MainActor
final class DeskCatAppActivityMonitor {

    private weak var app: AppDelegate?

    private let workspace = NSWorkspace.shared

    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    private var fastClosureTimer: Timer?

    private var nativeMenuClickMonitor: Any?

    private func startNativeMenuMonitor() {

        guard DeskCatFeatures.enabled(.windowActivity), nativeMenuClickMonitor == nil
        else {
            return
        }

        nativeMenuClickMonitor =
            NSEvent.addGlobalMonitorForEvents(
                matching: .leftMouseDown
            ) { [weak self] event in

                MainActor.assumeIsolated {

                    guard let self,

                          self.enabled,
                          self.app?.screenshots.isCapturing != true,

                          AXIsProcessTrusted(),

                          let point =
                            event.cgEvent?.location,

                          let pid =
                            self.workspace.frontmostApplication?
                                .processIdentifier,

                          let monitor =
                            self.windowMonitors[pid]

                    else {
                        return
                    }

                    monitor.captureNativeMenuClick(
                        at: point
                    )
                }
            }
    }

    private func stopNativeMenuMonitor() {

        if let monitor = nativeMenuClickMonitor {

            NSEvent.removeMonitor(monitor)

            nativeMenuClickMonitor = nil
        }
    }

    private let rectangleBridge =
        DeskCatRectangleActivityBridge()

    private func pollRectangleActivity() {

        rectangleBridge.poll(
            enabled: enabled && mayAnnounce && DeskCatFeatures.enabled(.rectangle)
        ) { [weak self] label, running in

            guard let self,

                  self.enabled,

                  let identity =
                    Self.identity(running)

            else {
                return
            }

            let message =
                identity.name + " 窗口：" + label

            self.record(
                "app_event_layout",
                identity: identity
            )

            self.announce(
                message,
                priority: true
            )
        }
    }

    private var lastClosureProbe: TimeInterval = -100

    private var closeBurstUntil: TimeInterval = 0

    private var layoutBurstUntil: TimeInterval = 0

    private var lastLayoutPID: pid_t?

    private func isLegacyLayoutEvent(
        category: String,
        message: String
    ) -> Bool {

        if category == "app_event_native_layout" {
            return false
        }

        if category == "app_event_layout_v8" {
            return !message.hasSuffix("进入全屏")
        }

        let key = category.lowercased()

        return key.contains("layout") ||
               key.contains("arrange") ||
               key.contains("tiling") ||
               key.contains("snap") ||
               message.contains("排列")
    }

    private func checkFocusedLayout(
        force: Bool = false
    ) {

        guard enabled,

              let running =
                workspace.frontmostApplication,

              let identity = Self.identity(running)

        else {
            lastLayoutPID = nil
            return
        }

        let pid = running.processIdentifier

        guard let monitor = windowMonitors[pid]
        else {
            return
        }

        let changedApp = lastLayoutPID != pid

        if changedApp {

            lastLayoutPID = pid

            monitor.resetFastLayoutBaseline()
        }

        let recentMouseRelease =
            CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: .leftMouseUp
            ) < 1.2

        guard force ||
              changedApp ||
              recentMouseRelease ||
              now < layoutBurstUntil ||
              monitor.hasRecentLayoutWork
        else {
            return
        }

        monitor.probeFastLayout(
            running: running,
            name: identity.name,
            allowChanges:
                mayAnnounce &&
                !changedApp &&
                idleTime() < 5
        )
    }

    private struct ExitTrackedApplication {

        let running: NSRunningApplication

        let identity: (id: String, name: String)

        let lastForeground: TimeInterval
    }

    private var exitTrackedApps:
        [pid_t: ExitTrackedApplication] = [:]

    private var exitMissingSamples:
        [pid_t: Int] = [:]

    private var recentExitReports:
        [pid_t: TimeInterval] = [:]

    private func rememberForeground(
        _ running: NSRunningApplication?
    ) {

        guard let running,

              !running.isTerminated,

              let identity = Self.identity(running)

        else {
            return
        }

        let pid = running.processIdentifier

        exitTrackedApps[pid] =
            ExitTrackedApplication(
                running: running,
                identity: identity,
                lastForeground: now
            )

        exitMissingSamples.removeValue(
            forKey: pid
        )
    }

    private func resetExitTracking() {

        exitTrackedApps.removeAll()
        exitMissingSamples.removeAll()

        closeBurstUntil = 0
    }

    private func finishApplication(
        pid: pid_t,
        fallback: NSRunningApplication?
    ) {

        if let previous = recentExitReports[pid],
           now - previous < 10 {
            return
        }

        let tracked =
            exitTrackedApps.removeValue(
                forKey: pid
            )

        exitMissingSamples.removeValue(
            forKey: pid
        )

        let identity =
            tracked?.identity ??
            Self.identity(fallback)

        let recentForeground =

            foregroundPID == pid ||

            now - (
                tracked?.lastForeground ?? -100
            ) < 8 ||

            now - (
                windowTouched[pid] ?? -100
            ) < 5

        let requestedQuit =
            quitRequests.removeValue(
                forKey: pid
            ).map {
                now - $0 < 15
            } ?? false

        recentlyLaunched.removeValue(
            forKey: pid
        )

        seenForeground.remove(pid)

        windowMonitors.removeValue(
            forKey: pid
        )?.reset()

        windowTouched.removeValue(
            forKey: pid
        )

        guard enabled,
              let identity
        else {
            return
        }

        recentExitReports[pid] = now

        if requestedQuit {

            record(
                "app_event_quit",
                identity: identity
            )

            announce(
                "退出了 " + identity.name,
                priority: true
            )

        } else {

            record(
                "app_event_exit",
                identity: identity
            )

            if recentForeground {

                announce(
                    identity.name + " 已结束运行",
                    priority: true
                )
            }
        }

        if ProcessInfo.processInfo.environment[
            "DESKCAT_ACTIVITY_DEBUG"
        ] == "1" {

            NSLog(
                "DeskCat app exit: %@ pid=%d quitRequest=%@",
                identity.name,
                pid,
                String(requestedQuit)
            )
        }
    }

    private func pollTerminatedApplications() {

        recentExitReports = recentExitReports.filter {
            now - $0.value < 60
        }

        guard !exitTrackedApps.isEmpty
        else {
            return
        }

        let livePIDs = Set(
            workspace.runningApplications.map {
                $0.processIdentifier
            }
        )

        for (pid, tracked) in Array(exitTrackedApps) {

            // The retained running application can
            // report termination even if its identity
            // is no longer available.

            if tracked.running.isTerminated {

                finishApplication(
                    pid: pid,
                    fallback: tracked.running
                )

                continue
            }

            if livePIDs.contains(pid) {

                exitMissingSamples.removeValue(
                    forKey: pid
                )

                continue
            }

            // A missing process requires confirmation.
            // Do not treat a temporary list omission
            // as an application termination.

            exitMissingSamples[pid, default: 0] += 1

            if (exitMissingSamples[pid] ?? 0) >= 2,

               NSRunningApplication(
                   processIdentifier: pid
               ) == nil {

                finishApplication(
                    pid: pid,
                    fallback: tracked.running
                )
            }
        }
    }

    private var foregroundPID: pid_t?
    private var foregroundID: String?

    private var recentlyLaunched: [pid_t: TimeInterval] = [:]

    private var lastTick: TimeInterval = 0
    private var startedAt: TimeInterval = 0

    private var sessionActive = true
    private var sleeping = false

    private var lastBubbleAt: TimeInterval = -100
    private var lastBubbleText = ""

    private var windowMonitors:
        [pid_t: DeskCatWindowActivityMonitor] = [:]

    private var windowTouched:
        [pid_t: TimeInterval] = [:]

    private var lastSampledPID: pid_t?

    private var seenForeground = Set<pid_t>()

    private var launchHints:
        [String: TimeInterval] = [:]

    private var quitRequests:
        [pid_t: TimeInterval] = [:]

    private func resetWindowMonitors() {

        lastLayoutPID = nil
        layoutBurstUntil = 0

        for monitor in windowMonitors.values {
            monitor.reset()
        }

        windowMonitors.removeAll()
        windowTouched.removeAll()

        lastSampledPID = nil
    }

    private func windowMonitor(
        for running: NSRunningApplication
    ) -> DeskCatWindowActivityMonitor {

        let pid = running.processIdentifier

        windowTouched[pid] = now

        if let monitor = windowMonitors[pid] {
            return monitor
        }

        let monitor = DeskCatWindowActivityMonitor()

        monitor.onImmediateEvent = {
            [weak self] event, pid in

            guard let self,
                  self.enabled,

                  let running = NSRunningApplication(
                    processIdentifier: pid
                  ),

                  let identity = Self.identity(running)

            else {
                return
            }

            guard !self.isLegacyLayoutEvent(
                category: event.category,
                message: event.message
            ) else {
                return
            }

            let category =
                (
                    event.category == "app_event_layout_v8" ||
                    event.category == "app_event_native_layout"
                )
                ? "app_event_layout"
                : event.category

            self.record(
                category,
                identity: identity
            )

            if self.idleTime() < 6 {

                self.announce(
                    event.message,
                    priority: true
                )
            }
        }

        windowMonitors[pid] = monitor

        return monitor
    }

    private func checkWindowClosures() {

        guard enabled,
              !windowMonitors.isEmpty,
              now - lastClosureProbe >= 0.16
        else {
            return
        }

        lastClosureProbe = now

        if !windowMonitors.isEmpty,

           let raw = CGWindowListCopyWindowInfo(
               [.optionAll, .excludeDesktopElements],
               kCGNullWindowID
           ) as? [[String: Any]] {

            var serverIDsByPID:
                [pid_t: Set<CGWindowID>] = [:]

            // Include all real WindowServer IDs.
            // Do not filter by layer, size or visibility.

            for item in raw {

                guard let owner = item[
                    kCGWindowOwnerPID as String
                ] as? NSNumber,

                let number = item[
                    kCGWindowNumber as String
                ] as? NSNumber

                else {
                    continue
                }

                serverIDsByPID[
                    owner.int32Value,
                    default: Set<CGWindowID>()
                ].insert(number.uint32Value)
            }

            for (pid, monitor) in windowMonitors {

                monitor.processPendingClosures(
                    serverIDs:
                        serverIDsByPID[pid] ?? []
                )
            }
        }

    }

    private func fastClosureTick() {

        guard app?.screenshots.isCapturing != true, DeskCatFeatures.enabled(.windowActivity) else { return }
        pollRectangleActivity()

        checkFocusedLayout()

        guard enabled,
              !windowMonitors.isEmpty
        else {
            return
        }

        let recentClick =
            CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: .leftMouseDown
            ) < 0.9

        let pending = windowMonitors.values.contains {
            $0.hasRecentCloseWork
        }

        guard recentClick ||
              pending ||
              now < closeBurstUntil
        else {
            return
        }

        checkWindowClosures()
    }

    private func maintainWindowMonitors() {
        guard app?.screenshots.isCapturing != true else { return }
        guard DeskCatFeatures.enabled(.windowActivity) else { resetWindowMonitors(); return }

        checkFocusedLayout(force: true)

        checkWindowClosures()

        let current =
            workspace.frontmostApplication?
                .processIdentifier

        let finder =
            NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.finder"
            ).first?.processIdentifier

        let expired = windowMonitors.keys.filter { pid in

            pid != current &&
            pid != finder &&
            now - (windowTouched[pid] ?? -100) > 15 &&
            windowMonitors[pid]?.hasPendingClosures != true
        }

        for pid in expired {

            windowMonitors.removeValue(
                forKey: pid
            )?.reset()

            windowTouched.removeValue(
                forKey: pid
            )
        }

        // Bound the number of recently observed apps.

        if windowMonitors.count > 8 {

            let candidates =
                windowTouched.sorted {
                    $0.value < $1.value
                }

            for (pid, _) in candidates {

                if windowMonitors.count <= 8 {
                    break
                }

                guard pid != current,
                      pid != finder,
                      windowMonitors[pid]?
                          .hasPendingClosures != true
                else {
                    continue
                }

                windowMonitors.removeValue(
                    forKey: pid
                )?.reset()

                windowTouched.removeValue(
                    forKey: pid
                )
            }
        }
    }

    private func interactionIdle() -> TimeInterval {

        let types: [CGEventType] = [
            .keyDown,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown
        ]

        return types.map {

            CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: $0
            )

        }.min() ?? 100
    }

    private func recentLaunchInput(
        _ running: NSRunningApplication
    ) -> Bool {

        guard let launched = running.launchDate
        else {
            return false
        }

        let age = Date().timeIntervalSince(launched)

        guard age >= 0,
              age < 10,
              now - age >= startedAt
        else {
            return false
        }

        // Compare the launch date with recent keyboard
        // or mouse input, not mere pointer movement.

        let delta = interactionIdle() - age

        return delta >= -0.25 && delta <= 3
    }

    func noteQuitRequest(
        code: Int,
        event: CGEvent
    ) {

        if enabled,

           event.getIntegerValueField(
               .keyboardEventAutorepeat
           ) == 0,

           event.flags.contains(.maskCommand) ||
           event.flags.contains(.maskControl) ||
           event.flags.contains(.maskAlternate) {

            layoutBurstUntil = now + 1.2
        }

        // Command-W and Command-Shift-W start a brief
        // close-verification burst. They do not themselves
        // count as confirmed window closures.

        if enabled,
           code == 13,
           event.flags.contains(.maskCommand),
           !event.flags.contains(.maskControl),
           !event.flags.contains(.maskAlternate) {

            closeBurstUntil = now + 1.2
        }

        guard enabled,
              code == 12,
              event.flags.contains(.maskCommand),
              !event.flags.contains(.maskControl),
              !event.flags.contains(.maskAlternate),
              !event.flags.contains(.maskShift),
              event.getIntegerValueField(
                .keyboardEventAutorepeat
              ) == 0,

              let running =
                workspace.frontmostApplication,

              Self.identity(running) != nil

        else {
            return
        }

        rememberForeground(running)

        quitRequests[running.processIdentifier] = now
    }

    private let idleThreshold: TimeInterval = 60

    init(app: AppDelegate) {
        self.app = app
    }

    private var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private var enabled: Bool {
        guard let app else { return false }

        return DeskCatFeatures.enabled(.appActivity) && app.statusReports &&
               !app.privacy &&
               sessionActive &&
               !sleeping
    }

    private var mayAnnounce: Bool {
        enabled
    }

    static func identity(
        _ running: NSRunningApplication?
    ) -> (id: String, name: String)? {

        guard let running,
              running.activationPolicy != .prohibited,
              running.processIdentifier !=
                  ProcessInfo.processInfo.processIdentifier,
              let bundle = running.bundleIdentifier,
              !bundle.isEmpty
        else {
            return nil
        }

        let excluded = [
            "com.apple.loginwindow",
            "com.apple.dock",
            "com.apple.WindowManager",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.Spotlight",
            Bundle.main.bundleIdentifier ?? "com.local.keycat"
        ]

        guard !excluded.contains(bundle) else {
            return nil
        }

        guard !bundle.lowercased().contains(".helper"),
              !bundle.lowercased().contains(".updater")
        else {
            return nil
        }

        let name = running.localizedName ?? bundle

        return (
            String(bundle.prefix(120)),
            String(name.prefix(100))
        )
    }

    private func idleTime() -> TimeInterval {

        let types: [CGEventType] = [
            .keyDown,
            .flagsChanged,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .mouseMoved,
            .scrollWheel
        ]

        return types.map {
            CGEventSource.secondsSinceLastEventType(
                .combinedSessionState,
                eventType: $0
            )
        }.min() ?? 0
    }

    func start() {

        guard timer == nil else { return }

        startedAt = now
        lastTick = now

        // Establish a silent startup baseline.
        // Never treat existing applications as newly opened.
        let current = workspace.frontmostApplication

        foregroundPID = current?.processIdentifier
        foregroundID = Self.identity(current)?.id

        rememberForeground(current)

        seenForeground = Set(
            workspace.runningApplications.map {
                $0.processIdentifier
            }
        )

        if DeskCatFeatures.enabled(.windowActivity), let finder =
            NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.finder"
            ).first {

            windowMonitor(for: finder).seedFinder()
        }


        let names: [Notification.Name] = [

            NSWorkspace.willLaunchApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,

            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.screensDidWakeNotification,

            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]

        for name in names {

            let token = workspace.notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] notification in

                MainActor.assumeIsolated {
                    self?.receive(notification)
                }
            }

            observers.append(token)
        }

        let clock = Timer(
            timeInterval: 1,
            repeats: true
        ) { [weak self] _ in

            MainActor.assumeIsolated {
                self?.tick()
            }
        }

        clock.tolerance = 0.10
        timer = clock

        let fastClock = Timer(
            timeInterval: 0.2,
            repeats: true
        ) { [weak self] _ in

            MainActor.assumeIsolated {
                self?.fastClosureTick()
            }
        }

        fastClock.tolerance = 0.02
        fastClosureTimer = fastClock

        startNativeMenuMonitor()

        RunLoop.main.add(
            fastClock,
            forMode: .common
        )

        RunLoop.main.add(
            clock,
            forMode: .common
        )

        DispatchQueue.main.async { [weak self] in
            self?.tick()
        }

        app?.log(
            "App activity V4: baseline ready; no fixed startup delay"
        )
    }

    func stop() {

        timer?.invalidate()
        timer = nil

        fastClosureTimer?.invalidate()
        fastClosureTimer = nil

        stopNativeMenuMonitor()

        resetExitTracking()

        for token in observers {
            workspace.notificationCenter.removeObserver(token)
        }

        observers.removeAll()

        resetWindowMonitors()
    }

    private func resetBaseline() {

        resetExitTracking()

        foregroundPID =
            workspace.frontmostApplication?.processIdentifier

        foregroundID =
            Self.identity(
                workspace.frontmostApplication
            )?.id

        lastTick = now
        startedAt = now

        recentlyLaunched.removeAll()
        launchHints.removeAll()
        quitRequests.removeAll()

        seenForeground = Set(
            workspace.runningApplications.map {
                $0.processIdentifier
            }
        )

        resetWindowMonitors()
    }

    private func receive(_ notification: Notification) {

        switch notification.name {

        case NSWorkspace.willSleepNotification,
             NSWorkspace.screensDidSleepNotification:

            sleeping = true
            resetBaseline()
            return

        case NSWorkspace.didWakeNotification,
             NSWorkspace.screensDidWakeNotification:

            sleeping = false
            resetBaseline()
            return

        case NSWorkspace.sessionDidResignActiveNotification:

            sessionActive = false
            resetBaseline()
            return

        case NSWorkspace.sessionDidBecomeActiveNotification:

            sessionActive = true
            resetBaseline()
            return

        default:
            break
        }

        guard let running = notification.userInfo?[
            NSWorkspace.applicationUserInfoKey
        ] as? NSRunningApplication
        else {
            return
        }

        if notification.name ==
            NSWorkspace.didTerminateApplicationNotification {

            finishApplication(
                pid: running.processIdentifier,
                fallback: running
            )

            return
        }

        guard let identity = Self.identity(running)
        else {
            return
        }

        let pid = running.processIdentifier
        let name = identity.name

        switch notification.name {

        case NSWorkspace.willLaunchApplicationNotification:

            // Startup suppression applies ONLY to
            // new-app launch classification.

            if enabled,
               now >= 90,
               interactionIdle() < 3 {

                launchHints[identity.id] = now
            }

        case NSWorkspace.didLaunchApplicationNotification:

            recentExitReports.removeValue(forKey: pid)

            let hint = launchHints.removeValue(
                forKey: identity.id
            )

            let recentIntent =
                hint.map { now - $0 < 20 } ?? false

            if enabled,
               now >= 90,
               recentIntent || recentLaunchInput(running) {

                recentlyLaunched[pid] = now
            }

        case NSWorkspace.didActivateApplicationNotification:

            DispatchQueue.main.asyncAfter(
                deadline: .now() + 0.18
            ) { [weak self] in

                self?.reconcileForeground()
            }

        case NSWorkspace.didHideApplicationNotification:

            guard enabled else { return }

            record(
                "app_event_hide",
                identity: identity
            )

            if idleTime() < 4 {
                announce("隐藏了 " + name)
            }

        case NSWorkspace.didUnhideApplicationNotification:

            guard enabled else { return }

            record(
                "app_event_unhide",
                identity: identity
            )

            if idleTime() < 4 {
                announce("恢复显示 " + name)
            }

        default:
            break
        }
    }

    private func record(
        _ category: String,
        identity: (id: String, name: String),
        count: Int64 = 1,
        timeMS: Int64? = nil
    ) {

        guard enabled else { return }

        app?.inputStatistics.record(
            category,
            identity.name,
            identity.id,
            timeMS: timeMS,
            count: count
        )
    }

    private func announce(
        _ message: String,
        priority: Bool = false
    ) {

        guard mayAnnounce,
              let app
        else {
            return
        }

        let clean = String(
            message
                .replacingOccurrences(
                    of: "\n",
                    with: " "
                )
                .prefix(36)
        )

        guard !clean.isEmpty else {
            return
        }

        if clean == lastBubbleText &&
           now - lastBubbleAt < 0.9 {
            return
        }

        // The web layer manages the activity queue.
        // Do not discard unrelated system events here.

        guard let data = try? JSONSerialization.data(
            withJSONObject: [clean]
        ),

        let json = String(
            data: data,
            encoding: .utf8
        )

        else {
            return
        }

        lastBubbleText = clean
        lastBubbleAt = now

        // Only the main cat announces system activity.
        app.main.js(
            "cat.activityBubble(\(json)[0],\(priority))"
        )
    }

    private func reconcileForeground() {

        guard let running =
            workspace.frontmostApplication,

              let identity =
                Self.identity(running)

        else {
            return
        }

        rememberForeground(running)

        let pid = running.processIdentifier

        guard foregroundPID != pid ||
              foregroundID != identity.id
        else {
            return
        }

        foregroundPID = pid
        foregroundID = identity.id

        lastTick = now

        guard enabled else {
            return
        }

        if identity.id == "com.apple.finder", app?.systemStateMonitor.desktopTransition == true {
            return
        }

        let firstUse =
            seenForeground.insert(pid).inserted

        let launchTime =
            recentlyLaunched.removeValue(forKey: pid)

        let launchHint =
            launchHints.removeValue(forKey: identity.id)

        let recentLaunch =
            launchTime.map { now - $0 < 20 } ?? false

        let recentIntent =
            launchHint.map { now - $0 < 20 } ?? false

        let opened =
            firstUse &&
            now >= 90 &&
            (
                recentLaunch ||
                recentIntent ||
                recentLaunchInput(running)
            )

        if opened {

            record(
                "app_event_open",
                identity: identity
            )

            announce(
                "打开了 " + identity.name,
                priority: true
            )

        } else {

            record(
                "app_event_activate",
                identity: identity
            )

            if mayAnnounce &&
               idleTime() < 5 {

                announce(
                    "切换到 " + identity.name
                )
            }
        }
    }

    private func tick() {

        let t = now
        let elapsed = t - lastTick

        lastTick = t

        guard enabled else {

            foregroundPID =
                workspace.frontmostApplication?
                    .processIdentifier

            foregroundID = Self.identity(
                workspace.frontmostApplication
            )?.id

            resetWindowMonitors()

            resetExitTracking()

            recentlyLaunched.removeAll()
            launchHints.removeAll()
            quitRequests.removeAll()

            startedAt = now

            seenForeground = Set(
                workspace.runningApplications.map {
                    $0.processIdentifier
                }
            )

            return
        }

        let capturing = app?.screenshots.isCapturing == true
        if !capturing {
            pollTerminatedApplications()
            maintainWindowMonitors()
        }

        launchHints = launchHints.filter {
            t - $0.value < 20
        }

        quitRequests = quitRequests.filter {
            t - $0.value < 15
        }

        recentlyLaunched = recentlyLaunched.filter {
            t - $0.value < 30
        }

        guard let running = workspace.frontmostApplication,
              let identity = Self.identity(running)
        else {

            foregroundPID = nil
            foregroundID = nil

            return
        }

        rememberForeground(running)

        let sameApplication =
            foregroundPID == running.processIdentifier &&
            foregroundID == identity.id

        if !sameApplication {

            reconcileForeground()
        }

        let idle = idleTime()

        if sameApplication &&
           elapsed > 0 &&
           elapsed < 2.5 {

            let count = Int64(
                (elapsed * 1000).rounded()
            )

            let wall = Int64(
                Date().timeIntervalSince1970 * 1000
            )

            // Minute buckets reduce database growth.
            let minute = wall / 60000 * 60000

            record(
                "app_foreground_ms",
                identity: identity,
                count: count,
                timeMS: minute
            )

            if idle < idleThreshold {

                record(
                    "app_active_ms",
                    identity: identity,
                    count: count,
                    timeMS: minute
                )
            }
        }

        // Only inspect the foreground app. Time statistics above remain live
        // during capture; synchronous accessibility inspection is deferred.
        if !capturing && DeskCatFeatures.enabled(.windowActivity) && idle < idleThreshold {

            let monitor = windowMonitor(
                for: running
            )

            let sameMonitor =
                lastSampledPID ==
                running.processIdentifier

            lastSampledPID =
                running.processIdentifier

            let events = monitor.sample(
                running,
                name: identity.name,
                allowChanges: mayAnnounce &&
                              sameApplication &&
                              sameMonitor &&
                              idle < 5,
                allowFolderChange: mayAnnounce &&
                                   idle < 5
            )

            for event in events {

                // V7 owns all layout events.
                if isLegacyLayoutEvent(
                    category: event.category,
                    message: event.message
                ) {
                    continue
                }

                record(
                    event.category,
                    identity: identity
                )

                announce(
                    event.message,
                    priority:
                        event.category == "app_event_minimize" ||
                        event.category == "app_event_restore"
                )
            }
        }
    }

    static func recordInput(
        store: DeskCatStatisticsStore,
        category: String,
        count: Int64
    ) {

        guard DeskCatFeatures.enabled(.appInputStatistics), !IsSecureEventInputEnabled() else {
            return
        }

        let target: String

        switch category {

        case "keyboard":
            target = "app_input_keyboard"

        case "modifier":
            target = "app_input_modifier"

        case "key_repeat":
            target = "app_input_repeat"

        case "shortcut":
            target = "app_input_shortcut"

        case "mouse_click":
            target = "app_input_mouse"

        case "mouse_scroll":
            target = "app_input_scroll"

        case "trackpad_click":
            target = "app_input_trackpad"

        case "trackpad_gesture":
            target = "app_input_gesture"

        case "clipboard_copy":
            target = "app_input_copy"

        case "clipboard_paste":
            target = "app_input_paste"

        default:
            return
        }

        guard let identity = identity(
            NSWorkspace.shared.frontmostApplication
        ) else {
            return
        }

        let wall = Int64(
            Date().timeIntervalSince1970 * 1000
        )

        let minute = wall / 60000 * 60000

        // Store only category counts.
        // Do not associate actual characters with app identity.
        store.record(
            target,
            identity.name,
            identity.id,
            timeMS: minute,
            count: count
        )
    }
}
