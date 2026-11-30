import Cocoa
import CoreGraphics
import Vision

/// Explicit, user-initiated captures only. Never records a screen stream.
@MainActor
final class DeskCatCaptureController {
    private weak var app: AppDelegate?
    private var cards: [UUID: DeskCatCaptureCard] = [:]
    private var task: Process?
    private var selector: DeskCatRegionSelector?
    private var temporaryDirectory: URL?
    private var hiddenWindows: [NSWindow] = []
    private var pending = false
    private var lastShortcut: TimeInterval = -100
    private var stopping = false

    init(app: AppDelegate) { self.app = app }

    var shortcutEnabled: Bool {
        get { app?.defaults.object(forKey: "capture.fnF3.enabled") as? Bool ?? true }
        set { app?.defaults.set(newValue, forKey: "capture.fnF3.enabled") }
    }

    var completionSound: Bool {
        get { app?.defaults.object(forKey: "capture.completionSound") as? Bool ?? true }
        set { app?.defaults.set(newValue, forKey: "capture.completionSound") }
    }

    var clickThrough: Bool {
        get { app?.defaults.bool(forKey: "capture.clickThrough") ?? false }
        set {
            app?.defaults.set(newValue, forKey: "capture.clickThrough")
            for card in cards.values { card.panel.ignoresMouseEvents = newValue }
        }
    }

    func shortcut() {
        let now = ProcessInfo.processInfo.systemUptime
        guard shortcutEnabled, !pending, !stopping, now - lastShortcut > 0.65 else { return }
        lastShortcut = now
        // Let the original key animation/statistics and event delivery finish first.
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopping else { return }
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
        guard !pending, !stopping, let app else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            app.systemFeedback("请授予屏幕录制权限")
            app.log("DeskCat capture: screen recording permission not granted")
            return
        }
        pending = true
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeskCat-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            pending = false
            app.log("DeskCat capture temp directory: \(error.localizedDescription)")
            app.systemFeedback("无法创建截图临时目录")
            return
        }
        temporaryDirectory = directory
        let output = directory.appendingPathComponent("capture.png")
        hiddenWindows = (app.cats.map { $0.panel as NSWindow } + cards.values.map { $0.panel as NSWindow })
            .filter { $0.isVisible }
        app.feedbackOverlay.reset()
        for window in hiddenWindows { window.orderOut(nil) }
        // Draw our own selector rather than asking the system to enter interactive mode.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, !self.stopping, self.pending else { return }
            let selector = DeskCatRegionSelector { [weak self] region in
                guard let self, !self.stopping, self.pending else { return }
                self.selector = nil
                guard let region else {
                    self.finish(output: output, status: -1)
                    return
                }
                // The overlay must be absent from the captured pixels.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.captureRegion(region, output: output)
                }
            }
            self.selector = selector
            selector.start()
        }
    }

    func cancelSelection() {
        selector?.cancel()
    }

    private func captureRegion(_ region: CGRect, output: URL) {
        guard !stopping, pending else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let r = region.integral
        let rect = "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
        // Capture only the selected rectangle; mute the built-in shutter sound.
        process.arguments = ["-x", "-t", "png", "-R" + rect, output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            DispatchQueue.main.async { self?.finish(output: output, status: status) }
        }
        task = process
        do { try process.run() }
        catch {
            app?.log("DeskCat screenshot launch: \(error.localizedDescription)")
            finish(output: output, status: -1)
            app?.systemFeedback("无法启动截图")
        }
    }

    private func finish(output: URL, status: Int32) {
        guard !stopping else { return }
        defer { cleanupTemporary() }
        task = nil
        pending = false
        // Restore only panels that were visible before capture and still exist.
        let live = (app?.cats.map { $0.panel as NSWindow } ?? []) + cards.values.map { $0.panel as NSWindow }
        for window in hiddenWindows where live.contains(where: { $0 === window }) {
            window.orderFrontRegardless()
        }
        hiddenWindows.removeAll()
        guard status == 0, let data = try? Data(contentsOf: output),
              let image = NSImage(data: data), image.isValid else {
            // Esc and empty selections are normal cancellations; no card or count.
            app?.log("DeskCat capture ended without image (status \(status))")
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
        if completionSound { NSBeep() }
        app?.systemFeedback("截图已固定", kind: "system")
    }

    private func cleanupTemporary() {
        if let directory = temporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        temporaryDirectory = nil
    }

    func stop() {
        stopping = true
        selector?.cancel()
        selector = nil
        if let task, task.isRunning { task.terminate() }
        task = nil
        cleanupTemporary()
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

        textView.isEditable = true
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
        guard expandedFrame == nil, factor.isFinite, factor > 0 else { return }
        let frame = panel.frame
        let area = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let w = min(max(panel.minSize.width, frame.width * factor), area.width)
        let h = min(max(panel.minSize.height, frame.height * factor), area.height)
        let x = min(max(area.minX, frame.midX - w / 2), area.maxX - w)
        let y = min(max(area.minY, frame.midY - h / 2), area.maxY - h)
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    @objc private func copyContent() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if !scrollView.isHidden && hasText { pb.setString(textView.string, forType: .string) }
        else { pb.setData(data, forType: .png) }
        owner?.feedback("已复制")
    }

    @objc private func save() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/DeskCat", isDirectory: true)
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
        opacityIndex = (opacityIndex + 1) % opacities.count
        panel.alphaValue = opacities[opacityIndex]
    }

    @objc private func ocr() {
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
