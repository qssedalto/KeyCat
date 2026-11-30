import Cocoa

// Pure screen-space layout. All rectangles include the complete bubble and its tail.
// Use projected visible geometry rather than excluding the entire transparent panel.
enum FeedbackOverlayLayout {
    struct Request {
        let channel: String
        let size: CGSize
    }

    // Shared safety check for layout and intermediate animation frames.
    static func fits(_ frame: CGRect, screen: CGRect, blockers: [CGRect], gap: CGFloat = 0) -> Bool {
        guard screen.contains(frame) else { return false }
        return !blockers.contains { o in
            let padded = o.insetBy(dx: -gap, dy: -gap)
            return frame.minX < padded.maxX - 0.01 && frame.maxX > padded.minX + 0.01 &&
                   frame.minY < padded.maxY - 0.01 && frame.maxY > padded.minY + 0.01
        }
    }

    static func follow(_ current: CGRect, toward target: CGRect, dt: TimeInterval) -> CGRect {
        // Frame-rate independent exponential damping, no overshoot.
        let a = CGFloat(1 - exp(-min(0.05, max(0, dt)) / 0.045))
        func step(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            abs(x-y) < 0.20 ? y : x + (y-x)*a
        }
        return CGRect(x: step(current.minX,target.minX), y: step(current.minY,target.minY),
                      width: target.width, height: target.height)
    }

    static func solve(_ requests: [Request], head: CGRect, screen: CGRect,
                      blockers: [CGRect], previous: [String: CGRect] = [:]) -> [String: CGRect] {
        let bounds = screen.insetBy(dx: 6, dy: 6)
        let gap: CGFloat = 3
        guard bounds.width > 0, bounds.height > 0 else { return [:] }
        func desired(_ r: Request) -> CGPoint {
            // Place side bubbles diagonally near the ears, not beyond the whiskers.
            let sideY = head.maxY - min(head.height * 0.22, r.size.height * 0.45)
            let inset = head.width * 0.10
            switch r.channel {
            case "clipboard": return CGPoint(x: head.midX - r.size.width / 2, y: head.maxY + gap)
            case "system": return CGPoint(x: head.minX + inset - gap - r.size.width, y: sideY)
            default: return CGPoint(x: head.maxX - inset + gap, y: sideY)
            }
        }
        func score(_ f: CGRect, _ r: Request) -> CGFloat {
            let p = desired(r)
            // Prefer the nearest point on the intended side of the actual head.
            let belowPenalty: CGFloat = f.maxY <= head.midY ? 100 : 0
            let sidePenalty: CGFloat = (r.channel == "system" && f.midX > head.midX || r.channel == "activity" && f.midX < head.midX) ? 35 : 0
            return abs(f.minX - p.x) + abs(f.minY - p.y) * 1.15 + belowPenalty + sidePenalty
        }
        func bestFrame(_ r: Request, _ occupied: [CGRect]) -> CGRect? {
            let w = r.size.width, h = r.size.height
            guard w > 0, h > 0, w <= bounds.width, h <= bounds.height else { return nil }
            let p = desired(r)
            let ideal = CGRect(x: min(max(p.x,bounds.minX),bounds.maxX-w),
                               y: min(max(p.y,bounds.minY),bounds.maxY-h),width:w,height:h)
            if fits(ideal, screen: bounds, blockers: occupied, gap: gap) { return ideal }
            var xs = [p.x, bounds.minX, bounds.maxX - w, head.midX - w / 2]
            var ys = [p.y, bounds.minY, bounds.maxY - h, head.maxY + gap, head.minY - gap - h]
            if let old = previous[r.channel] {
                xs.append(old.minX); ys.append(old.minY)
            }
            for o in occupied {
                xs += [o.minX - gap - w, o.maxX + gap]
                ys += [o.minY - gap - h, o.maxY + gap]
            }
            var best: CGRect?
            var bestScore = CGFloat.infinity
            for x in xs {
                for y in ys {
                    let f = CGRect(x: min(max(x, bounds.minX), bounds.maxX - w),
                                   y: min(max(y, bounds.minY), bounds.maxY - h), width: w, height: h)
                    guard fits(f, screen: bounds, blockers: occupied, gap: gap) else { continue }
                    var cost = score(f, r)
                    // Hysteresis discourages switching between equivalent sides.
                    if let old = previous[r.channel] {
                        cost += min(8, (abs(f.minX-old.minX)+abs(f.minY-old.minY))*0.12)
                    }
                    if cost < bestScore { bestScore = cost; best = f }
                }
            }
            return best
        }
        // Try every order (at most 3!); prefer showing the largest number of
        // channels rather than letting one large bubble occlude the others.
        func orders(_ items: [Request]) -> [[Request]] {
            guard !items.isEmpty else { return [[]] }
            return items.indices.flatMap { i -> [[Request]] in
                var remaining = items
                let first = remaining.remove(at: i)
                return orders(remaining).map { [first] + $0 }
            }
        }
        // Fast path: keep ordinary motion cheap, avoiding 3! exhaustive searches.
        var direct: [String: CGRect] = [:]
        var directOccupied = blockers
        for r in requests {
            let p = desired(r)
            let f = CGRect(origin: p, size: r.size)
            guard fits(f, screen: bounds, blockers: directOccupied, gap: gap) else { break }
            direct[r.channel] = f; directOccupied.append(f)
        }
        if direct.count == requests.count { return direct }
        // Prefer a nearby existing arrangement when it remains entirely safe.
        // More expensive permutations only matter when channels would be hidden.
        var result: [String: CGRect] = [:]
        var cost = CGFloat.infinity
        for order in orders(requests) {
            var placed: [String: CGRect] = [:]
            var occupied = blockers
            var total: CGFloat = 0
            for r in order {
                if let frame = bestFrame(r, occupied) {
                    placed[r.channel] = frame
                    occupied.append(frame)
                    total += score(frame, r)
                    if let old = previous[r.channel] {
                        total += min(8, (abs(frame.minX-old.minX)+abs(frame.minY-old.minY))*0.12)
                    }
                }
            }
            if placed.count > result.count || (placed.count == result.count && total < cost) {
                result = placed; cost = total
            }
            // Single-channel layouts and near-ideal complete layouts need no further search.
            if placed.count == requests.count && total <= CGFloat(requests.count)*8 { break }
        }
        return result
    }
}

@MainActor
private final class FeedbackOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DeskCatFeedbackOverlay {
    private weak var app: AppDelegate?
    private let channels = ["clipboard", "system", "activity"]
    private final class Card {
        let panel: NSPanel
        let view: NSImageView
        var widthRatio: CGFloat = 0
        var heightRatio: CGFloat = 0
        var active = false
        var shownAt: TimeInterval = 0
        var expires = TimeInterval.infinity
        var displayed: CGRect?
        init(panel: NSPanel, view: NSImageView) { self.panel = panel; self.view = view }
    }
    private var cards: [String: Card] = [:]
    private var layoutDirty = true
    private var lastCatFrames: [CGRect] = []
    private var lastScreen = CGRect.null
    private var placements: [String: CGRect] = [:]
    private var collisionBlocks: [CGRect] = []
    private var lastMotionAt: TimeInterval = 0
    private struct Geometry: Equatable {
        let head: CGRect
        let blocks: [CGRect]
    }
    private var geometries: [ObjectIdentifier: Geometry] = [:]

    func receiveGeometry(_ event: [String: Any], from cat: CatPanel) {
        guard let app, !app.privacy, app.cats.contains(where: { $0 === cat }) else { return }
        func rect(_ value: Any?) -> CGRect? {
            guard let v = value as? [NSNumber], v.count == 4 else { return nil }
            let n = v.map { CGFloat($0.doubleValue) }
            guard n.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
                  n[2] > 0, n[3] > 0, n[0]+n[2] <= 1.001, n[1]+n[3] <= 1.001 else { return nil }
            return CGRect(x:n[0], y:n[1], width:n[2], height:n[3])
        }
        guard let head = rect(event["head"]), let raw = event["blocks"] as? [Any], raw.count <= 20 else { return }
        let blocks = raw.compactMap { rect($0) }
        let geometry = Geometry(head: head, blocks: blocks.isEmpty ? [head] : blocks)
        let key = ObjectIdentifier(cat)
        if geometries[key] != geometry {
            geometries[key] = geometry
            layoutDirty = true
        }
    }

    private func screenRect(_ rect: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x:frame.minX + rect.minX*frame.width,
               y:frame.maxY - rect.maxY*frame.height,
               width:rect.width*frame.width, height:rect.height*frame.height)
    }
    init(app: AppDelegate) { self.app = app }

    private func makeCard() -> Card {
        let panel = FeedbackOverlayPanel(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSImageView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.imageScaling = .scaleAxesIndependently
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        return Card(panel: panel, view: view)
    }

    func receive(_ event: [String: Any]) {
        guard let channel = event["channel"] as? String, channels.contains(channel) else { return }
        if event["hide"] as? Bool == true { clear(channel); return }
        guard let app, !app.privacy, !app.cats.isEmpty, app.main.pageReady,
              let png = event["png"] as? String, png.count <= 2_000_000,
              let data = Data(base64Encoded: png), let image = NSImage(data: data),
              let w = (event["widthRatio"] as? NSNumber)?.doubleValue,
              let h = (event["heightRatio"] as? NSNumber)?.doubleValue,
              let ttl = (event["ttl"] as? NSNumber)?.doubleValue,
              w.isFinite, h.isFinite, ttl.isFinite, w > 0, h > 0, w < 5, h < 5 else { return }
        let card = cards[channel] ?? makeCard()
        cards[channel] = card
        let t = ProcessInfo.processInfo.systemUptime
        if !card.active { card.shownAt = t }
        if !card.active || card.widthRatio != CGFloat(w) || card.heightRatio != CGFloat(h) { layoutDirty = true }
        card.active = true
        card.widthRatio = CGFloat(w); card.heightRatio = CGFloat(h)
        card.expires = ttl < 0 && channel == "system" ? .infinity : t + min(30, max(0.05, ttl))
        card.view.image = image
        tick()
    }

    private func clear(_ channel: String) {
        guard let card = cards[channel], card.active else { return }
        card.active = false
        card.displayed = nil
        card.view.image = nil
        card.panel.orderOut(nil)
        layoutDirty = true
    }

    func reset() {
        for channel in channels { clear(channel) }
        placements.removeAll()
        collisionBlocks.removeAll()
        lastMotionAt = 0
        layoutDirty = true
    }

    func tick() {
        guard let app, !app.privacy, !app.cats.isEmpty, app.main.pageReady else { reset(); return }
        guard app.panel.isVisible else {
            for card in cards.values where card.panel.isVisible {
                card.panel.orderOut(nil); card.displayed = nil
            }
            layoutDirty = true
            return
        }
        let t = ProcessInfo.processInfo.systemUptime
        for channel in channels {
            if let c = cards[channel], c.active, t >= c.expires { clear(channel) }
        }
        guard cards.values.contains(where: { $0.active }) else { lastMotionAt = 0; return }
        let dt = lastMotionAt == 0 ? 1.0/60 : max(0, t-lastMotionAt)
        lastMotionAt = t
        let cat = app.panel.frame
        // Geometry is in normalized top-left WebKit coordinates. Convert to
        // AppKit screen coordinates; this also works with Retina and scaling.
        guard let geometry = geometries[ObjectIdentifier(app.main)] else { return }
        let head = screenRect(geometry.head, in: cat)
        let headCenter = CGPoint(x:head.midX, y:head.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(headCenter) }) ?? app.panel.screen ?? NSScreen.main else { return }
        let visibleCats = app.cats.filter { $0.panel.isVisible }
        let frames = visibleCats.map { $0.panel.frame }
        let currentKeys = Set(app.cats.map { ObjectIdentifier($0) })
        geometries = geometries.filter { currentKeys.contains($0.key) }
        if layoutDirty || frames != lastCatFrames || screen.visibleFrame != lastScreen {
            let requests = channels.compactMap { channel -> FeedbackOverlayLayout.Request? in
                guard let c = cards[channel], c.active else { return nil }
                return .init(channel: channel, size: CGSize(width: ceil(c.widthRatio * cat.width), height: ceil(c.heightRatio * cat.width)))
            }
            let blockers = visibleCats.flatMap { c -> [CGRect] in
                guard let g = geometries[ObjectIdentifier(c)] else { return [c.panel.frame] }
                return g.blocks.map { screenRect($0, in: c.panel.frame) }
            }
            collisionBlocks = blockers
            placements = FeedbackOverlayLayout.solve(requests, head: head, screen: screen.visibleFrame, blockers: blockers, previous: placements)
            lastCatFrames = frames; lastScreen = screen.visibleFrame; layoutDirty = false
        }
        for channel in channels {
            guard let card = cards[channel], card.active else { continue }
            guard let target = placements[channel] else {
                if card.panel.isVisible { card.panel.orderOut(nil) }
                card.displayed = nil
                continue
            }
            // Animate only if the intermediate frame is safe. Use already displayed
            // neighbors rather than their future targets, so bubbles never cross.
            let neighbors = channels.filter { $0 != channel }.compactMap { key -> CGRect? in
                guard let other = cards[key], other.active, other.panel.isVisible else { return nil }
                return other.displayed
            }
            let blockers = collisionBlocks + neighbors
            let bounds = screen.visibleFrame.insetBy(dx: 3, dy: 3)
            func safe(_ f: CGRect) -> Bool {
                FeedbackOverlayLayout.fits(f, screen: bounds, blockers: blockers, gap: 0.75)
            }
            let current = card.displayed
            let next = current.map { FeedbackOverlayLayout.follow($0, toward: target, dt: dt) } ?? target
            let frame: CGRect
            if safe(next) { frame = next }
            else if let current, safe(current), current.size == target.size {
                // Try independent axes before jumping across an obstacle.
                let xOnly = CGRect(x: next.minX,y:current.minY,width:target.width,height:target.height)
                let yOnly = CGRect(x:current.minX,y:next.minY,width:target.width,height:target.height)
                if safe(xOnly), xOnly != current { frame = xOnly }
                else if safe(yOnly), yOnly != current { frame = yOnly }
                else if safe(target) { frame = target }
                else { frame = current }
            } else if safe(target) { frame = target }
            else {
                card.panel.orderOut(nil); card.displayed = nil
                continue
            }
            if card.panel.frame.size != frame.size {
                card.panel.setFrame(frame, display: true)
            } else if abs(card.panel.frame.minX-frame.minX) >= 0.20 || abs(card.panel.frame.minY-frame.minY) >= 0.20 {
                // Moving a panel need not redraw its unchanged image.
                card.panel.setFrameOrigin(frame.origin)
            }
            card.displayed = card.panel.frame
            let fadeIn = min(1, max(0, (t - card.shownAt) / 0.12))
            let fadeOut = card.expires.isFinite ? min(1, max(0, (card.expires - t) / 0.3)) : 1
            card.panel.alphaValue = CGFloat(fadeIn * fadeOut)
            if !card.panel.isVisible { card.panel.orderFrontRegardless() }
        }
    }
}
