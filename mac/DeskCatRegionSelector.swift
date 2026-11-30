import Cocoa
import CoreGraphics

/// One overlay per display. A drag is confined to the display where it started.
@MainActor
final class DeskCatRegionSelector {
    private var panels: [DeskCatSelectionPanel] = []
    private var completion: ((CGRect?) -> Void)?
    private var screenObserver: NSObjectProtocol?

    init(completion: @escaping (CGRect?) -> Void) { self.completion = completion }

    func start() {
        guard !NSScreen.screens.isEmpty else { cancel(); return }
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let display = CGDirectDisplayID(number.uint32Value)
            let panel = DeskCatSelectionPanel(contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = DeskCatSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size),
                scale: screen.backingScaleFactor)
            view.autoresizingMask = [.width, .height]
            view.cancel = { [weak self] in self?.cancel() }
            view.selected = { [weak self, weak view] rect in
                guard let self, let view else { return }
                let displayBounds = CGDisplayBounds(display)
                // AppKit is bottom-left; Quartz capture coordinates are top-left, in points.
                let r = CGRect(x: displayBounds.minX + rect.minX,
                               y: displayBounds.minY + view.bounds.height - rect.maxY,
                               width: rect.width, height: rect.height)
                self.finish(r)
            }
            panel.contentView = view
            panel.initialFirstResponder = view
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        guard !panels.isEmpty else { cancel(); return }
        let pointer = NSEvent.mouseLocation
        let active = panels.first { $0.frame.contains(pointer) } ?? panels[0]
        active.makeKeyAndOrderFront(nil)
        if let view = active.contentView as? DeskCatSelectionView {
            active.makeFirstResponder(view)
            view.updatePointer(active.convertPoint(fromScreen: pointer))
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ region: CGRect?) {
        guard let done = completion else { return }
        completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for panel in panels { panel.orderOut(nil); panel.close() }
        panels.removeAll()
        done(region)
    }
}

@MainActor
private final class DeskCatSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class DeskCatSelectionView: NSView {
    private let scale: CGFloat
    private var tracking: NSTrackingArea?
    private var pointer: CGPoint?
    private var anchor: CGPoint?
    private var selection: CGRect?
    var cancel: (() -> Void)?
    var selected: ((CGRect) -> Void)?

    init(frame: NSRect, scale: CGFloat) { self.scale = scale; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    func updatePointer(_ point: CGPoint) {
        pointer = CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                          y: min(max(point.y, bounds.minY), bounds.maxY))
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) { updatePointer(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        if anchor == nil { pointer = nil; needsDisplay = true }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        updatePointer(convert(event.locationInWindow, from: nil))
        anchor = pointer
        selection = nil
    }
    override func mouseDragged(with event: NSEvent) {
        updatePointer(convert(event.locationInWindow, from: nil))
        guard let anchor, let pointer else { return }
        selection = CGRect(x: min(anchor.x, pointer.x), y: min(anchor.y, pointer.y),
                           width: abs(pointer.x - anchor.x), height: abs(pointer.y - anchor.y))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let selection, selection.width >= 2, selection.height >= 2 else { cancel?(); return }
        selected?(selection)
    }
    override func rightMouseDown(with event: NSEvent) { cancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel?() }
    }

    // Align the guides to a backing pixel, not a logical-point boundary.
    private func pixelCenter(_ value: CGFloat) -> CGFloat {
        (floor(value * scale) + 0.5) / scale
    }

    private func drawGuide(_ path: NSBezierPath) {
        // Fine alternating light/dark dashes, without a thick continuous outline.
        path.lineWidth = 1 / scale
        let dash: [CGFloat] = [3, 3]
        dash.withUnsafeBufferPointer {
            path.setLineDash($0.baseAddress, count: $0.count, phase: 0)
        }
        NSColor.black.withAlphaComponent(0.72).setStroke()
        path.stroke()
        dash.withUnsafeBufferPointer {
            path.setLineDash($0.baseAddress, count: $0.count, phase: 3)
        }
        NSColor.white.withAlphaComponent(0.78).setStroke()
        path.stroke()
    }

    private func drawBorder(_ rect: CGRect) {
        let r = CGRect(x: pixelCenter(rect.minX), y: pixelCenter(rect.minY),
                       width: max(0, pixelCenter(rect.maxX) - pixelCenter(rect.minX)),
                       height: max(0, pixelCenter(rect.maxY) - pixelCenter(rect.minY)))
        let path = NSBezierPath(rect: r)
        path.lineWidth = 3 / scale
        NSColor.black.withAlphaComponent(0.70).setStroke()
        path.stroke()
        path.lineWidth = 1 / scale
        NSColor.white.withAlphaComponent(0.95).setStroke()
        path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Replace the previous frame, including transparent pixels, so guides do not leave trails.
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setBlendMode(.copy)
            // A nearly invisible surface keeps the entire overlay mouse-interactive.
            context.setFillColor(NSColor.black.withAlphaComponent(0.01).cgColor)
            context.fill(dirtyRect)
            context.restoreGState()
        }

        if anchor != nil {
            // While dragging, the guides disappear. Only the solid outline and dimmed exterior
            // remain. The standard crosshair cursor marks the moving corner.
            if let selection {
                let dim = NSBezierPath(rect: bounds)
                dim.appendRect(selection)
                dim.windingRule = .evenOdd
                NSColor.black.withAlphaComponent(0.24).setFill()
                dim.fill()
                drawBorder(selection)
            }
            return
        }

        // Before dragging, keep the desktop at normal brightness and show only hairline guides.
        if let p = pointer {
            let x = pixelCenter(p.x), y = pixelCenter(p.y)
            let cross = NSBezierPath()
            // Leave a small gap around the native crosshair cursor.
            let gap: CGFloat = 9
            if x - gap > bounds.minX {
                cross.move(to: CGPoint(x: bounds.minX, y: y))
                cross.line(to: CGPoint(x: x - gap, y: y))
            }
            if x + gap < bounds.maxX {
                cross.move(to: CGPoint(x: x + gap, y: y))
                cross.line(to: CGPoint(x: bounds.maxX, y: y))
            }
            if y - gap > bounds.minY {
                cross.move(to: CGPoint(x: x, y: bounds.minY))
                cross.line(to: CGPoint(x: x, y: y - gap))
            }
            if y + gap < bounds.maxY {
                cross.move(to: CGPoint(x: x, y: y + gap))
                cross.line(to: CGPoint(x: x, y: bounds.maxY))
            }
            drawGuide(cross)
        }
    }
}
