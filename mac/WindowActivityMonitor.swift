import Cocoa
import ApplicationServices
import CoreGraphics

@MainActor
final class DeskCatWindowActivityMonitor {

    struct Event {
        let category: String
        let message: String
    }

    private struct Snapshot {

        let element: AXUIElement

        let minimized: Bool
        let fullscreen: Bool

        let layout: String?
    }

    private struct CreationCandidate {

        let element: AXUIElement
        let observedAt: TimeInterval

        var id: CGWindowID?
        var confirmations = 0
    }

    private struct DestructionCandidate {

        let observedAt: TimeInterval

        var confirmations = 0
    }

    var onImmediateEvent: ((Event, pid_t) -> Void)?

    private struct FastLayoutState {

        let window: AXUIElement

        var current: String

        var pending: String?

        var pendingFrame: CGRect?

        var pendingSince: TimeInterval = 0
    }

    private var fastLayout: FastLayoutState?

    private var lastLayoutProbe: TimeInterval = -100

    private var layoutDirtyUntil: TimeInterval = 0

    private var lastLayoutNotificationAt:
        TimeInterval = -100

    var hasRecentLayoutWork: Bool {

        uptime < layoutDirtyUntil ||
        fastLayout?.pending != nil ||
        nativeCandidate != nil
    }

    func resetFastLayoutBaseline() {

        nativeBaseline = nil

        nativeCandidate = nil

        fastLayout = nil

        lastLayoutProbe = -100

        layoutDirtyUntil = 0
    }

    private func classifyFastLayout(
        window: AXUIElement,
        rect: CGRect
    ) -> String {

        if bool(window, "AXFullScreen") == true {
            return "fullscreen"
        }

        guard let primary = NSScreen.screens.first
        else {
            return "normal"
        }

        // Convert AppKit bottom-left coordinates into
        // the top-left global AX coordinate system.

        let screens = NSScreen.screens.map { screen in

            let visible = screen.visibleFrame

            return CGRect(
                x: visible.minX,
                y: primary.frame.maxY - visible.maxY,
                width: visible.width,
                height: visible.height
            )
        }

        func overlap(_ screen: CGRect) -> CGFloat {

            let r = screen.intersection(rect)

            return r.isNull ? 0 : r.width * r.height
        }

        guard let screen = screens.max(
            by: { overlap($0) < overlap($1) }
        ),

        overlap(screen) > 0

        else {
            return "normal"
        }

        let x = screen.minX
        let y = screen.minY

        let width = screen.width
        let height = screen.height

        func target(
            _ nx: CGFloat,
            _ ny: CGFloat,
            _ nw: CGFloat,
            _ nh: CGFloat
        ) -> CGRect {

            CGRect(
                x: x + nx * width,
                y: y + ny * height,
                width: nw * width,
                height: nh * height
            )
        }

        let targets: [(String, CGRect)] = [
            ("maximize", target(0.0000000000, 0.0000000000, 1.0000000000, 1.0000000000)),
            ("left", target(0.0000000000, 0.0000000000, 0.5000000000, 1.0000000000)),
            ("right", target(0.5000000000, 0.0000000000, 0.5000000000, 1.0000000000)),
            ("center_half", target(0.2500000000, 0.0000000000, 0.5000000000, 1.0000000000)),
            ("top", target(0.0000000000, 0.0000000000, 1.0000000000, 0.5000000000)),
            ("bottom", target(0.0000000000, 0.5000000000, 1.0000000000, 0.5000000000)),
            ("top_left", target(0.0000000000, 0.0000000000, 0.5000000000, 0.5000000000)),
            ("top_right", target(0.5000000000, 0.0000000000, 0.5000000000, 0.5000000000)),
            ("bottom_left", target(0.0000000000, 0.5000000000, 0.5000000000, 0.5000000000)),
            ("bottom_right", target(0.5000000000, 0.5000000000, 0.5000000000, 0.5000000000)),
            ("first_third", target(0.0000000000, 0.0000000000, 0.3333333333, 1.0000000000)),
            ("center_third", target(0.3333333333, 0.0000000000, 0.3333333333, 1.0000000000)),
            ("last_third", target(0.6666666667, 0.0000000000, 0.3333333333, 1.0000000000)),
            ("first_two_thirds", target(0.0000000000, 0.0000000000, 0.6666666667, 1.0000000000)),
            ("center_two_thirds", target(0.1666666667, 0.0000000000, 0.6666666667, 1.0000000000)),
            ("last_two_thirds", target(0.3333333333, 0.0000000000, 0.6666666667, 1.0000000000)),
            ("first_fourth", target(0.0000000000, 0.0000000000, 0.2500000000, 1.0000000000)),
            ("second_fourth", target(0.2500000000, 0.0000000000, 0.2500000000, 1.0000000000)),
            ("third_fourth", target(0.5000000000, 0.0000000000, 0.2500000000, 1.0000000000)),
            ("last_fourth", target(0.7500000000, 0.0000000000, 0.2500000000, 1.0000000000)),
            ("first_three_fourths", target(0.0000000000, 0.0000000000, 0.7500000000, 1.0000000000)),
            ("center_three_fourths", target(0.1250000000, 0.0000000000, 0.7500000000, 1.0000000000)),
            ("last_three_fourths", target(0.2500000000, 0.0000000000, 0.7500000000, 1.0000000000)),
            ("top_left_sixth", target(0.0000000000, 0.0000000000, 0.3333333333, 0.5000000000)),
            ("top_center_sixth", target(0.3333333333, 0.0000000000, 0.3333333333, 0.5000000000)),
            ("top_right_sixth", target(0.6666666667, 0.0000000000, 0.3333333333, 0.5000000000)),
            ("bottom_left_sixth", target(0.0000000000, 0.5000000000, 0.3333333333, 0.5000000000)),
            ("bottom_center_sixth", target(0.3333333333, 0.5000000000, 0.3333333333, 0.5000000000)),
            ("bottom_right_sixth", target(0.6666666667, 0.5000000000, 0.3333333333, 0.5000000000))
        ]

        // Compare all candidates instead of returning
        // the first approximate match.

        let tx = max(16, min(48, width * 0.028))
        let ty = max(16, min(48, height * 0.04))

        var best: (String, CGFloat)?

        for (layout, candidate) in targets {

            let dx1 = abs(rect.minX - candidate.minX)
            let dx2 = abs(rect.maxX - candidate.maxX)
            let dy1 = abs(rect.minY - candidate.minY)
            let dy2 = abs(rect.maxY - candidate.maxY)

            guard dx1 <= tx,
                  dx2 <= tx,
                  dy1 <= ty,
                  dy2 <= ty
            else {
                continue
            }

            let score =
                (dx1 + dx2) / width +
                (dy1 + dy2) / height

            if best == nil || score < best!.1 {
                best = (layout, score)
            }
        }

        if let best {
            return best.0
        }

        // Unknown is not restore.

        return "normal"
    }

    private func fastLayoutMessage(
        _ layout: String,
        name: String
    ) -> String {

        switch layout {

        case "maximize":
            return "最大化了 " + name

        case "fullscreen":
            return name + " 进入全屏"

        case "left": return name + " 窗口：左半屏"
        case "right": return name + " 窗口：右半屏"
        case "center_half": return name + " 窗口：中间半屏"
        case "top": return name + " 窗口：上半屏"
        case "bottom": return name + " 窗口：下半屏"
        case "top_left": return name + " 窗口：左上"
        case "top_right": return name + " 窗口：右上"
        case "bottom_left": return name + " 窗口：左下"
        case "bottom_right": return name + " 窗口：右下"
        case "first_third": return name + " 窗口：左首 1/3"
        case "center_third": return name + " 窗口：中间 1/3"
        case "last_third": return name + " 窗口：右首 1/3"
        case "first_two_thirds": return name + " 窗口：左侧 2/3"
        case "center_two_thirds": return name + " 窗口：中间 2/3"
        case "last_two_thirds": return name + " 窗口：右侧 2/3"
        case "first_fourth": return name + " 窗口：左首 1/4"
        case "second_fourth": return name + " 窗口：左二 1/4"
        case "third_fourth": return name + " 窗口：右二 1/4"
        case "last_fourth": return name + " 窗口：右首 1/4"
        case "first_three_fourths": return name + " 窗口：左侧 3/4"
        case "center_three_fourths": return name + " 窗口：中间 3/4"
        case "last_three_fourths": return name + " 窗口：右侧 3/4"
        case "top_left_sixth": return name + " 窗口：左上 1/6"
        case "top_center_sixth": return name + " 窗口：中上 1/6"
        case "top_right_sixth": return name + " 窗口：右上 1/6"
        case "bottom_left_sixth": return name + " 窗口：左下 1/6"
        case "bottom_center_sixth": return name + " 窗口：中下 1/6"
        case "bottom_right_sixth": return name + " 窗口：右下 1/6"

        default:
            return name + " 窗口已调整"
        }
    }

    private func layoutFramesMatch(
        _ a: CGRect,
        _ b: CGRect
    ) -> Bool {

        abs(a.minX - b.minX) <= 3 &&
        abs(a.minY - b.minY) <= 3 &&
        abs(a.width - b.width) <= 3 &&
        abs(a.height - b.height) <= 3
    }

    func probeFastLayout(
        running: NSRunningApplication,
        name: String,
        allowChanges: Bool
    ) {

        let t = uptime

        guard t - lastLayoutProbe >= 0.12,
              !running.isTerminated,
              !running.isHidden
        else {
            return
        }

        lastLayoutProbe = t

        confirmNativeLayout(
            running: running,
            name: name
        )

        let pid = running.processIdentifier

        let root = AXUIElementCreateApplication(pid)

        AXUIElementSetMessagingTimeout(root, 0.08)

        guard let window = element(
            root,
            "AXFocusedWindow"
        ) else {

            fastLayout = nil

            return
        }

        AXUIElementSetMessagingTimeout(window, 0.08)

        guard isStandardWindow(window),
              bool(window, "AXMinimized") != true,
              let rect = frame(window),
              rect.width >= 100,
              rect.height >= 70
        else {
            fastLayout = nil
            return
        }

        if nativeCandidate == nil {

            nativeBaseline = NativeLayoutBaseline(
                window: window,
                rect: rect,
                sampledAt: t
            )
        }

        let layout = classifyFastLayout(
            window: window,
            rect: rect
        )

        // A new focused window is a silent baseline,
        // not a window-arrangement event.

        guard var state = fastLayout,
              CFEqual(state.window, window),
              allowChanges
        else {

            fastLayout = FastLayoutState(
                window: window,
                current: layout
            )

            return
        }

        // Do not report intermediate positions while
        // the user is dragging a window.

        if CGEventSource.buttonState(
            .combinedSessionState,
            button: .left
        ) {

            state.pending = nil
            state.pendingFrame = nil

            fastLayout = state

            return
        }

        if layout == state.current {

            state.pending = nil
            state.pendingFrame = nil

            fastLayout = state

            return
        }

        // The target layout and actual frame must
        // remain stable across independent samples.

        guard state.pending == layout,

              let pendingFrame = state.pendingFrame,

              layoutFramesMatch(pendingFrame, rect)

        else {

            state.pending = layout
            state.pendingFrame = rect
            state.pendingSince = t

            fastLayout = state

            layoutDirtyUntil = t + 1

            return
        }

        // Ordinary-window transitions receive a little
        // extra settling time to avoid animation noise.

        let settle: TimeInterval =
            layout == "normal" ? 0.6 : 0.22

        guard t - lastLayoutNotificationAt >= 0.18
        else {
            return
        }

        guard t - state.pendingSince >= settle
        else {
            return
        }

        state.current = layout
        state.pending = nil
        state.pendingFrame = nil

        fastLayout = state

        // Never call an unrecognized geometry a restore.
        // Only explicit restore actions can use that name.

        // Rectangle is the sole source of arrangement events.
        // Geometry must never be interpreted as an action.
        // Native AX fullscreen remains an independent system state.

        guard layout == "fullscreen"
        else {
            return
        }

        onImmediateEvent?(
            Event(
                category: "app_event_layout_v8",
                message: fastLayoutMessage(
                    layout,
                    name: name
                )
            ),
            pid
        )
    }

    private struct NativeLayoutBaseline {

        let window: AXUIElement

        let rect: CGRect

        let sampledAt: TimeInterval
    }

    private struct NativeLayoutCandidate {

        let window: AXUIElement

        let before: CGRect

        let label: String

        let startedAt: TimeInterval

        var lastFrame: CGRect?

        var stableSince: TimeInterval = 0
    }

    private var nativeBaseline: NativeLayoutBaseline?

    private var nativeCandidate: NativeLayoutCandidate?

    private var nativeLastReport: TimeInterval = -100

    private var nativeLastLabel = ""

    private func nativeDebug(_ message: String) {

        guard ProcessInfo.processInfo.environment[
            "DESKCAT_ACTIVITY_DEBUG"
        ] == "1" else {
            return
        }

        NSLog("DeskCat native layout: %@", message)
    }

    private func nativeParent(
        _ node: AXUIElement
    ) -> AXUIElement? {

        guard let value = attribute(node, "AXParent"),

              CFGetTypeID(value) ==
                  AXUIElementGetTypeID()

        else {
            return nil
        }

        return (value as! AXUIElement)
    }

    // Recognize semantic menu actions, never ordinary
    // window geometry or arbitrary buttons.

    private func nativeActionLabel(
        _ hit: AXUIElement
    ) -> String? {

        var node: AXUIElement? = hit

        var selectedTitle: String?

        var nativePalette = false

        for _ in 0..<8 {

            guard let current = node
            else {
                break
            }

            AXUIElementSetMessagingTimeout(
                current,
                0.08
            )

            let role =
                attribute(current, "AXRole")
                    as? String ?? ""

            let subrole =
                attribute(current, "AXSubrole")
                    as? String ?? ""

            if role == "AXMenuItem" {

                let title =
                    attribute(current, "AXTitle")
                        as? String ?? ""

                let identifier =
                    attribute(current, "AXIdentifier")
                        as? String ?? ""

                if selectedTitle == nil,

                   identifier == "handleMenuItemInvocation:",

                   !title.isEmpty {

                    selectedTitle = title
                }

                if subrole == "AXInlinePalette" {

                    let groups: Set<String> = [
                        "移动与调整大小",
                        "移动和调整大小",
                        "填充与排列",
                        "填充和排列",
                        "Move & Resize",
                        "Fill & Arrange"
                    ]

                    if groups.contains(title) {

                        nativePalette = true
                    }
                }
            }

            if role == "AXApplication" ||
               role == "AXWindow" {

                break
            }

            node = nativeParent(current)
        }

        guard nativePalette,
              let title = selectedTitle
        else {
            return nil
        }

        let labels: [String: String] = [

            "左侧": "靠左",
            "右侧": "靠右",
            "顶部": "靠上",
            "底部": "靠下",

            "左边": "靠左",
            "右边": "靠右",
            "上方": "靠上",
            "下方": "靠下",
            "上半部分": "靠上",
            "下半部分": "靠下",

            "填充": "填充",
            "居中": "居中",
            "恢复": "恢复",
            "还原": "恢复",

            "Left": "靠左",
            "Right": "靠右",
            "Top": "靠上",
            "Bottom": "靠下",
            "Fill": "填充",
            "Center": "居中",
            "Restore": "恢复"
        ]

        nativeDebug("Menu action: " + title)

        // Preserve the real action title for additional
        // system palette options rather than guessing.

        return labels[title] ?? title
    }

    private func acceptNativeAction(
        _ element: AXUIElement
    ) {

        guard let pid = lastPID,

              let baseline = nativeBaseline,

              uptime - baseline.sampledAt < 3,

              let label = nativeActionLabel(element)

        else {
            return
        }

        var owner: pid_t = 0

        guard AXUIElementGetPid(
            element,
            &owner
        ) == .success,

        owner == pid

        else {
            return
        }

        if let pending = nativeCandidate,

           pending.label == label,

           CFEqual(
               pending.window,
               baseline.window
           ),

           uptime - pending.startedAt < 1 {

            return
        }

        if nativeLastLabel == label &&
           uptime - nativeLastReport < 0.35 {

            return
        }

        nativeCandidate = NativeLayoutCandidate(
            window: baseline.window,
            before: baseline.rect,
            label: label,
            startedAt: uptime
        )

        layoutDirtyUntil = uptime + 2

        nativeDebug("Accepted action: " + label)
    }

    // Passive mouse hit testing, using the same AX
    // interface verified by NativeWindowProbe.

    func captureNativeMenuClick(
        at point: CGPoint
    ) {

        guard nativeBaseline != nil
        else {
            return
        }

        let system = AXUIElementCreateSystemWide()

        AXUIElementSetMessagingTimeout(
            system,
            0.08
        )

        var hit: AXUIElement?

        guard AXUIElementCopyElementAtPosition(
            system,
            Float(point.x),
            Float(point.y),
            &hit
        ) == .success,

        let hit

        else {
            return
        }

        acceptNativeAction(hit)
    }

    private func confirmNativeLayout(
        running: NSRunningApplication,
        name: String
    ) {

        guard var candidate = nativeCandidate
        else {
            return
        }

        let t = uptime

        guard t - candidate.startedAt < 3,

              !running.isHidden,

              !running.isTerminated

        else {

            nativeCandidate = nil

            return
        }

        guard bool(
            candidate.window,
            "AXMinimized"
        ) != true,

        let rect = frame(candidate.window)

        else {
            return
        }

        // The action must actually change the target
        // window. Hovering alone cannot produce an event.

        guard !layoutFramesMatch(
            candidate.before,
            rect
        ) else {

            candidate.lastFrame = nil

            nativeCandidate = candidate

            return
        }

        if let previous = candidate.lastFrame,

           layoutFramesMatch(previous, rect) {

            guard t - candidate.stableSince >= 0.12
            else {
                return
            }

            nativeCandidate = nil

            nativeLastReport = t

            nativeLastLabel = candidate.label

            nativeBaseline = NativeLayoutBaseline(
                window: candidate.window,
                rect: rect,
                sampledAt: t
            )

            nativeDebug(
                "Confirmed: " + candidate.label
            )

            onImmediateEvent?(
                Event(
                    category: "app_event_native_layout",
                    message: name + " 窗口：" +
                             candidate.label
                ),
                running.processIdentifier
            )

        } else {

            candidate.lastFrame = rect

            candidate.stableSince = t

            nativeCandidate = candidate
        }
    }

    private var windowObserver: AXObserver?
    private var lastObserverAttempt: TimeInterval = -100
    private var destructionRetryAfter: [CGWindowID: TimeInterval] = [:]

    private var watchedWindows:
        [CGWindowID: AXUIElement] = [:]

    private var knownWindowIDs =
        Set<CGWindowID>()

    private var creationCandidates:
        [CreationCandidate] = []

    private var destructionCandidates:
        [CGWindowID: DestructionCandidate] = [:]

    private var serverBaselineReady = false

    private var closeTrackedWindows:
        [CGWindowID: AXUIElement] = [:]

    private var closeMissingSamples:
        [CGWindowID: DestructionCandidate] = [:]

    private func closeDebug(_ message: String) {
        guard ProcessInfo.processInfo.environment[
            "DESKCAT_ACTIVITY_DEBUG"
        ] == "1" else { return }

        NSLog("DeskCat window close: %@", message)
    }

    private var recentServerBirths:
        [CGWindowID: TimeInterval] = [:]

    private var missingSince:
        [CGWindowID: TimeInterval] = [:]

    var hasPendingClosures: Bool {
        !destructionCandidates.isEmpty ||
        !closeMissingSamples.isEmpty
    }

    var hasRecentCloseWork: Bool {

        destructionCandidates.values.contains {
            uptime - $0.observedAt < 2
        } ||

        closeMissingSamples.values.contains {
            uptime - $0.observedAt < 2
        }
    }

    func processPendingClosures(
        serverIDs: Set<CGWindowID>
    ) {

        guard !closeTrackedWindows.isEmpty,
              let pid = lastPID,

              let running = NSRunningApplication(
                processIdentifier: pid
              ),

              !running.isTerminated,

              let identity =
                DeskCatAppActivityMonitor.identity(running)

        else {
            return
        }

        // Hiding an application is not closing its windows.

        if running.isHidden {
            closeMissingSamples.removeAll()
            destructionCandidates.removeAll()
            return
        }

        let t = uptime

        // The actual WindowServer window still exists.
        // Ignore misleading AX destruction notifications.

        for id in closeTrackedWindows.keys {

            if serverIDs.contains(id) {

                closeMissingSamples.removeValue(
                    forKey: id
                )

                if let pending = destructionCandidates[id],
                   t - pending.observedAt > 6 {

                    destructionCandidates.removeValue(
                        forKey: id
                    )
                }
            }
        }

        let missing = closeTrackedWindows.keys.filter {
            !serverIDs.contains($0)
        }

        guard !missing.isEmpty else {
            return
        }

        // Query AX only when a verified WindowServer ID
        // actually disappears.

        let root = AXUIElementCreateApplication(pid)

        AXUIElementSetMessagingTimeout(root, 0.12)

        let currentAXWindows = attribute(
            root,
            "AXWindows"
        ) as? [AXUIElement]

        for id in missing {

            guard let window = closeTrackedWindows[id]
            else {
                continue
            }

            AXUIElementSetMessagingTimeout(
                window,
                0.08
            )

            // Minimized windows may temporarily become
            // unavailable to parts of the window system.

            if bool(window, "AXMinimized") == true {

                closeMissingSamples.removeValue(
                    forKey: id
                )

                continue
            }

            // If the same AX window still exists,
            // the missing server ID is not enough evidence.

            if currentAXWindows?.contains(
                where: { CFEqual($0, window) }
            ) == true {

                closeMissingSamples.removeValue(
                    forKey: id
                )

                continue
            }

            var role: CFTypeRef?

            let roleStatus =
                AXUIElementCopyAttributeValue(
                    window,
                    kAXRoleAttribute as CFString,
                    &role
                )

            let axInvalid =
                roleStatus == .invalidUIElement

            // A successful AX window-list query or an
            // explicitly invalid AX object is required.
            // Timeouts alone do not mean closure.

            guard currentAXWindows != nil || axInvalid
            else {

                closeMissingSamples.removeValue(
                    forKey: id
                )

                continue
            }

            var candidate =
                closeMissingSamples[id] ??
                DestructionCandidate(
                    observedAt: t
                )

            candidate.confirmations += 1

            closeMissingSamples[id] = candidate

            if candidate.confirmations == 1 {

                closeDebug(
                    "Missing verified window \(id), "
                    + "app=\(identity.name), "
                    + "AX notification="
                    + String(destructionCandidates[id] != nil)
                )
            }

            // Require two independent observations.
            // Never generate events from window counts.

            // An explicit AX destruction notification,
            // an invalid AX object and a missing server ID
            // provide independent closure evidence.

            let confirmedByNotification =

                axInvalid &&

                destructionCandidates[id].map {
                    t - $0.observedAt < 2
                } == true

            // Without a destruction notification,
            // retain the two-sample verification.

            let confirmedBySampling =

                candidate.confirmations >= 2 &&

                t - candidate.observedAt >= 0.16

            guard confirmedByNotification ||
                  confirmedBySampling
            else {
                continue
            }

            closeDebug(
                "Confirmed closed window \(id), "
                + "app=\(identity.name)"
            )

            closeMissingSamples.removeValue(forKey: id)
            closeTrackedWindows.removeValue(forKey: id)
            destructionRetryAfter.removeValue(forKey: id)

            destructionCandidates.removeValue(forKey: id)
            missingSince.removeValue(forKey: id)

            recentServerBirths.removeValue(forKey: id)

            if let observer = windowObserver,
               let element = watchedWindows.removeValue(
                    forKey: id
               ) {

                removeWindowNotifications(
                    observer: observer,
                    element: element
                )
            }

            previousWindows.removeAll {
                CFEqual($0.element, window)
            }

            if let focused = previousFocused,
               CFEqual(focused, window) {

                previousFocused = nil
                previousLayout = nil

                pendingLayout = nil
                pendingCount = 0
            }

            // Both the AX and WindowServer identities
            // are gone. Emit exactly one closure event.

            onImmediateEvent?(
                Event(
                    category: "app_event_window_closed",
                    message: "关闭了 "
                           + identity.name
                           + " 窗口"
                ),
                pid
            )
        }
    }

    private var observerStartedAt: TimeInterval = 0

    private var lastPID: pid_t?

    private var uptime: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private func clearObserver() {

        resetFastLayoutBaseline()

        if let observer = windowObserver {

            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                CFRunLoopMode.commonModes
            )
        }

        windowObserver = nil
        lastObserverAttempt = -100
        destructionRetryAfter.removeAll()

        watchedWindows.removeAll()
        knownWindowIDs.removeAll()
        closeTrackedWindows.removeAll()
        closeMissingSamples.removeAll()
        recentServerBirths.removeAll()
        missingSince.removeAll()

        creationCandidates.removeAll()
        destructionCandidates.removeAll()

        serverBaselineReady = false
    }

    private func installObserver(
        pid: pid_t,
        root: AXUIElement
    ) {

        guard windowObserver == nil, uptime - lastObserverAttempt >= 5
        else { return }
        lastObserverAttempt = uptime

        var observer: AXObserver?

        let result = AXObserverCreate(
            pid,
            { _, element, notification, context in

                guard let context else { return }

                MainActor.assumeIsolated {

                    let monitor = Unmanaged<
                        DeskCatWindowActivityMonitor
                    >
                    .fromOpaque(context)
                    .takeUnretainedValue()

                    monitor.receiveWindowNotification(
                        element,
                        notification: notification as String
                    )
                }
            },
            &observer
        )

        guard result == .success,
              let observer
        else {
            return
        }

        windowObserver = observer
        observerStartedAt = uptime

        let context =
            Unmanaged.passUnretained(self).toOpaque()

        let registration = AXObserverAddNotification(
            observer,
            root,
            kAXWindowCreatedNotification as CFString,
            context
        )

        if registration != .success &&
           registration != .notificationAlreadyRegistered {

            // Unsupported applications remain silent.
            // Never fall back to window-count guessing.

            NSLog(
                "DeskCat: AX window creation notification unsupported"
            )
        }

        let menuStatus = AXObserverAddNotification(
            observer,
            root,
            kAXMenuItemSelectedNotification as CFString,
            context
        )

        nativeDebug(
            "Menu notification registration: " +
            String(menuStatus.rawValue)
        )

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            CFRunLoopMode.commonModes
        )
    }

    private func receiveWindowNotification(
        _ element: AXUIElement,
        notification: String
    ) {

        if notification ==
            kAXMenuItemSelectedNotification {

            let recentClick =
                CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: .leftMouseDown
                ) < 0.35

            if recentClick {

                acceptNativeAction(element)
            }

            return
        }

        if [
            kAXWindowMovedNotification,
            kAXWindowResizedNotification,
            kAXMovedNotification,
            kAXResizedNotification
        ].contains(notification) {

            lastLayoutNotificationAt = uptime

            layoutDirtyUntil = uptime + 1.2

            return
        }

        if notification == kAXWindowMiniaturizedNotification ||
           notification == kAXWindowDeminiaturizedNotification {

            receiveMinimizeNotification(
                element,
                minimized:
                    notification == kAXWindowMiniaturizedNotification
            )

            return
        }

        guard serverBaselineReady,
              let pid = lastPID
        else {
            return
        }

        switch notification {

        case kAXWindowCreatedNotification:

            guard NSWorkspace.shared.frontmostApplication?
                    .processIdentifier == pid
            else {
                return
            }

            guard creationCandidates.count < 12
            else { return }

            guard !creationCandidates.contains(
                where: {
                    CFEqual($0.element, element)
                }
            )
            else {
                return
            }

            creationCandidates.append(

                CreationCandidate(
                    element: element,
                    observedAt: uptime,
                    id: nil
                )
            )

        case kAXUIElementDestroyedNotification:

            guard let match = watchedWindows.first(
                where: {
                    CFEqual($0.value, element)
                }
            )
            else {
                return
            }

            destructionCandidates[match.key] =
                DestructionCandidate(
                    observedAt: uptime
                )

        default:
            break
        }
    }

    private func receiveMinimizeNotification(
        _ element: AXUIElement,
        minimized: Bool
    ) {

        guard serverBaselineReady,

              let pid = lastPID,

              let running = NSRunningApplication(
                processIdentifier: pid
              ),

              let identity =
                DeskCatAppActivityMonitor.identity(running),

              let index = previousWindows.firstIndex(
                where: {
                    CFEqual($0.element, element)
                }
              )

        else {
            return
        }

        let previous = previousWindows[index]

        // Ignore duplicate notifications and events
        // already detected by the polling fallback.
        guard previous.minimized != minimized
        else {
            return
        }

        // Update the same snapshot used by polling.
        // This prevents double counting.
        previousWindows[index] = Snapshot(
            element: previous.element,
            minimized: minimized,
            fullscreen: previous.fullscreen,
            layout: previous.layout
        )

        let event = Event(

            category: minimized
                ? "app_event_minimize"
                : "app_event_restore",

            message: minimized
                ? "最小化了 " + identity.name
                : "恢复了 " + identity.name + " 窗口"
        )

        onImmediateEvent?(event, pid)
    }

    private func removeWindowNotifications(
        observer: AXObserver,
        element: AXUIElement
    ) {

        for notification in [

            kAXUIElementDestroyedNotification,
            kAXWindowMiniaturizedNotification,
            kAXWindowDeminiaturizedNotification,
            kAXWindowMovedNotification,
            kAXWindowResizedNotification,
            kAXMovedNotification,
            kAXResizedNotification

        ] {

            _ = AXObserverRemoveNotification(
                observer,
                element,
                notification as CFString
            )
        }
    }

    private func serverWindows(
        pid: pid_t
    ) -> [CGWindowID: CGRect]? {

        guard let raw = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]]
        else {
            return nil
        }

        var result: [CGWindowID: CGRect] = [:]

        for item in raw {

            guard let owner = item[
                kCGWindowOwnerPID as String
            ] as? NSNumber,

            owner.int32Value == pid,

            let layer = item[
                kCGWindowLayer as String
            ] as? NSNumber,

            layer.intValue == 0,

            let number = item[
                kCGWindowNumber as String
            ] as? NSNumber,

            let bounds = item[
                kCGWindowBounds as String
            ] as? [String: Any],

            let rect = CGRect(
                dictionaryRepresentation:
                    bounds as CFDictionary
            ),

            rect.width >= 100,
            rect.height >= 70

            else {
                continue
            }

            result[number.uint32Value] = rect
        }

        return result
    }

    private func isStandardWindow(
        _ window: AXUIElement
    ) -> Bool {

        let role =
            attribute(window, "AXRole") as? String

        let subrole =
            attribute(window, "AXSubrole") as? String

        // Exclude sheets, dialogs, menus, popovers,
        // tooltips and floating inspector windows.

        return role == "AXWindow" &&
               subrole == "AXStandardWindow"
    }

    private func matchServerWindow(
        _ window: AXUIElement,
        server: [CGWindowID: CGRect]
    ) -> CGWindowID? {

        guard isStandardWindow(window),

              bool(window, "AXMinimized") != true,

              let rect = frame(window)

        else {
            return nil
        }

        let matches = server.filter {

            abs($0.value.minX - rect.minX) < 10 &&
            abs($0.value.minY - rect.minY) < 10 &&
            abs($0.value.width - rect.width) < 10 &&
            abs($0.value.height - rect.height) < 10
        }

        // If two real windows overlap exactly, their
        // identities cannot be established reliably.
        // Do not guess.

        guard matches.count == 1
        else {
            return nil
        }

        return matches.first?.key
    }

    private func observeDestruction(
        id: CGWindowID,
        element: AXUIElement
    ) {

        // An existing AX window may receive a different
        // WindowServer ID during a system transition.
        // This is not a window closure.

        let aliases = closeTrackedWindows.keys.filter {
            $0 != id &&
            closeTrackedWindows[$0].map {
                CFEqual($0, element)
            } == true
        }

        for oldID in aliases {
            closeTrackedWindows.removeValue(forKey: oldID)
            closeMissingSamples.removeValue(forKey: oldID)
            destructionCandidates.removeValue(forKey: oldID)
            // A server-ID alias for the same AX element keeps its registration.
            if let existing = watchedWindows.removeValue(forKey: oldID), watchedWindows[id] == nil {
                watchedWindows[id] = existing
            }
            if let retry = destructionRetryAfter.removeValue(forKey: oldID), destructionRetryAfter[id] == nil {
                destructionRetryAfter[id] = retry
            }
            missingSince.removeValue(forKey: oldID)
        }

        if closeTrackedWindows[id] == nil {
            closeDebug("Tracking verified window ID: " + String(id))
        }

        if let old = closeTrackedWindows[id], !CFEqual(old, element) {
            destructionRetryAfter.removeValue(forKey: id)
        }
        closeTrackedWindows[id] = element

        guard let observer = windowObserver
        else {
            return
        }

        if let existing = watchedWindows[id] {

            if CFEqual(existing, element) {
                return
            }

            removeWindowNotifications(
                observer: observer,
                element: existing
            )

            watchedWindows.removeValue(
                forKey: id
            )
        }

        // Some apps reject AX notifications. Keep the existing two-sample
        // close verification, but do not retry synchronous IPC every second.
        guard uptime >= (destructionRetryAfter[id] ?? -100) else { return }
        let result = AXObserverAddNotification(
            observer,
            element,
            kAXUIElementDestroyedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque()
        )

        if result == .success ||
           result == .notificationAlreadyRegistered {

            watchedWindows[id] = element
            destructionRetryAfter.removeValue(forKey: id)

            for notification in [

                kAXWindowMiniaturizedNotification,
                kAXWindowDeminiaturizedNotification,
                kAXWindowMovedNotification,
                kAXWindowResizedNotification,
                kAXMovedNotification,
                kAXResizedNotification

            ] {

                _ = AXObserverAddNotification(
                    observer,
                    element,
                    notification as CFString,
                    Unmanaged.passUnretained(self).toOpaque()
                )
            }
        } else {
            destructionRetryAfter[id] = uptime + 15
        }
    }

    private func verifiedWindowEvents(
        pid: pid_t,
        windows: [AXUIElement],
        name: String,
        allowChanges: Bool
    ) -> [Event] {

        guard let server = serverWindows(pid: pid)
        else {
            return []
        }

        var events: [Event] = []

        let currentIDs = Set(server.keys)

        if !serverBaselineReady {

            knownWindowIDs = currentIDs

            serverBaselineReady = true

            creationCandidates.removeAll()
            destructionCandidates.removeAll()
        }

        for id in currentIDs.subtracting(
            knownWindowIDs
        ) {
            recentServerBirths[id] = uptime
        }

        recentServerBirths = recentServerBirths.filter {
            uptime - $0.value < 6
        }

        let eligible = allowChanges

        var pending: [CreationCandidate] = []

        if eligible {

            for var candidate in creationCandidates {

                guard uptime - candidate.observedAt < 4
                else {
                    continue
                }

                guard let id = matchServerWindow(
                    candidate.element,
                    server: server
                )
                else {

                    pending.append(candidate)
                    continue
                }

                if candidate.id == nil {

                    // Existing WindowServer IDs can never
                    // be reported as newly created windows.

                    guard let birth =
                        recentServerBirths[id],

                        abs(
                            birth - candidate.observedAt
                        ) < 2.5

                    else {
                        continue
                    }

                    candidate.id = id
                    candidate.confirmations = 1

                    pending.append(candidate)

                } else if candidate.id == id {

                    candidate.confirmations += 1

                    if candidate.confirmations >= 2 {

                        guard recentServerBirths.removeValue(
                            forKey: id
                        ) != nil
                        else {
                            continue
                        }

                        events.append(
                            Event(
                                category: "app_event_window_created",
                                message: name + " 新建了窗口"
                            )
                        )

                        observeDestruction(
                            id: id,
                            element: candidate.element
                        )

                    } else {

                        pending.append(candidate)
                    }
                }
            }

            creationCandidates = pending


        } else {

            // Privacy, idle and startup states must never
            // produce delayed synthetic activity.

            creationCandidates.removeAll()
        }

        knownWindowIDs.formUnion(currentIDs)

        // Only register real standard windows.
        // Existing windows are registered silently.

        for window in windows.prefix(16) {

            guard let id = matchServerWindow(
                window,
                server: server
            )
            else {
                continue
            }

            observeDestruction(
                id: id,
                element: window
            )
        }

        // Do not discard registrations immediately
        // when a window becomes temporarily unavailable.

        for id in watchedWindows.keys {

            if currentIDs.contains(id) {

                missingSince.removeValue(
                    forKey: id
                )

            } else if missingSince[id] == nil {

                missingSince[id] = uptime
            }
        }

        let stale = missingSince.keys.filter { id in

            uptime - (missingSince[id] ?? uptime) > 8 &&
            destructionCandidates[id] == nil
        }

        for id in stale {

            if let observer = windowObserver,
               let element = watchedWindows.removeValue(
                    forKey: id
               ) {

                removeWindowNotifications(
                    observer: observer,
                    element: element
                )
            }

            missingSince.removeValue(
                forKey: id
            )
        }

        return events
    }


    private var previousWindows: [Snapshot] = []
    private var previousFocused: AXUIElement?

    private var previousLayout: String?

    private var lastFinderDirectory: String?

    private var pendingLayout: String?
    private var pendingCount = 0

    func reset() {

        clearObserver()

        lastPID = nil

        previousWindows.removeAll()
        previousFocused = nil
        previousLayout = nil

        pendingLayout = nil
        pendingCount = 0

        lastFinderDirectory = nil
    }

    func remove(pid: pid_t) {

        if lastPID == pid {
            reset()
        }
    }

    private func attribute(
        _ element: AXUIElement,
        _ name: String
    ) -> CFTypeRef? {

        var value: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(
            element,
            name as CFString,
            &value
        )

        guard result == .success else {
            return nil
        }

        return value
    }

    private func element(
        _ parent: AXUIElement,
        _ name: String
    ) -> AXUIElement? {

        guard let value = attribute(parent, name),
              CFGetTypeID(value) ==
                  AXUIElementGetTypeID()
        else {
            return nil
        }

        return (value as! AXUIElement)
    }

    private func bool(
        _ window: AXUIElement,
        _ name: String
    ) -> Bool? {

        (attribute(window, name) as? NSNumber)?
            .boolValue
    }

    private func frame(
        _ window: AXUIElement
    ) -> CGRect? {

        guard let positionValue =
                attribute(window, "AXPosition"),

              let sizeValue =
                attribute(window, "AXSize"),

              CFGetTypeID(positionValue) ==
                AXValueGetTypeID(),

              CFGetTypeID(sizeValue) ==
                AXValueGetTypeID()

        else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero

        guard AXValueGetValue(
            positionValue as! AXValue,
            .cgPoint,
            &position
        ),

        AXValueGetValue(
            sizeValue as! AXValue,
            .cgSize,
            &size
        )

        else {
            return nil
        }

        guard size.width > 60,
              size.height > 60
        else {
            return nil
        }

        return CGRect(
            origin: position,
            size: size
        )
    }

    private func classify(
        _ window: AXUIElement
    ) -> String? {

        if bool(window, "AXFullScreen") == true {
            return "fullscreen"
        }

        guard let frame = frame(window),
              let primary = NSScreen.screens.first
        else {
            return nil
        }

        let desktopTop = primary.frame.maxY

        // AX coordinates have the origin at the top left.
        let screens = NSScreen.screens.map { screen in

            let visible = screen.visibleFrame

            return CGRect(
                x: visible.minX,
                y: desktopTop - visible.maxY,
                width: visible.width,
                height: visible.height
            )
        }

        guard let screen = screens.max(by: {

            let a = $0.intersection(frame)
            let b = $1.intersection(frame)

            let areaA = a.isNull ? 0 :
                a.width * a.height

            let areaB = b.isNull ? 0 :
                b.width * b.height

            return areaA < areaB

        }),

        !screen.intersection(frame).isNull

        else {
            return nil
        }

        let x = screen.minX
        let y = screen.minY

        let w = screen.width
        let h = screen.height

        let targets: [(String, CGRect)] = [

            ("maximize", screen),

            ("left", CGRect(
                x: x, y: y,
                width: w / 2,
                height: h
            )),

            ("right", CGRect(
                x: x + w / 2,
                y: y,
                width: w / 2,
                height: h
            )),

            ("top_left", CGRect(
                x: x, y: y,
                width: w / 2,
                height: h / 2
            )),

            ("top_right", CGRect(
                x: x + w / 2,
                y: y,
                width: w / 2,
                height: h / 2
            )),

            ("bottom_left", CGRect(
                x: x,
                y: y + h / 2,
                width: w / 2,
                height: h / 2
            )),

            ("bottom_right", CGRect(
                x: x + w / 2,
                y: y + h / 2,
                width: w / 2,
                height: h / 2
            ))
        ]

        let tolerance: CGFloat = 36

        for (name, target) in targets {

            let matches =

                abs(frame.minX - target.minX) < tolerance &&
                abs(frame.minY - target.minY) < tolerance &&
                abs(frame.maxX - target.maxX) < tolerance &&
                abs(frame.maxY - target.maxY) < tolerance

            if matches {
                return name
            }
        }

        return "normal"
    }

    private func layoutMessage(
        _ layout: String,
        name: String
    ) -> String? {

        switch layout {

        case "maximize":
            return "最大化了 " + name

        case "fullscreen":
            return name + " 进入全屏"

        case "left":
            return "将 " + name + " 靠左排列"

        case "right":
            return "将 " + name + " 靠右排列"

        case "top_left":
            return "将 " + name + " 靠左上排列"

        case "top_right":
            return "将 " + name + " 靠右上排列"

        case "bottom_left":
            return "将 " + name + " 靠左下排列"

        case "bottom_right":
            return "将 " + name + " 靠右下排列"

        case "normal":
            return "恢复了 " + name + " 窗口"

        default:
            return nil
        }
    }

    private func finderDirectory(
        _ window: AXUIElement
    ) -> URL? {

        for key in ["AXDocument", "AXURL"] {

            guard let value = attribute(window, key)
            else {
                continue
            }

            let url: URL?

            if let direct = value as? URL {

                url = direct

            } else if let raw = value as? String {

                if raw.hasPrefix("/") {
                    url = URL(fileURLWithPath: raw)
                } else {
                    url = URL(string: raw)
                }

            } else {

                url = nil
            }

            guard let url,
                  url.isFileURL
            else {
                continue
            }

            let path = url.standardizedFileURL.path

            var directory: ObjCBool = false

            if FileManager.default.fileExists(
                atPath: path,
                isDirectory: &directory
            ), directory.boolValue {

                return url.standardizedFileURL
            }
        }

        return nil
    }

    func seedFinder() {

        guard AXIsProcessTrusted(),

              let finder =
                NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.apple.finder"
                ).first

        else {
            return
        }

        let root = AXUIElementCreateApplication(
            finder.processIdentifier
        )

        AXUIElementSetMessagingTimeout(root, 0.12)

        if let window = element(root, "AXFocusedWindow"),
           let url = finderDirectory(window) {

            lastFinderDirectory = url.path
        }
    }

    func sample(
        _ running: NSRunningApplication,
        name: String,
        allowChanges: Bool,
        allowFolderChange: Bool
    ) -> [Event] {

        guard AXIsProcessTrusted()
        else {
            return []
        }

        let pid = running.processIdentifier

        let root = AXUIElementCreateApplication(pid)

        AXUIElementSetMessagingTimeout(root, 0.12)

        let changedApp = lastPID != pid

        if changedApp {

            clearObserver()

            previousWindows.removeAll()
            previousFocused = nil
            previousLayout = nil

            pendingLayout = nil
            pendingCount = 0

            lastPID = pid
        }

        installObserver(
            pid: pid,
            root: root
        )

        var events: [Event] = []

        guard let list = attribute(
            root,
            "AXWindows"
        ) as? [AXUIElement]

        else {
            return []
        }

        // Avoid examining large sets of background windows.
        if list.count <= 12 {

            var snapshots: [Snapshot] = []

            for window in list {

                AXUIElementSetMessagingTimeout(
                    window,
                    0.08
                )

                guard isStandardWindow(window),

                      let minimized = bool(
                        window,
                        "AXMinimized"
                      )
                else {
                    continue
                }

                snapshots.append(
                    Snapshot(
                        element: window,
                        minimized: minimized,
                        fullscreen: false,
                        layout: nil
                    )
                )
            }


            if allowChanges &&
               !changedApp {

                for current in snapshots {

                    let old = previousWindows.first {
                        CFEqual(
                            $0.element,
                            current.element
                        )
                    }

                    if let old {

                        if current.minimized != old.minimized {

                            events.append(
                                Event(
                                    category: current.minimized
                                        ? "app_event_minimize"
                                        : "app_event_restore",

                                    message: current.minimized
                                        ? "最小化了 " + name
                                        : "恢复了 " + name + " 窗口"
                                )
                            )
                        }
                    }
                }


            }

            previousWindows = snapshots

        } else {

            previousWindows.removeAll()
        }

        events.append(
            contentsOf: verifiedWindowEvents(
                pid: pid,
                windows: list,
                name: name,
                allowChanges:
                    allowChanges && !changedApp
            )
        )

        guard let focused = element(
            root,
            "AXFocusedWindow"
        )
        else {
            return events
        }

        AXUIElementSetMessagingTimeout(focused, 0.12)

        // Finder folder detection, including terminal `open`.
        if running.bundleIdentifier == "com.apple.finder",
           let url = finderDirectory(focused) {

            if let previous = lastFinderDirectory,

               previous != url.path,

               allowFolderChange {

                let folder = url.lastPathComponent.isEmpty
                    ? url.path
                    : url.lastPathComponent

                events.append(
                    Event(
                        category: "app_event_folder",
                        message: "打开了 " +
                                 folder +
                                 " 文件夹"
                    )
                )
            }

            lastFinderDirectory = url.path
        }

        let sameWindow = previousFocused.map {
            CFEqual($0, focused)
        } ?? false

        let layout = classify(focused)

        if !sameWindow ||
           !allowChanges {

            previousFocused = focused
            previousLayout = layout

            pendingLayout = nil
            pendingCount = 0

            return events
        }

        // Two consecutive samples prevent transient
        // window-drag positions from generating events.
        if let layout,
           layout != previousLayout {

            if pendingLayout == layout {

                pendingCount += 1

            } else {

                pendingLayout = layout
                pendingCount = 1
            }

            if pendingCount >= 2 {

                if let text = layoutMessage(
                    layout,
                    name: name
                ) {

                    events.append(
                        Event(
                            category: "app_event_" + layout,
                            message: text
                        )
                    )
                }

                previousLayout = layout
                pendingLayout = nil
                pendingCount = 0
            }

        } else {

            pendingLayout = nil
            pendingCount = 0
        }

        previousFocused = focused

        return events
    }
}
