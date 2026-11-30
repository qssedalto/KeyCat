import Cocoa
import CoreGraphics
import QuartzCore

/// Frozen-display selection, in original image pixels. Zoom never changes the output resolution.
@MainActor
final class DeskCatRegionSelector {
    private let frames: [DeskCatFrozenScreen]
    private var panels: [DeskCatSelectionPanel] = []
    private var completion: ((CGImage?) -> Void)?
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private enum CursorHide { case coreGraphics, appKit }
    private var cursorHide: CursorHide?
    private var installedCursor: NSCursor?
    private var priorApplication: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var previousMouseCoalescing: Bool?
    var diagnostics: ((String) -> Void)?

    init(frames: [DeskCatFrozenScreen], completion: @escaping (CGImage?) -> Void) {
        self.frames = frames
        self.completion = completion
    }

    func start() {
        let screens = NSScreen.screens
        guard screens.count == frames.count else { cancel(); return }
        for frozen in frames {
            guard let screen = screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == frozen.displayID
            }), screen.frame == frozen.frame else { cancel(); return }
            let panel = DeskCatSelectionPanel(contentRect: screen.frame,
                styleMask: [.borderless], backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            panel.disableCursorRects()
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = DeskCatSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size),
                frozen: frozen, backingScale: screen.backingScaleFactor)
            view.autoresizingMask = [.width, .height]
            view.cancel = { [weak self] in self?.cancel() }
            view.cursorPresentation = { [weak self, weak panel] cursor in
                guard let self, let panel, panel.isKeyWindow, self.completion != nil else { return }
                self.presentCursor(cursor)
            }
            view.selected = { [weak self] rect in self?.finish(frozen.crop(rect)) }
            // Use a single opaque layer-hosting view. AppKit does not own or
            // redraw any of our screenshot, cursor or selection layers.
            view.installCanvas()
            panel.contentView = view
            panel.initialFirstResponder = view
            panels.append(panel)
        }
        guard !panels.isEmpty else { cancel(); return }
        // All snapshots have been captured before any overlay becomes visible.
        previousMouseCoalescing = NSEvent.isMouseCoalescingEnabled
        NSEvent.isMouseCoalescingEnabled = true
        // Core Graphics cursor visibility normally requires the foreground app.
        // The capture window is deliberately activating for this session only.
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            priorApplication = front
        }
        NSApp.activate(ignoringOtherApps: true)
        for panel in panels { panel.orderFrontRegardless() }
        let pointer = NSEvent.mouseLocation
        let active = panels.first { $0.frame.contains(pointer) } ?? panels[0]
        active.makeKeyAndOrderFront(nil)
        if let view = active.initialFirstResponder as? DeskCatSelectionView {
            active.makeFirstResponder(view)
            view.enter(at: active.convertPoint(fromScreen: pointer))
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
    }

    // The system cursor plane handles ordinary tracking. Hide it only while
    // the logical image-space cursor is intentionally offset from the real mouse.
    private func presentCursor(_ cursor: NSCursor?) {
        if let cursor {
            if installedCursor !== cursor || cursorHide != nil {
                cursor.set()
                restoreCursorVisibility()
                installedCursor = cursor
            }
        } else {
            installedCursor = nil
            guard cursorHide == nil else { return }
            let result = CGDisplayHideCursor(CGMainDisplayID())
            if result == .success { cursorHide = .coreGraphics }
            else { NSCursor.hide(); cursorHide = .appKit }
        }
    }

    private func restoreCursorVisibility() {
        switch cursorHide {
        case .coreGraphics: _ = CGDisplayShowCursor(CGMainDisplayID())
        case .appKit: NSCursor.unhide()
        case nil: break
        }
        cursorHide = nil
    }

    func cancel() { finish(nil) }

    private func finish(_ image: CGImage?) {
        guard let done = completion else { return }
        completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        // Balance exactly the hide operation owned by this session, before
        // closing or yielding foreground ownership. Never change accessibility preferences.
        restoreCursorVisibility()
        installedCursor = nil
        NSCursor.arrow.set()
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceObservers.removeAll()
        var timings: [String] = []
        for panel in panels {
            if let timing = (panel.initialFirstResponder as? DeskCatSelectionView)?.hoverTiming() { timings.append(timing) }
            panel.orderOut(nil); panel.close()
        }
        if let previousMouseCoalescing { NSEvent.isMouseCoalescingEnabled = previousMouseCoalescing }
        previousMouseCoalescing = nil
        panels.removeAll()
        if NSApp.isActive, let priorApplication, !priorApplication.isTerminated {
            _ = priorApplication.activate(options: [])
        }
        priorApplication = nil
        for timing in timings { diagnostics?(timing) }
        done(image)
    }
}

@MainActor
private final class DeskCatSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DeskCatSelectionView: NSView {
    private let frozen: DeskCatFrozenScreen
    private let canvasLayer = CALayer()
    private let imageLayer = CALayer()
    private let hoverProbe = UserDefaults.standard.string(forKey: "capture.hoverProbe") ?? "normal"
    private var showGuides: Bool { hoverProbe != "no-guides" }
    private var showCrosshair: Bool { hoverProbe != "no-crosshair" }
    private var nativeCrosshair: NSCursor?
    private var nativeMode: Bool {
        showCrosshair && hoverProbe != "software-crosshair" && nativeCrosshair != nil &&
        zoom == 1 && !virtualPointer && !spaceHeld &&
        !(precisionEnabled && modifiers.contains(.command))
    }
    private var showSoftwareCrosshair: Bool { showCrosshair && !nativeMode }
    var cursorPresentation: ((NSCursor?) -> Void)?
    private var hoverEvents = 0
    private var hoverFirst: TimeInterval?
    private var hoverLast: TimeInterval = 0
    private var lateEvents = 0
    private var hoverEventAgeSumMS = 0.0
    private var hoverHandlerOver4MS = 0
    // Thin, pre-rendered bitmaps. Never rasterize a display-wide dashed path on mouse movement.
    private let horizontalGuide = CALayer()
    private let verticalGuide = CALayer()
    private var virtualPointer = false
    private var hoverSamples = 0
    private var hoverTotalMS: Double = 0
    private var hoverMaxMS: Double = 0
    private var hoverEventAgeMaxMS: Double = 0
    private let crosshair = CALayer()
    private let darkBorder = CALayer()
    private let lightBorder = CALayer()
    private let dimLayer = CAShapeLayer()
    private let magnifierLayer = CALayer()
    private let magnifierImage = CALayer()
    private let magnifierGrid = CAShapeLayer()
    private let magnifierPixel = CALayer()
    private let magnifierLabel = CATextLayer()
    private var guideBounds = CGRect.null
    private var lastSelectionRect = CGRect.null
    private var lastShowingSelection = false
    private var lastPoint: CGPoint?
    private var lastGuidesVisible = false
    private var lastMagnifierPoint: CGPoint?
    private var precisionEnabled = true
    private var magnifierEnabled = true
    private var magnifierGridSize = CGSize.zero
    private let backingScale: CGFloat
    private var tracking: NSTrackingArea?
    private var pointer: CGPoint?
    private var lastPhysical: CGPoint?
    private var anchor: CGPoint?
    private var selection: CGRect?
    private var viewport: CGRect
    private var zoom: CGFloat = 1
    private var modifiers: NSEvent.ModifierFlags = []
    private var spaceHeld = false
    private var mouseSelecting = false
    var cancel: (() -> Void)?
    var selected: ((CGRect) -> Void)?

    init(frame: NSRect, frozen: DeskCatFrozenScreen, backingScale: CGFloat) {
        self.frozen = frozen
        self.backingScale = max(1, backingScale)
        self.viewport = frozen.pixelBounds
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // Both cursor paths use the same custom black-and-white artwork.
    // Ordinary hover samples the latest absolute location; precision and zoom
    // keep independent logical pixel coordinates.
    private var absoluteHover: Bool {
        anchor == nil && zoom == 1 && !virtualPointer &&
            !(precisionEnabled && modifiers.contains(.command))
    }

    func hoverTiming() -> String? {
        guard hoverEvents > 0 else { return nil }
        let duration = max(0, hoverLast - (hoverFirst ?? hoverLast))
        return String(format: "capture hover [%@] display=%u pixels=%dx%d events=%d updates=%d duration=%.3fs handler mean=%.3fms max=%.3fms over4ms=%d event age mean=%.3fms max=%.3fms over20ms=%d (not presentation latency)",
                      hoverProbe, frozen.displayID, frozen.image.width, frozen.image.height,
                      hoverEvents, hoverSamples, duration, hoverTotalMS / Double(max(1, hoverSamples)),
                      hoverMaxMS, hoverHandlerOver4MS, hoverEventAgeSumMS / Double(hoverEvents),
                      hoverEventAgeMaxMS, lateEvents)
    }

    // Fast path: ordinary hover updates only the three existing layer positions.
    // No screenshot, path construction, layout, timer, or magnifier sampling.
    private func updatePlainHover(_ event: NSEvent) {
        let began = ProcessInfo.processInfo.systemUptime
        let age = max(0, (began - event.timestamp) * 1000)
        if hoverFirst == nil { hoverFirst = began }
        hoverLast = began
        hoverEvents += 1
        hoverEventAgeSumMS += age
        hoverEventAgeMaxMS = max(hoverEventAgeMaxMS, age)
        if age > 20 { lateEvents += 1 }
        guard let window else { return }
        let location = NSEvent.mouseLocation
        guard window.frame.contains(location) else { return }
        let physical = convert(window.convertPoint(fromScreen: location), from: nil)
        guard physical != lastPhysical || pointer == nil else { return }
        lastPhysical = physical
        let p = source(physical)
        pointer = p
        let raw = viewPoint(fromPixel: p)
        let point = CGPoint(x: (raw.x * backingScale).rounded() / backingScale,
                            y: (raw.y * backingScale).rounded() / backingScale)
        let software = showSoftwareCrosshair
        guard point != lastPoint || lastGuidesVisible != showGuides || crosshair.isHidden == software else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if lastGuidesVisible != showGuides {
            horizontalGuide.isHidden = !showGuides
            verticalGuide.isHidden = !showGuides
            lastGuidesVisible = showGuides
        }
        if showGuides {
            horizontalGuide.position = CGPoint(x: bounds.minX, y: point.y - 0.5)
            verticalGuide.position = CGPoint(x: point.x - 0.5, y: bounds.minY)
        }
        if software { crosshair.position = point }
        if crosshair.isHidden == software { crosshair.isHidden = !software }
        lastPoint = point
        CATransaction.commit()
        let elapsed = (ProcessInfo.processInfo.systemUptime - began) * 1000
        hoverSamples += 1
        hoverTotalMS += elapsed
        hoverMaxMS = max(hoverMaxMS, elapsed)
        if elapsed > 4 { hoverHandlerOver4MS += 1 }
    }

    // Allocate O(display width + display height) pixels, once per geometry.
    private func guideImage(length: CGFloat, horizontal: Bool) -> CGImage? {
        let extent = max(1, Int((length * backingScale).rounded(.up)))
        let thickness = max(1, Int(backingScale.rounded()))
        let width = horizontal ? extent : thickness
        let height = horizontal ? thickness : extent
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShouldAntialias(false)
        let dash = max(1, Int((2 * backingScale).rounded()))
        let period = max(dash + 1, Int((6 * backingScale).rounded()))
        for offset in stride(from: 0, to: extent, by: period) {
            for (phase, white) in [(0, true), (period / 2, false)] {
                let start = offset + phase
                guard start < extent else { continue }
                let span = min(dash, extent - start)
                ctx.setFillColor(gray: white ? 1 : 0, alpha: white ? 0.65 : 0.45)
                let rect = horizontal
                    ? CGRect(x: CGFloat(start), y: 0, width: CGFloat(span), height: CGFloat(thickness))
                    : CGRect(x: 0, y: CGFloat(start), width: CGFloat(thickness), height: CGFloat(span))
                ctx.fill(rect)
            }
        }
        return ctx.makeImage()
    }

    private func makeCrosshairImage(size: CGFloat) -> CGImage? {
        let n = max(1, Int((size * backingScale).rounded()))
        guard let context = CGContext(data: nil, width: n, height: n,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: backingScale, y: backingScale)
        context.setShouldAntialias(false)
        let bars = [CGRect(x: 1, y: 11, width: 21, height: 1),
                    CGRect(x: 11, y: 1, width: 1, height: 21)]
        context.setFillColor(gray: 1, alpha: 0.65)
        for rect in bars { context.fill(rect.insetBy(dx: -0.5, dy: -0.5)) }
        context.setFillColor(gray: 0, alpha: 1)
        for rect in bars { context.fill(rect) }
        return context.makeImage()
    }

    func installCanvas() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvasLayer.frame = bounds
        canvasLayer.contentsScale = backingScale
        canvasLayer.isOpaque = true
        canvasLayer.backgroundColor = NSColor.black.cgColor
        canvasLayer.masksToBounds = true
        // Layer-hosting requires assigning the root layer BEFORE wantsLayer.
        layer = canvasLayer
        wantsLayer = true
        imageLayer.contents = frozen.image
        imageLayer.contentsGravity = .resize
        imageLayer.contentsScale = backingScale
        imageLayer.minificationFilter = .linear
        imageLayer.magnificationFilter = .linear
        imageLayer.isHidden = hoverProbe == "black-background"
        canvasLayer.addSublayer(imageLayer)
        syncBackground()
        installSelectionLayers()
        CATransaction.commit()
    }

    func installSelectionLayers() {
        guard let host = layer else { return }
        host.masksToBounds = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.24).cgColor
        dimLayer.fillRule = .evenOdd
        darkBorder.borderColor = NSColor.black.withAlphaComponent(0.85).cgColor
        darkBorder.borderWidth = 1 / backingScale
        lightBorder.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        lightBorder.borderWidth = 1 / backingScale
        precisionEnabled = DeskCatFeatures.enabled(.capturePrecision)
        magnifierEnabled = DeskCatFeatures.enabled(.captureMagnifier)
        for guide in [horizontalGuide, verticalGuide] {
            guide.anchorPoint = .zero
            guide.contentsGravity = .resize
            guide.minificationFilter = .nearest
            guide.magnificationFilter = .nearest
        }
        // Same black/white crosshair appearance, but one immutable bitmap
        // rather than a moving container with four independently composited bars.
        let size = CGFloat(23)
        crosshair.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        if let artwork = makeCrosshairImage(size: size) {
            crosshair.contents = artwork
            let image = NSImage(cgImage: artwork, size: NSSize(width: size, height: size))
            nativeCrosshair = NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
        }
        crosshair.contentsGravity = .resize
        crosshair.minificationFilter = .nearest
        crosshair.magnificationFilter = .nearest
        crosshair.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull()]
        let overlays: [CALayer] = [dimLayer, darkBorder, lightBorder,
                                    horizontalGuide, verticalGuide, crosshair, magnifierLayer]
        for sub in overlays {
            sub.contentsScale = backingScale
            sub.isHidden = true
            host.addSublayer(sub)
        }
        magnifierLayer.masksToBounds = true
        magnifierLayer.backgroundColor = NSColor.black.withAlphaComponent(0.9).cgColor
        magnifierLayer.borderColor = NSColor.white.cgColor
        magnifierLayer.borderWidth = 1 / backingScale
        magnifierImage.contentsGravity = .resize
        magnifierImage.magnificationFilter = .nearest
        magnifierImage.minificationFilter = .nearest
        magnifierGrid.fillColor = nil
        magnifierGrid.strokeColor = NSColor.black.withAlphaComponent(0.3).cgColor
        magnifierGrid.lineWidth = 0.5
        magnifierPixel.borderColor = NSColor.white.cgColor
        magnifierPixel.borderWidth = 1
        magnifierLabel.foregroundColor = NSColor.white.cgColor
        magnifierLabel.fontSize = 11
        magnifierLabel.alignmentMode = .center
        let lensLayers: [CALayer] = [magnifierImage, magnifierGrid, magnifierPixel, magnifierLabel]
        for sub in lensLayers {
            sub.contentsScale = backingScale
            magnifierLayer.addSublayer(sub)
        }
        CATransaction.commit()
        refreshSelectionLayers()
    }

    // Submit geometry in the input event, without waiting for a separate Timer.
    private func requestSelectionRefresh() { refreshSelectionLayers() }

    private func refreshSelectionLayers() {
        guard layer != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if guideBounds != bounds {
            guideBounds = bounds
            horizontalGuide.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
            verticalGuide.bounds = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
            horizontalGuide.contents = guideImage(length: bounds.width, horizontal: true)
            verticalGuide.contents = guideImage(length: bounds.height, horizontal: false)
            dimLayer.frame = bounds
            lastSelectionRect = .null
            lastPoint = nil
        }
        let showingSelection = anchor != nil && selection != nil
        if showingSelection != lastShowingSelection {
            for sub in [dimLayer as CALayer, darkBorder, lightBorder] {
                sub.isHidden = !showingSelection
            }
            lastShowingSelection = showingSelection
            lastSelectionRect = .null
        }
        if showingSelection, let selection {
            let rect = viewRect(fromPixels: selection)
            if rect != lastSelectionRect {
                lastSelectionRect = rect
                let mask = CGMutablePath()
                mask.addRect(bounds)
                let clipped = rect.intersection(bounds)
                if !clipped.isNull && !clipped.isEmpty { mask.addRect(clipped) }
                dimLayer.path = mask
                darkBorder.frame = rect
                let inset = 1 / backingScale
                lightBorder.frame = rect.width > 2 * inset && rect.height > 2 * inset
                    ? rect.insetBy(dx: inset, dy: inset) : rect
            }
        }
        let guidesVisible = showGuides && pointer != nil && anchor == nil
        if guidesVisible != lastGuidesVisible {
            for guide in [horizontalGuide, verticalGuide] { guide.isHidden = !guidesVisible }
            lastGuidesVisible = guidesVisible
        }
        if let p = pointer {
            let software = showSoftwareCrosshair
            let raw = viewPoint(fromPixel: p)
            let point = CGPoint(x: (raw.x * backingScale).rounded() / backingScale,
                                y: (raw.y * backingScale).rounded() / backingScale)
            if point != lastPoint || (software && crosshair.isHidden) {
                lastPoint = point
                if guidesVisible {
                    horizontalGuide.position = CGPoint(x: bounds.minX, y: point.y - 0.5)
                    verticalGuide.position = CGPoint(x: point.x - 0.5, y: bounds.minY)
                }
                if software { crosshair.position = point }
            }
            if crosshair.isHidden == software { crosshair.isHidden = !software }
            if magnifierEnabled && modifiers.contains(.option) { updateMagnifier(at: p, near: raw) }
            else { hideMagnifier() }
        } else {
            crosshair.isHidden = true
            lastPoint = nil
            hideMagnifier()
        }
        CATransaction.commit()
        if pointer != nil { cursorPresentation?(nativeMode ? nativeCrosshair : nil) }
    }

    private func hideMagnifier() {
        if !magnifierLayer.isHidden { magnifierLayer.isHidden = true }
    }

    private func syncBackground() {
        let frame = viewRect(fromPixels: frozen.pixelBounds)
        guard imageLayer.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = frame
        imageLayer.magnificationFilter = zoom > 1 ? .nearest : .linear
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        // The fixed fullscreen canvas never needs layout on pointer movement.
        guard guideBounds != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvasLayer.frame = bounds
        syncBackground()
        refreshSelectionLayers()
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var px: CGFloat { viewport.width / max(1, bounds.width) }
    private var py: CGFloat { viewport.height / max(1, bounds.height) }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    private func clamp(_ p: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, rect.minX), rect.maxX),
                y: min(max(p.y, rect.minY), rect.maxY))
    }
    private func source(_ point: CGPoint) -> CGPoint {
        clamp(CGPoint(x: viewport.minX + point.x * px,
                      y: viewport.minY + point.y * py), in: frozen.pixelBounds)
    }
    private func viewPoint(fromPixel point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - viewport.minX) / px,
                y: (point.y - viewport.minY) / py)
    }
    private func viewRect(fromPixels rect: CGRect) -> CGRect {
        CGRect(origin: viewPoint(fromPixel: rect.origin), size: CGSize(width: rect.width / px, height: rect.height / py))
    }
    private func snap(_ p: CGPoint) -> CGPoint {
        clamp(CGPoint(x: p.x.rounded(), y: p.y.rounded()), in: frozen.pixelBounds)
    }

    func enter(at point: CGPoint) {
        modifiers = NSEvent.modifierFlags
        lastPhysical = point
        if anchor == nil { virtualPointer = false; pointer = source(point) }
        requestSelectionRefresh()
    }

    private func updateSelection() {
        guard let a = anchor, let p = pointer else { selection = nil; return }
        let b = snap(p)
        let a0 = snap(a)
        var dx = b.x - a0.x, dy = b.y - a0.y
        if DeskCatFeatures.enabled(.capturePrecision) && modifiers.contains(.shift) {
            let sx: CGFloat = dx < 0 ? -1 : 1
            let sy: CGFloat = dy < 0 ? -1 : 1
            let full = frozen.pixelBounds
            let xRoom = sx < 0 ? a0.x : full.maxX - a0.x
            let yRoom = sy < 0 ? a0.y : full.maxY - a0.y
            let side = min(max(abs(dx), abs(dy)), min(xRoom, yRoom))
            dx = side * sx
            dy = side * sy
        }
        selection = CGRect(x: min(a0.x, a0.x + dx), y: min(a0.y, a0.y + dy),
                           width: abs(dx), height: abs(dy))
    }

    private func move(by delta: CGPoint, translateSelection: Bool = false) {
        guard let p = pointer else { return }
        virtualPointer = true
        if translateSelection, let a = anchor, let rect = selection {
            let full = frozen.pixelBounds
            let dx = min(max(delta.x.rounded(), -rect.minX), full.maxX - rect.maxX)
            let dy = min(max(delta.y.rounded(), -rect.minY), full.maxY - rect.maxY)
            let shifted = rect.offsetBy(dx: dx, dy: dy)
            // Preserve the constrained rectangle when moving, even if Shift was just released.
            let movingRight = p.x >= a.x, movingUp = p.y >= a.y
            anchor = CGPoint(x: movingRight ? shifted.minX : shifted.maxX,
                             y: movingUp ? shifted.minY : shifted.maxY)
            pointer = CGPoint(x: movingRight ? shifted.maxX : shifted.minX,
                              y: movingUp ? shifted.maxY : shifted.minY)
            selection = shifted
        } else {
            pointer = clamp(CGPoint(x: p.x + delta.x, y: p.y + delta.y), in: frozen.pixelBounds)
            updateSelection()
        }
        keepPointerVisible()
        requestSelectionRefresh()
    }

    private func updateMouse(_ event: NSEvent, latest: Bool = false) {
        let previousModifiers = modifiers
        modifiers = event.modifierFlags
        let physical: CGPoint
        if latest, let window, absoluteHover {
            let location = NSEvent.mouseLocation
            guard window.frame.contains(location) else { return }
            physical = convert(window.convertPoint(fromScreen: location), from: nil)
        } else {
            physical = convert(event.locationInWindow, from: nil)
        }
        if physical == lastPhysical, pointer != nil, previousModifiers == modifiers { return }
        if absoluteHover {
            lastPhysical = physical
            pointer = source(physical)
            requestSelectionRefresh()
            return
        }
        guard let previous = lastPhysical, pointer != nil else {
            lastPhysical = physical
            pointer = source(physical)
            updateSelection()
            requestSelectionRefresh()
            return
        }
        let wasAligned: Bool
        if let p = pointer {
            let old = viewPoint(fromPixel: p)
            wasAligned = abs(old.x - previous.x) <= 0.05 && abs(old.y - previous.y) <= 0.05
        } else { wasAligned = true }
        lastPhysical = physical
        if zoom == 1, wasAligned, !(precisionEnabled && modifiers.contains(.command)), !(spaceHeld && anchor != nil) {
            pointer = source(physical)
            updateSelection()
            requestSelectionRefresh()
            return
        }
        let sensitivity: CGFloat = precisionEnabled && modifiers.contains(.command) ? 0.2 : 1
        move(by: CGPoint(x: (physical.x - previous.x) * px * sensitivity,
                         y: (physical.y - previous.y) * py * sensitivity),
             translateSelection: spaceHeld && anchor != nil)
    }

    override func mouseEntered(with event: NSEvent) {
        guard !mouseSelecting else { return }
        window?.makeKey()
        window?.makeFirstResponder(self)
        enter(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseMoved(with event: NSEvent) {
        if absoluteHover, modifiers == event.modifierFlags,
           !modifiers.contains(.option), magnifierLayer.isHidden {
            if pointer == nil { enter(at: convert(event.locationInWindow, from: nil)) }
            updatePlainHover(event)
        } else {
            updateMouse(event, latest: true)
        }
    }
    override func mouseExited(with event: NSEvent) {
        if anchor == nil { pointer = nil; lastPhysical = nil; requestSelectionRefresh() }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        updateMouse(event)
        guard let p = pointer else { return }
        if anchor == nil { anchor = snap(p); selection = nil }
        mouseSelecting = true
        requestSelectionRefresh()
    }
    override func mouseDragged(with event: NSEvent) { updateMouse(event) }
    override func mouseUp(with event: NSEvent) {
        guard mouseSelecting else { return }
        mouseSelecting = false
        updateMouse(event)
        confirm()
    }
    override func rightMouseDown(with event: NSEvent) { cancel?() }

    private func confirm() {
        guard let selection, selection.width >= 1, selection.height >= 1 else { cancel?(); return }
        selected?(selection)
    }

    override func flagsChanged(with event: NSEvent) {
        let wasNative = absoluteHover
        if wasNative, let window {
            let screen = NSEvent.mouseLocation
            if window.frame.contains(screen) {
                let physical = convert(window.convertPoint(fromScreen: screen), from: nil)
                lastPhysical = physical; pointer = source(physical)
            }
        }
        modifiers = event.modifierFlags
        if wasNative && precisionEnabled && modifiers.contains(.command) { virtualPointer = true }
        if !spaceHeld { updateSelection() }
        requestSelectionRefresh()
    }
    override func keyDown(with event: NSEvent) {
        modifiers = event.modifierFlags
        switch event.keyCode {
        case 53: cancel?()
        case 36, 76:
            if absoluteHover, let window {
                let physical = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                lastPhysical = physical; pointer = source(physical)
            }
            if anchor == nil, let pointer { anchor = snap(pointer); updateSelection(); requestSelectionRefresh() }
            else { confirm() }
        case 49 where DeskCatFeatures.enabled(.capturePrecision): spaceHeld = true; requestSelectionRefresh()
        case 0, 123: if DeskCatFeatures.enabled(.capturePrecision) { move(by: CGPoint(x: -1, y: 0), translateSelection: spaceHeld) }
        case 2, 124: if DeskCatFeatures.enabled(.capturePrecision) { move(by: CGPoint(x: 1, y: 0), translateSelection: spaceHeld) }
        case 13, 126: if DeskCatFeatures.enabled(.capturePrecision) { move(by: CGPoint(x: 0, y: 1), translateSelection: spaceHeld) }
        case 1, 125: if DeskCatFeatures.enabled(.capturePrecision) { move(by: CGPoint(x: 0, y: -1), translateSelection: spaceHeld) }
        default: break
        }
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
        modifiers = event.modifierFlags
        requestSelectionRefresh()
    }

    override func scrollWheel(with event: NSEvent) {
        guard DeskCatFeatures.enabled(.captureZoom) else { return }
        let delta = event.scrollingDeltaY
        let speed: CGFloat = event.hasPreciseScrollingDeltas ? 0.025 : 0.17
        changeZoom(by: CGFloat(exp(Double(max(-30, min(30, delta)) * speed))))
    }
    override func magnify(with event: NSEvent) {
        guard DeskCatFeatures.enabled(.captureZoom) else { return }
        changeZoom(by: max(0.2, 1 + event.magnification))
    }

    private func clampViewport() {
        let full = frozen.pixelBounds
        viewport.origin.x = min(max(viewport.minX, 0), max(0, full.width - viewport.width))
        viewport.origin.y = min(max(viewport.minY, 0), max(0, full.height - viewport.height))
    }
    private func changeZoom(by factor: CGFloat) {
        guard factor.isFinite, factor > 0, let p = pointer else { return }
        let next = min(10, max(1, zoom * factor))
        let relativeX = (p.x - viewport.minX) / viewport.width
        let relativeY = (p.y - viewport.minY) / viewport.height
        zoom = next
        if zoom > 1 { virtualPointer = true }
        let full = frozen.pixelBounds
        viewport.size = CGSize(width: full.width / zoom, height: full.height / zoom)
        viewport.origin = CGPoint(x: p.x - relativeX * viewport.width,
                                  y: p.y - relativeY * viewport.height)
        clampViewport()
        syncBackground()
        requestSelectionRefresh()
    }
    private func keepPointerVisible() {
        guard let p = pointer, zoom > 1 else { return }
        let marginX = min(viewport.width / 4, 18 * px)
        let marginY = min(viewport.height / 4, 18 * py)
        if p.x < viewport.minX + marginX { viewport.origin.x = p.x - marginX }
        if p.x > viewport.maxX - marginX { viewport.origin.x = p.x + marginX - viewport.width }
        if p.y < viewport.minY + marginY { viewport.origin.y = p.y - marginY }
        if p.y > viewport.maxY - marginY { viewport.origin.y = p.y + marginY - viewport.height }
        clampViewport()
        syncBackground()
    }

    private func updateMagnifier(at sourcePoint: CGPoint, near p: CGPoint) {
        let full = frozen.pixelBounds
        let x = min(max(floor(sourcePoint.x), 0), full.width - 1)
        let y = min(max(floor(sourcePoint.y), 0), full.height - 1)
        let count: CGFloat = 15
        let crop = CGRect(x: max(0, min(x - 7, full.width - count)),
                          y: max(0, min(y - 7, full.height - count)),
                          width: min(count, full.width), height: min(count, full.height))
        let cell: CGFloat = 9
        let w = crop.width * cell, h = crop.height * cell
        let origin = CGPoint(x: min(max(4, p.x + 20 + w > bounds.width ? p.x-w-20 : p.x+20), max(4,bounds.width-w-4)),
                             y: min(max(24, p.y + 20 + h > bounds.height ? p.y-h-20 : p.y+20), max(24,bounds.height-h-4)))
        let target = CGRect(x: origin.x, y: origin.y-20, width: w, height: h+20)
        if magnifierLayer.frame != target { magnifierLayer.frame = target }
        magnifierLayer.isHidden = false
        if magnifierImage.contents == nil { magnifierImage.contents = frozen.image }
        let size = CGSize(width: w, height: h)
        if magnifierGridSize != size {
            magnifierGridSize = size
            let box = CGRect(x: 0, y: 20, width: w, height: h)
            magnifierImage.frame = box
            magnifierGrid.frame = box
            let grid = CGMutablePath()
            for i in 1..<Int(crop.width) {
                let a = CGFloat(i) * cell
                grid.move(to: CGPoint(x: a, y: 0)); grid.addLine(to: CGPoint(x: a, y: h))
            }
            for i in 1..<Int(crop.height) {
                let a = CGFloat(i) * cell
                grid.move(to: CGPoint(x: 0, y: a)); grid.addLine(to: CGPoint(x: w, y: a))
            }
            magnifierGrid.path = grid
            magnifierLabel.frame = CGRect(x: 0, y: 1, width: w, height: 18)
            lastMagnifierPoint = nil
        }
        let sampled = CGPoint(x: x, y: y)
        guard lastMagnifierPoint != sampled else { return }
        lastMagnifierPoint = sampled
        // CGImage's contentsRect uses top-left normalized image coordinates.
        magnifierImage.contentsRect = CGRect(x: crop.minX / full.width,
            y: (full.height - crop.maxY) / full.height,
            width: crop.width / full.width, height: crop.height / full.height)
        magnifierPixel.frame = CGRect(x: (x-crop.minX)*cell,
            y: 20+(y-crop.minY)*cell, width: cell, height: cell)
        let hex = frozen.rgb(at: sampled).map { String(format: "#%02X%02X%02X", Int($0[0]), Int($0[1]), Int($0[2])) } ?? ""
        magnifierLabel.string = "\(Int(x)),\(Int(full.height-y-1)) \(hex)"
    }

}
