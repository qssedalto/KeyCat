import Cocoa
import CoreGraphics

@MainActor
final class DeskCatCapsLockMonitor {

    private weak var app: AppDelegate?

    private var heldAt: TimeInterval?
    private var lastPhysicalEvent: TimeInterval = -100

    private var timer: Timer?
    private var longHold = false

    private var lastPresentation = ""
    private var lastLocked: Bool?

    private let threshold: TimeInterval = 0.9

    init(app: AppDelegate) {
        self.app = app
    }

    private var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    var held: Bool {
        heldAt != nil
    }

    var suppressFallback: Bool {
        held || now - lastPhysicalEvent < 0.18
    }

    func presentationScript(
        _ flags: CGEventFlags
    ) -> String {

        guard DeskCatFeatures.enabled(.capsLock), let app,
              !app.privacy
        else {
            return "cat.capsLockState(false,false)"
        }

        let locked = flags.contains(.maskAlphaShift)

        guard locked || longHold else {
            return "cat.capsLockState(false,false)"
        }

        let symbol = app.functionKeyPresentation(
            "CapsLockState",
            fnOverride: false
        )

        return "cat.capsLockState(\(locked),\(longHold),\(symbol))"
    }

    func sync(_ flags: CGEventFlags) {
        guard DeskCatFeatures.enabled(.capsLock) else { return }

        let locked = flags.contains(.maskAlphaShift)

        if lastLocked != locked {
            lastLocked = locked

            if app?.privacy == false {
                app?.log(
                    "Caps Lock state: " +
                    (locked ? "ON" : "OFF")
                )
            }
        }

        let script = presentationScript(flags)

        guard script != lastPresentation else {
            return
        }

        lastPresentation = script
        app?.js(script)
    }

    func hidChanged(down: Bool) {
        guard DeskCatFeatures.enabled(.capsLock) else { return }

        guard let app else { return }

        if down {

            // Ignore duplicated HID reports.
            guard heldAt == nil else { return }

            let t = now

            heldAt = t
            lastPhysicalEvent = t
            longHold = false

            let previous = app.specialTimes["CapsLock"] ?? -100

            app.specialTimes["CapsLock"] = t

            // Quartz or another HID report may have
            // already animated the same physical press.
            if t - previous >= 0.10 {

                app.statisticsSpecial("CapsLock")
                app.keyEvents += 1

                app.js("cat.key('CapsLock',true)")
            }

            if !app.privacy {
                app.log("Caps Lock HID DOWN")
            }

            startTimer()

        } else {

            guard let started = heldAt else {
                return
            }

            let duration = now - started

            heldAt = nil
            lastPhysicalEvent = now

            longHold = false

            timer?.invalidate()
            timer = nil

            app.js("cat.key('CapsLock',false)")

            if !app.privacy {
                app.log(
                    String(
                        format: "Caps Lock HID UP duration=%.3fs",
                        duration
                    )
                )
            }

            sync(
                CGEventSource.flagsState(
                    .combinedSessionState
                )
            )
        }
    }

    private func startTimer() {

        timer?.invalidate()

        let t = Timer(
            timeInterval: 0.05,
            repeats: true
        ) { [weak self] _ in

            MainActor.assumeIsolated {
                self?.checkHold()
            }
        }

        timer = t

        RunLoop.main.add(
            t,
            forMode: .common
        )
    }

    private func checkHold() {

        guard let started = heldAt else {

            timer?.invalidate()
            timer = nil

            return
        }

        let duration = now - started

        // Prevent a lost HID release from leaving
        // the cat's paw permanently on the keyboard.
        if duration >= 15 {

            hidChanged(down: false)
            return
        }

        if duration >= threshold && !longHold {

            longHold = true

            if app?.privacy == false {
                app?.log(
                    String(
                        format: "Caps Lock LONG PRESS %.3fs",
                        duration
                    )
                )
            }
        }

        sync(
            CGEventSource.flagsState(
                .combinedSessionState
            )
        )
    }

    func stop() {

        timer?.invalidate()
        timer = nil

        heldAt = nil
        longHold = false
        lastPresentation = ""

        app?.js(
            "cat.key('CapsLock',false);" +
            "cat.capsLockState(false,false)"
        )
    }
}
