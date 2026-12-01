import Cocoa
import CoreGraphics
import Vision
import ScreenCaptureKit

/// Explicit, user-initiated captures only. Never records a screen stream.
@MainActor
final class DeskCatCaptureController {
    private weak var app: AppDelegate?
    private var cards: [UUID: DeskCatCaptureCard] = [:]
    private var captureTask: Task<Void, Never>?
    private var captureID: UUID?
    private var selector: DeskCatRegionSelector?
    private var hiddenWindows: [NSWindow] = []
    private var pending = false
    var isCapturing: Bool { pending }
    private var lastShortcut: TimeInterval = -100
    private var stopping = false

    // The actual macOS screen-capture effect, not the current alert sound.
    private lazy var shutterSound: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: false)
    }()

    private func playCompletionSound() {
        guard completionSound else { return }
        guard let sound = shutterSound else {
            app?.log("DeskCat capture: native Screen Capture.aif is unavailable")
            return
        }
        if sound.isPlaying { sound.stop() }
        // Relative playback gain; Core Audio applies the current system output volume.
        sound.volume = 0.4
        if !sound.play() { app?.log("DeskCat capture: could not play native shutter sound") }
    }

    init(app: AppDelegate) { self.app = app }

    var shortcutEnabled: Bool {
        get { DeskCatFeatures.enabled(.captureShortcut) && (app?.defaults.object(forKey: "capture.fnF3.enabled") as? Bool ?? true) }
        set { app?.defaults.set(newValue, forKey: "capture.fnF3.enabled") }
    }

    var completionSound: Bool {
        get { DeskCatFeatures.enabled(.captureSound) && (app?.defaults.object(forKey: "capture.completionSound") as? Bool ?? true) }
        set { app?.defaults.set(newValue, forKey: "capture.completionSound") }
    }

    var clickThrough: Bool {
        get { DeskCatFeatures.enabled(.cardClickThrough) && (app?.defaults.bool(forKey: "capture.clickThrough") ?? false) }
        set {
            app?.defaults.set(newValue, forKey: "capture.clickThrough")
            refreshClickThroughPolicy()
        }
    }

    func refreshClickThroughPolicy() { for card in cards.values { card.panel.ignoresMouseEvents = clickThrough } }
    func refreshOCRPolicy() { for card in cards.values { card.refreshOCRPolicy() } }

    func shortcut() {
        guard DeskCatFeatures.enabled(.captureCards) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard shortcutEnabled, !pending, !stopping, now - lastShortcut > 0.65 else { return }
        lastShortcut = now
        // Let the original key animation/statistics and event delivery finish first.
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopping, self.pending else { return }
            self.pending = false
            self.capture()
        }
    }

    func openPermissionSettings() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func capture() {
        guard DeskCatFeatures.enabled(.captureCards), !pending, !stopping, let app else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            app.systemFeedback("请授予屏幕录制权限")
            app.log("DeskCat capture: screen recording permission not granted")
            return
        }
        pending = true
        let id = UUID()
        captureID = id
        hiddenWindows = (app.cats.map { $0.panel as NSWindow } + cards.values.map { $0.panel as NSWindow })
            .filter { $0.isVisible }
        app.feedbackOverlay.reset()
        for window in hiddenWindows { window.orderOut(nil) }

        captureTask = Task { [weak self] in
            guard let self else { return }
            do {
                let frames = try await DeskCatFrozenScreen.capture()
                try Task.checkCancellation()
                guard self.captureID == id, self.pending, !self.stopping else { return }
                self.captureTask = nil
                let selector = DeskCatRegionSelector(frames: frames) { [weak self] cropped in
                    guard let self, self.captureID == id else { return }
                    self.finish(cropped)
                }
                selector.diagnostics = { [weak self] timing in self?.app?.log(timing) }
                self.selector = selector
                selector.start()
            } catch {
                guard self.captureID == id, !self.stopping else { return }
                self.app?.log("DeskCat ScreenCaptureKit: \(error.localizedDescription)")
                self.finish(nil)
                if !(error is CancellationError) { self.app?.systemFeedback("无法冻结屏幕，请检查屏幕录制权限") }
            }
        }
    }

    func cancelSelection() {
        guard pending else { return }
        if let selector {
            selector.cancel()
        } else {
            captureTask?.cancel()
            finish(nil)
        }
    }

    private func finish(_ cropped: CGImage?) {
        guard !stopping else { return }
        captureID = nil
        captureTask = nil
        selector = nil
        pending = false
        app?.flushCaptureInput()
        // Restore only panels that were visible before capture and still exist.
        let live = (app?.cats.map { $0.panel as NSWindow } ?? []) + cards.values.map { $0.panel as NSWindow }
        for window in hiddenWindows where live.contains(where: { $0 === window }) {
            window.orderFrontRegardless()
        }
        hiddenWindows.removeAll()
        guard DeskCatFeatures.enabled(.captureCards), let cropped else { return }
        let bitmap = NSBitmapImageRep(cgImage: cropped)
        guard let data = bitmap.representation(using: .png, properties: [:]),
              let image = NSImage(data: data), image.isValid else {
            app?.systemFeedback("截图编码失败")
            return
        }
        let card = DeskCatCaptureCard(data: data, image: image, owner: self)
        cards[card.id] = card
        card.panel.ignoresMouseEvents = clickThrough
        card.panel.orderFrontRegardless()
        if let app, app.statusReports && !app.privacy {
            let key = "capture.successCount"
            app.defaults.set(app.defaults.integer(forKey: key) + 1, forKey: key)
        }
        playCompletionSound()
        app?.systemFeedback("截图已固定", kind: "system")
    }

    func stop() {
        stopping = true
        app?.flushCaptureInput()
        captureID = nil
        captureTask?.cancel()
        captureTask = nil
        selector?.cancel()
        selector = nil
        hiddenWindows.removeAll()
        closeAll()
    }

    func showAll() {
        guard !pending else { return }
        for card in cards.values { card.panel.orderFrontRegardless() }
    }
    func hideAll() {
        hiddenWindows.removeAll { window in cards.values.contains { $0.panel === window } }
        for card in cards.values { card.panel.orderOut(nil) }
    }
    func closeAll() {
        for card in Array(cards.values) { card.panel.close() }
        cards.removeAll()
    }
    func remove(_ id: UUID) { cards.removeValue(forKey: id) }
    func feedback(_ message: String) { app?.systemFeedback(message) }
}

@MainActor
private final class DeskCatImageView: NSImageView {
    var zoom: ((CGFloat) -> Void)?
    override func magnify(with event: NSEvent) { zoom?(1 + event.magnification) }
}

@MainActor
final class DeskCatCaptureCard: NSObject, NSWindowDelegate {
    let id = UUID()
    let panel: NSPanel
    private weak var owner: DeskCatCaptureController?
    private let data: Data
    private let imageView = DeskCatImageView()
    private let textView = NSTextView()
    private let scrollView = NSScrollView()
    private let root = NSView()
    private var ocrButton: NSButton!
    private var ocrRunning = false
    private var hasText = false
    private var expandedFrame: NSRect?
    private var closed = false
    private var opacityIndex = 0
    private let opacities: [CGFloat] = [1, 0.8, 0.6, 0.4]

    init(data: Data, image: NSImage, owner: DeskCatCaptureController) {
        self.data = data
        self.owner = owner
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let ratio = max(0.1, image.size.width / max(1, image.size.height))
        let width = min(max(340, min(image.size.width, area.width * 0.5)), area.width)
        let height = min(max(180, width / ratio + 48), area.height * 0.7)
        let location = NSEvent.mouseLocation
        let rect = NSRect(x: min(max(area.minX, location.x + 12), area.maxX - width),
                          y: min(max(area.minY, location.y - height), area.maxY - height),
                          width: width, height: height)
        panel = NSPanel(contentRect: rect, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "DeskCat · 截图"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: 340, height: 160)
        panel.delegate = self

        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.zoom = { [weak self] factor in self?.resize(factor) }

        textView.isEditable = DeskCatFeatures.enabled(.ocrEditing)
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.font = .systemFont(ofSize: 14)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        scrollView.hasVerticalScroller = true
        scrollView.documentView = textView
        scrollView.isHidden = true
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        ocrButton = button("OCR", #selector(ocr))
        let buttons = NSStackView(views: [
            button("复制", #selector(copyContent)),
            ocrButton,
            button("保存", #selector(save)),
            button("透明度", #selector(changeOpacity)),
            button("收纳", #selector(stash))
        ])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.distribution = .fillEqually
        buttons.spacing = 4

        let stack = NSStackView(views: [imageView, scrollView, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            imageView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        panel.contentView = root
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.controlSize = .small
        return b
    }

    private func resize(_ factor: CGFloat) {
        guard DeskCatFeatures.enabled(.cardZoom), expandedFrame == nil, factor.isFinite, factor > 0 else { return }
        let frame = panel.frame
        let area = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let w = min(max(panel.minSize.width, frame.width * factor), area.width)
        let h = min(max(panel.minSize.height, frame.height * factor), area.height)
        let x = min(max(area.minX, frame.midX - w / 2), area.maxX - w)
        let y = min(max(area.minY, frame.midY - h / 2), area.maxY - h)
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    @objc private func copyContent() {
        guard DeskCatFeatures.enabled(.cardCopy) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        if !scrollView.isHidden && hasText { pb.setString(textView.string, forType: .string) }
        else { pb.setData(data, forType: .png) }
        owner?.feedback("已复制")
    }

    @objc private func save() {
        guard DeskCatFeatures.enabled(.cardSave) else { return }
        let dir = DeskCatFeatures.enabled(.cardCloudSave) ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Pictures/Applications/DeskCat/Screenshots", isDirectory: true) : FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("DeskCat/Screenshots", isDirectory: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = dir.appendingPathComponent("Screenshot-\(stamp.string(from: Date()))-\(id.uuidString.prefix(8)).png")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            owner?.feedback("截图已保存")
        } catch { owner?.feedback("截图保存失败"); NSLog("DeskCat capture save: %@", error.localizedDescription) }
    }

    @objc private func changeOpacity() {
        guard DeskCatFeatures.enabled(.cardOpacity) else { return }
        opacityIndex = (opacityIndex + 1) % opacities.count
        panel.alphaValue = opacities[opacityIndex]
    }

    func refreshOCRPolicy() { textView.isEditable = DeskCatFeatures.enabled(.ocrEditing) }

    @objc private func ocr() {
        guard DeskCatFeatures.enabled(.ocr) else { return }
        refreshOCRPolicy()
        if hasText {
            let showingText = !scrollView.isHidden
            scrollView.isHidden = showingText
            imageView.isHidden = !showingText
            ocrButton.title = showingText ? "文字" : "原图"
            return
        }
        guard !ocrRunning else { return }
        ocrRunning = true
        ocrButton.isEnabled = false
        ocrButton.title = "识别中"
        let bytes = data
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            let result: Result<String, Error>
            do {
                try VNImageRequestHandler(data: bytes, options: [:]).perform([request])
                result = .success((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
            } catch { result = .failure(error) }
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                self.ocrRunning = false
                self.ocrButton.isEnabled = true
                switch result {
                case .success(let text) where !text.isEmpty:
                    self.hasText = true
                    self.textView.string = text
                    self.imageView.isHidden = true
                    self.scrollView.isHidden = false
                    self.ocrButton.title = "原图"
                    self.owner?.feedback("文字识别完成")
                case .success:
                    self.ocrButton.title = "OCR"
                    self.owner?.feedback("未识别到文字")
                case .failure(let error):
                    self.ocrButton.title = "OCR"
                    self.owner?.feedback("文字识别失败")
                    NSLog("DeskCat OCR: %@", error.localizedDescription)
                }
            }
        }
    }

    @objc private func stash() {
        guard DeskCatFeatures.enabled(.cardStash) else { return }
        guard expandedFrame == nil else { return }
        let frame = panel.frame
        expandedFrame = frame
        let area = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let left = frame.midX < area.midX
        let tab = NSView(frame: .zero)
        let open = button("展开截图", #selector(restore))
        open.translatesAutoresizingMaskIntoConstraints = false
        tab.addSubview(open)
        NSLayoutConstraint.activate([
            open.centerXAnchor.constraint(equalTo: tab.centerXAnchor),
            open.centerYAnchor.constraint(equalTo: tab.centerYAnchor)
        ])
        panel.contentView = tab
        panel.minSize = NSSize(width: 130, height: 56)
        panel.setFrame(NSRect(x: left ? area.minX : area.maxX - 150,
                              y: min(max(area.minY, frame.midY - 29), area.maxY - 58),
                              width: 150, height: 58), display: true, animate: true)
    }

    @objc private func restore() {
        guard let frame = expandedFrame else { return }
        expandedFrame = nil
        panel.contentView = root
        panel.minSize = NSSize(width: 340, height: 160)
        let area = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let w = min(frame.width, area.width), h = min(frame.height, area.height)
        panel.setFrame(NSRect(x: min(max(area.minX, frame.minX), area.maxX - w),
                              y: min(max(area.minY, frame.minY), area.maxY - h),
                              width: w, height: h), display: true, animate: true)
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        owner?.remove(id)
    }
}
