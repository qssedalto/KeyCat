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
    private var cursorOwned = false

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
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let view = DeskCatSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size),
                frozen: frozen, backingScale: screen.backingScaleFactor)
            view.autoresizingMask = [.width, .height]
            view.cancel = { [weak self] in self?.cancel() }
            view.selected = { [weak self] rect in self?.finish(frozen.crop(rect)) }
            // The frozen image is composited once, underneath a transparent selection layer.
            // Moving the pointer must not repaint the full-resolution screenshot.
            let root = NSView(frame: view.frame)
            root.wantsLayer = true
            let background = NSView(frame: root.bounds)
            background.autoresizingMask = [.width, .height]
            background.wantsLayer = true
            root.addSubview(background)
            view.installBackground(in: background)
            view.wantsLayer = true
            view.layerContentsRedrawPolicy = .onSetNeedsDisplay
            root.addSubview(view)
            view.installSelectionLayers()
            panel.contentView = root
            panel.initialFirstResponder = view
            panels.append(panel)
        }
        guard !panels.isEmpty else { cancel(); return }
        // The normal crosshair is a real AppKit cursor, not a second software pointer.
        cursorOwned = true
        // All snapshots have been captured before any overlay becomes visible.
        for panel in panels { panel.orderFrontRegardless() }
        let pointer = NSEvent.mouseLocation
        let active = panels.first { $0.frame.contains(pointer) } ?? panels[0]
        active.makeKeyAndOrderFront(nil)
        if let view = active.initialFirstResponder as? DeskCatSelectionView {
            active.makeFirstResponder(view)
            view.enter(at: active.convertPoint(fromScreen: pointer))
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

    func cancel() { finish(nil) }

    private func finish(_ image: CGImage?) {
        guard let done = completion else { return }
        completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceObservers.removeAll()
        for panel in panels {
            (panel.initialFirstResponder as? DeskCatSelectionView)?.stopRefreshing()
            panel.orderOut(nil); panel.close()
        }
        panels.removeAll()
        if cursorOwned {
            NSCursor.arrow.set()
            cursorOwned = false
        }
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
    private let imageLayer = CALayer()
    private let horizontalGuide = CALayer()
    private let verticalGuide = CALayer()
    private let crosshair = CAShapeLayer()
    private let selectionBorder = CALayer()
    private let dimLayers = (0..<4).map { _ in CALayer() }
    private let magnifierLayer = CALayer()
    private var guideBounds = CGRect.null
    private var refreshTimer: Timer?
    private var layerUpdatePending = false
    private var softwareCursor = false
    private var lastSelectionRect = CGRect.null
    private var lastShowingSelection = false
    private var lastMagnifierRect = CGRect.null
    private var lastMagnifierPoint: CGPoint?
    private let backingScale: CGFloat
    // 21-point single-stroke cross: about 42 device pixels on a Retina display.
    private static let nativeCrosshair = NSCursor(
        image: NSImage(size: NSSize(width: 21, height: 21), flipped: false) { rect in
            NSGraphicsContext.current?.cgContext.clear(rect)
            NSColor.black.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 10, width: 21, height: 1)).fill()
            NSBezierPath(rect: CGRect(x: 10, y: 0, width: 1, height: 21)).fill()
            return true
        }, hotSpot: NSPoint(x: 10.5, y: 10.5))
    private static let invisibleCursor = NSCursor(
        image: NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSGraphicsContext.current?.cgContext.clear(rect)
            return true
        }, hotSpot: .zero)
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
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    func installBackground(in host: NSView) {
        guard let backing = host.layer else { return }
        backing.masksToBounds = true
        imageLayer.contents = frozen.image
        imageLayer.contentsGravity = .resize
        imageLayer.contentsScale = backingScale
        imageLayer.minificationFilter = .linear
        imageLayer.magnificationFilter = .linear
        backing.addSublayer(imageLayer)
        syncBackground()
    }

    func installSelectionLayers() {
        guard let host = layer else { return }
        host.masksToBounds = true
        for sub in dimLayers {
            sub.backgroundColor = NSColor.black.withAlphaComponent(0.24).cgColor
        }
        selectionBorder.borderColor = NSColor(white: 0.45, alpha: 1).cgColor
        selectionBorder.borderWidth = 1
        crosshair.strokeColor = NSColor.black.cgColor
        crosshair.fillColor = nil
        crosshair.lineWidth = 1
        let arms = CGMutablePath()
        arms.move(to: CGPoint(x: 0, y: 10.5)); arms.addLine(to: CGPoint(x: 21, y: 10.5))
        arms.move(to: CGPoint(x: 10.5, y: 0)); arms.addLine(to: CGPoint(x: 10.5, y: 21))
        crosshair.bounds = CGRect(x: 0, y: 0, width: 21, height: 21)
        crosshair.path = arms
        let overlays: [CALayer] = dimLayers + [selectionBorder, horizontalGuide, verticalGuide, crosshair, magnifierLayer]
        for sub in overlays {
            sub.contentsScale = backingScale
            sub.isHidden = true
            host.addSublayer(sub)
        }
        for guide in [horizontalGuide, verticalGuide] {
            guide.anchorPoint = .zero
            guide.contentsGravity = .resize
            guide.magnificationFilter = .nearest
            guide.minificationFilter = .nearest
        }
        refreshSelectionLayers()
    }

    // Rasterize just two narrow dash strips once per view size, never per mouse event.
    private func dashStrip(length: CGFloat, horizontal: Bool) -> CGImage? {
        let long = max(1, Int(ceil(length * backingScale)))
        let thickness = max(1, Int(backingScale.rounded()))
        let width = horizontal ? long : thickness
        let height = horizontal ? thickness : long
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        ctx.setFillColor(NSColor(white: 0.48, alpha: 0.72).cgColor)
        let dash = max(1, Int((2 * backingScale).rounded()))
        let step = max(dash + 1, Int((6 * backingScale).rounded()))
        for offset in stride(from: 0, to: long, by: step) {
            if horizontal {
                ctx.fill(CGRect(x: CGFloat(offset), y: 0, width: CGFloat(min(dash, long-offset)), height: CGFloat(thickness)))
            } else {
                ctx.fill(CGRect(x: 0, y: CGFloat(offset), width: CGFloat(thickness), height: CGFloat(min(dash, long-offset))))
            }
        }
        return ctx.makeImage()
    }

    private var selectionCursor: NSCursor {
        softwareCursor ? Self.invisibleCursor : Self.nativeCrosshair
    }

    private func updateCursorMode() {
        let shouldUseSoftware: Bool
        if let p = pointer, let physical = lastPhysical {
            let logical = viewPoint(fromPixel: p)
            shouldUseSoftware = modifiers.contains(.command) ||
                abs(logical.x - physical.x) > 0.05 || abs(logical.y - physical.y) > 0.05
        } else { shouldUseSoftware = false }
        guard shouldUseSoftware != softwareCursor else { return }
        softwareCursor = shouldUseSoftware
        window?.invalidateCursorRects(for: self)
        if pointer != nil { selectionCursor.set() }
    }

    // Input state is updated for every event. The visual layers are coalesced to the display rate.
    // The real AppKit cursor moves independently, even if the app is processing other events.
    private func requestSelectionRefresh() {
        updateCursorMode()
        layerUpdatePending = true
    }

    func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard let window else { return }
        let fps = max(60, min(240, window.screen?.maximumFramesPerSecond ?? 60))
        let timer = Timer(timeInterval: 1.0 / Double(fps), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.layerUpdatePending else { return }
                self.refreshSelectionLayers()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        requestSelectionRefresh()
    }

    private func refreshSelectionLayers() {
        guard layer != nil else { return }
        layerUpdatePending = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if guideBounds != bounds {
            guideBounds = bounds
            horizontalGuide.contents = dashStrip(length: bounds.width, horizontal: true)
            verticalGuide.contents = dashStrip(length: bounds.height, horizontal: false)
            horizontalGuide.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
            verticalGuide.bounds = CGRect(x: 0, y: 0, width: 1, height: bounds.height)
            lastSelectionRect = .null
        }
        let showingSelection = anchor != nil && selection != nil
        if showingSelection != lastShowingSelection {
            for dim in dimLayers { dim.isHidden = !showingSelection }
            selectionBorder.isHidden = !showingSelection
            lastShowingSelection = showingSelection
        }
        if showingSelection, let selection {
            let rect = viewRect(fromPixels: selection)
            if rect != lastSelectionRect {
                lastSelectionRect = rect
                let clipped = rect.intersection(bounds)
                let r = clipped.isNull ? CGRect(origin: bounds.origin, size: .zero) : clipped
                // Four ordinary rectangular compositor layers, not a full-screen shape mask.
                dimLayers[0].frame = CGRect(x: bounds.minX, y: bounds.minY,
                    width: bounds.width, height: max(0, r.minY - bounds.minY))
                dimLayers[1].frame = CGRect(x: bounds.minX, y: r.maxY,
                    width: bounds.width, height: max(0, bounds.maxY - r.maxY))
                dimLayers[2].frame = CGRect(x: bounds.minX, y: r.minY,
                    width: max(0, r.minX - bounds.minX), height: r.height)
                dimLayers[3].frame = CGRect(x: r.maxX, y: r.minY,
                    width: max(0, bounds.maxX - r.maxX), height: r.height)
                selectionBorder.frame = rect
            }
        }
        if let p = pointer {
            let raw = viewPoint(fromPixel: p)
            // Align the 1-point lines on the physical pixel grid.
            let x = (raw.x * backingScale).rounded() / backingScale
            let y = (raw.y * backingScale).rounded() / backingScale
            horizontalGuide.isHidden = anchor != nil
            verticalGuide.isHidden = anchor != nil
            horizontalGuide.position = CGPoint(x: bounds.minX, y: y - 0.5)
            verticalGuide.position = CGPoint(x: x - 0.5, y: bounds.minY)
            crosshair.position = CGPoint(x: x, y: y)
            crosshair.isHidden = !softwareCursor
            if modifiers.contains(.option) { updateMagnifier(at: p, near: raw) }
            else { hideMagnifier() }
        } else {
            horizontalGuide.isHidden = true
            verticalGuide.isHidden = true
            crosshair.isHidden = true
            hideMagnifier()
        }
        CATransaction.commit()
    }

    private func hideMagnifier() {
        magnifierLayer.isHidden = true
        lastMagnifierPoint = nil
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
        syncBackground()
        refreshSelectionLayers()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: selectionCursor)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var px: CGFloat { viewport.width / max(1, bounds.width) }
    private var py: CGFloat { viewport.height / max(1, bounds.height) }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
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
        if anchor == nil { pointer = source(point) }
        requestSelectionRefresh()
        selectionCursor.set()
    }

    private func updateSelection() {
        guard let a = anchor, let p = pointer else { selection = nil; return }
        let b = snap(p)
        let a0 = snap(a)
        var dx = b.x - a0.x, dy = b.y - a0.y
        if modifiers.contains(.shift) {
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

    private func updateMouse(_ event: NSEvent) {
        modifiers = event.modifierFlags
        let physical = convert(event.locationInWindow, from: nil)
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
        if zoom == 1, wasAligned, !modifiers.contains(.command), !(spaceHeld && anchor != nil) {
            pointer = source(physical)
            updateSelection()
            requestSelectionRefresh()
            return
        }
        let sensitivity: CGFloat = modifiers.contains(.command) ? 0.2 : 1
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
    override func cursorUpdate(with event: NSEvent) { selectionCursor.set() }
    override func mouseMoved(with event: NSEvent) { updateMouse(event) }
    override func mouseExited(with event: NSEvent) {
        if anchor == nil { pointer = nil; lastPhysical = nil; requestSelectionRefresh() }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        updateMouse(event)
        selectionCursor.set()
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
        modifiers = event.modifierFlags
        if !spaceHeld { updateSelection() }
        requestSelectionRefresh()
    }
    override func keyDown(with event: NSEvent) {
        modifiers = event.modifierFlags
        switch event.keyCode {
        case 53: cancel?()
        case 36, 76:
            if anchor == nil, let pointer { anchor = snap(pointer); updateSelection(); requestSelectionRefresh() }
            else { confirm() }
        case 49: spaceHeld = true
        case 0, 123: move(by: CGPoint(x: -1, y: 0), translateSelection: spaceHeld)
        case 2, 124: move(by: CGPoint(x: 1, y: 0), translateSelection: spaceHeld)
        case 13, 126: move(by: CGPoint(x: 0, y: 1), translateSelection: spaceHeld)
        case 1, 125: move(by: CGPoint(x: 0, y: -1), translateSelection: spaceHeld)
        default: break
        }
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
        modifiers = event.modifierFlags
        requestSelectionRefresh()
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        let speed: CGFloat = event.hasPreciseScrollingDeltas ? 0.025 : 0.17
        changeZoom(by: CGFloat(exp(Double(max(-30, min(30, delta)) * speed))))
    }
    override func magnify(with event: NSEvent) {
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

    private func outline(_ path: NSBezierPath) {
        path.lineWidth = 3 / backingScale
        NSColor.black.withAlphaComponent(0.85).setStroke()
        path.stroke()
        path.lineWidth = 1 / backingScale
        NSColor.white.setStroke()
        path.stroke()
    }

    private func updateMagnifier(at sourcePoint: CGPoint, near p: CGPoint) {
        let full = frozen.pixelBounds
        let x = min(max(floor(sourcePoint.x), 0), full.width - 1)
        let y = min(max(floor(sourcePoint.y), 0), full.height - 1)
        let count: CGFloat = 15
        let crop = CGRect(x: max(0, min(x - 7, full.width - count)),
                          y: max(0, min(y - 7, full.height - count)),
                          width: min(count, full.width), height: min(count, full.height))
        guard let image = frozen.crop(crop) else { return }
        let cell: CGFloat = 9
        let w = crop.width * cell, h = crop.height * cell
        let origin = CGPoint(x: min(max(4, p.x + 20 + w > bounds.width ? p.x-w-20 : p.x+20), max(4,bounds.width-w-4)),
                             y: min(max(24, p.y + 20 + h > bounds.height ? p.y-h-20 : p.y+20), max(24,bounds.height-h-4)))
        let target = CGRect(x: origin.x, y: origin.y-20, width: w, height: h+20)
        let sampled = CGPoint(x: x, y: y)
        magnifierLayer.frame = target
        magnifierLayer.isHidden = false
        if lastMagnifierPoint == sampled && lastMagnifierRect.size == target.size { return }
        lastMagnifierPoint = sampled
        lastMagnifierRect = target
        let size = target.size
        guard let raster = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(size.width * backingScale))),
            pixelsHigh: max(1, Int(ceil(size.height * backingScale))),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: raster) else { return }
        raster.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: backingScale, y: backingScale)
        let box = CGRect(x: 0, y: 20, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: image, size: crop.size).draw(in: box, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let grid = NSBezierPath()
        for i in 1..<Int(crop.width) {
            let x0 = box.minX + CGFloat(i) * cell
            grid.move(to: CGPoint(x:x0,y:box.minY)); grid.line(to: CGPoint(x:x0,y:box.maxY))
        }
        for i in 1..<Int(crop.height) {
            let y0 = box.minY + CGFloat(i) * cell
            grid.move(to: CGPoint(x:box.minX,y:y0)); grid.line(to: CGPoint(x:box.maxX,y:y0))
        }
        grid.lineWidth = 0.5
        NSColor.black.withAlphaComponent(0.3).setStroke(); grid.stroke()
        outline(NSBezierPath(rect: box))
        outline(NSBezierPath(rect: CGRect(x: box.minX + (x-crop.minX)*cell,
                                           y: box.minY + (y-crop.minY)*cell, width: cell, height: cell)))
        let hex = frozen.rgb(at: CGPoint(x: x, y: y)).map { String(format: "#%02X%02X%02X", Int($0[0]), Int($0[1]), Int($0[2])) } ?? ""
        let label = "\(Int(x)),\(Int(full.height-y-1)) \(hex)"
        let labelRect = CGRect(x:box.minX,y:box.minY-20,width:box.width,height:20)
        NSColor.black.withAlphaComponent(0.9).setFill(); NSBezierPath(rect: labelRect).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                                                      .foregroundColor: NSColor.white]
        NSAttributedString(string: label, attributes: attrs).draw(at: CGPoint(x:labelRect.minX+4,y:labelRect.minY+3))
        NSGraphicsContext.restoreGraphicsState()
        magnifierLayer.contents = raster.cgImage
    }

}
