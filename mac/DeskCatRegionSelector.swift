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

    private func stroke(_ path: NSBezierPath) {
        path.lineWidth = 2
        NSColor.black.withAlphaComponent(0.85).setStroke()
        path.stroke()
        path.lineWidth = 1
        let dash: [CGFloat] = [5, 4]
        dash.withUnsafeBufferPointer { path.setLineDash($0.baseAddress, count: $0.count, phase: 0) }
        NSColor.white.setStroke()
        path.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let dim = NSBezierPath(rect: bounds)
        if let selection { dim.appendRect(selection) }
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.24).setFill()
        dim.fill()

        if let selection {
            stroke(NSBezierPath(rect: selection))
            let pixels = "\(Int((selection.width * scale).rounded())) × \(Int((selection.height * scale).rounded()))"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let label = NSAttributedString(string: pixels, attributes: attrs)
            let size = label.size()
            let x = min(max(bounds.minX + 5, selection.midX - size.width / 2 - 7), bounds.maxX - size.width - 19)
            let y = max(bounds.minY + 5, selection.minY - size.height - 12)
            let box = NSRect(x: x, y: y, width: size.width + 14, height: size.height + 8)
            NSColor.black.withAlphaComponent(0.82).setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            label.draw(at: NSPoint(x: x + 7, y: y + 4))
        }
        if let p = pointer {
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: bounds.minX, y: p.y))
            cross.line(to: CGPoint(x: bounds.maxX, y: p.y))
            cross.move(to: CGPoint(x: p.x, y: bounds.minY))
            cross.line(to: CGPoint(x: p.x, y: bounds.maxY))
            stroke(cross)
        }
    }
}
