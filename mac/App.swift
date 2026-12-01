import Cocoa
import WebKit
import IOKit.hid
import Darwin

/// Window size at scale 1, in points: the crop of the web scene's frame set in web/core.js
/// (`CROP`). At scale 1 the cat is drawn at the size it has on the reference web page.
let designSize = CGSize(width: 408, height: 368)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// The main cat first; a second one joins when 第二只猫 is on.
    var cats: [CatPanel] = []
    var main: CatPanel { cats[0] }
    var panel: NSPanel { main.panel }
    var statusItem: NSStatusItem!
    var timer: Timer?
    var tapRetry: Timer?
    var statusTimer: Timer?
    var eventTap: CFMachPort?
    var captureShortcutFilterTap: CFMachPort?
    var captureShortcutF3Consumed = false
    var keyboardAllowed = true
    var pendingDelta = CGPoint.zero
    var captureDistanceSamples: [DeskCatCaptureDistanceSample] = []
    var lastCaptureInputFlush: TimeInterval = -100
    lazy var physicalMotion = DeskCatPhysicalMotion(defaults: defaults)
    var pointerDevice = "mouse"
    var pointerMouseAt: TimeInterval = -100
    var pointerPadAt: TimeInterval = -100
    var pointerMouseWheelAt: TimeInterval = -100
    var pointerPadWheelAt: TimeInterval = -100
    var pointerManagers: [IOHIDManager] = []
    var pointerGestureMonitors: [Any] = []
    var heldModifiers = Set<Int>()
    private var lastCharacterModifierState = ""
    var shortcutModifierTokens: [Int: UUID] = [:]
    var specialHID: IOHIDManager?
    var mouseHIDProbe: IOHIDManager?
    var mousePopupTimes: [String: TimeInterval] = [:]
    var specialTimes: [String: TimeInterval] = [:]
    var functionSymbolCache: [String: String] = [:]
    /// Keys the page thinks are down, with when they went down (see releaseLostKeys).
    var heldKeys: [Int: Date] = [:]
    var heldCheck: Timer?
    /// Count only, for status.txt; which keys were pressed is never kept.
    var keyEvents = 0
    /// Not remembered across restarts: a pomodoro started yesterday is over.
    var pomodoro = false
    /// Off in the check modes, which must not overwrite the real app's status.txt.
    var statusReports = true
    let defaults = UserDefaults.standard
    lazy var settings = SettingsWindow(app: self)
    lazy var stats = StatsWindow(app: self)
    lazy var archiveController = DeskCatArchiveController(app: self)
    lazy var inputStatistics = DeskCatStatisticsStore(
        url: supportFile("DeskCatStatistics.sqlite")
    )
    lazy var appActivityMonitor =
        DeskCatAppActivityMonitor(app: self)

    lazy var inputCollector = DeskCatInputCollector(
        store: inputStatistics
    )
    lazy var capsLockMonitor = DeskCatCapsLockMonitor(app: self)
    lazy var dictationMonitor = DeskCatDictationMonitor(app: self)
    lazy var systemStateMonitor = DeskCatSystemStateMonitor(app: self)
    let musicBeatMonitor = DeskCatMusicBeatMonitor()
    var musicAudioEnabled = false
    var musicTaps: [TimeInterval] = []
    var lastMusicPresentation = false
    var lastMusicIdlePoll: TimeInterval = -100
    var musicIdleReading: Double = 0
    var musicPoseStatus = "等待动画页面"
    var musicUseAudioTempo: Bool {
        get { defaults.object(forKey: "musicUseAudioTempo") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "musicUseAudioTempo") }
    }
    lazy var adjustmentMonitor = DeskCatAdjustmentMonitor(app: self)
    lazy var clipboardHUD = CatClipboardHUD(app: self)
    lazy var feedbackOverlay = DeskCatFeedbackOverlay(app: self)
    lazy var updater = Updater(app: self)
    lazy var screenshots = DeskCatCaptureController(app: self)
    private let nintendoController = NintendoControllerManager()
    private let nintendoOJD = NintendoOJDSession()
    private let nintendoRouter = NintendoInputRouter()
    private(set) var nintendoInputSource = "waiting"
    private var nintendoOJDSelected: Bool { nintendoInputSource != "native" }
    var nintendoInputPreference: String {
        get {
            let value = defaults.string(forKey: "nintendoInputPreference") ?? "auto"
            return ["auto", "native", "ojd"].contains(value) ? value : "auto"
        }
        set {
            guard ["auto", "native", "ojd"].contains(newValue) else { return }
            defaults.set(newValue, forKey: "nintendoInputPreference")
            reconnectNintendoInput()
        }
    }
    private func selectNintendoSource(_ source: String) {
        guard source != nintendoInputSource else { return }
        // Invalidate the old source before stopping it; no stale edges can be counted.
        nintendoInputSource = source
        nintendoController.allowActivation = false
        nintendoController.stop()
        nintendoOJD.stop()
        nintendoGameKeyboard.releaseAll()
        handleNintendoEvent(["kind":"disconnected"])
        nintendoResult = source == "native" ? "原生 HID 观察中" :
            source == "ojd" ? "OJD 只读观察；游戏输入与震动仍由 OJD 管理" :
            "等待确认 OJD 状态；不会抢占手柄"
        if source == "native" {
            nintendoController.allowActivation = true
            nintendoController.start()
        }
        settings.refreshController()
    }
    private func pollNintendoInput() {
        guard statusReports else { return }
        nintendoRouter.poll { [weak self] state in
            guard let self else { return }
            let source = NintendoInputRouter.source(preference: self.nintendoInputPreference, service: state)
            self.selectNintendoSource(source)
            if source == "ojd" { self.nintendoOJD.start() }
        }
    }
    private(set) var nintendoConnected = false
    private(set) var nintendoAxes = [0, 0, 0, 0]
    private var nintendoGaming = false
    private var nintendoLastGamePoll: TimeInterval = -100
    private(set) var nintendoDiagnosticBusy = false
    private(set) var nintendoResult = "USB 连接手柄后，使用任天堂直连启动 Steam。"
    private(set) var nintendoPhysicalButtons = Set<String>()
    private var steamDirectProcess: Process?
    private let nintendoGameKeyboard = NintendoGameKeyboard()
    private var nintendoKeyboardAxes = [0.0, 0.0, 0.0, 0.0]
    var nintendoKeyboardCompatibility: Bool {
        get { defaults.bool(forKey:"nintendoKeyboardCompatibility") }
        set {
            nintendoGameKeyboard.releaseAll()
            defaults.set(newValue,forKey:"nintendoKeyboardCompatibility")
            settings.refreshController()
        }
    }
    var nintendoKeyboardSwapAB: Bool {
        get { defaults.bool(forKey:"nintendoKeyboardSwapAB") }
        set {
            guard newValue != nintendoKeyboardSwapAB else { return }
            nintendoGameKeyboard.releaseAll()
            defaults.set(newValue,forKey:"nintendoKeyboardSwapAB")
        }
    }
    var nintendoKeyboardSwapXY: Bool {
        get { defaults.bool(forKey:"nintendoKeyboardSwapXY") }
        set {
            guard newValue != nintendoKeyboardSwapXY else { return }
            nintendoGameKeyboard.releaseAll()
            defaults.set(newValue,forKey:"nintendoKeyboardSwapXY")
        }
    }
    var nintendoKeyboardPermission: Bool { NintendoGameKeyboard.permitted }
    func requestNintendoKeyboardPermission() {
        NintendoGameKeyboard.requestPermission()
        settings.refreshController()
    }
    private func updateNintendoKeyboard() {
        nintendoGameKeyboard.update(enabled:statusReports && nintendoKeyboardCompatibility && !privacy && !nintendoOJDSelected,
            connected:nintendoConnected,buttons:nintendoPhysicalButtons,axes:nintendoKeyboardAxes,
            swapAB:nintendoKeyboardSwapAB,swapXY:nintendoKeyboardSwapXY)
    }

    private func steamAlreadyRunning() -> Bool {
        if steamDirectProcess?.isRunning == true { return true }
        return NSWorkspace.shared.runningApplications.contains { app in
            app.bundleIdentifier == "com.valvesoftware.steam" || app.executableURL?.lastPathComponent == "steam_osx"
        }
    }
    func launchNintendoDirectSteam() {
        guard !nintendoDiagnosticBusy else { return }
        guard !nintendoOJDSelected else { nintendoResult="OJD 模式或状态未确认时请正常启动 Steam；确认 OJD 已退出后才可使用直连按钮。";settings.refreshController();return }
        guard !steamAlreadyRunning() else {
            nintendoResult = "Steam 已在运行。请先完全退出 Steam，再启动（完整 21 键映射需要启动时加载）。"
            settings.refreshController()
            return
        }
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steam_osx")
        guard FileManager.default.isExecutableFile(atPath:path.path) else {
            nintendoResult = "未找到 Steam 客户端：\(path.path)"
            settings.refreshController()
            return
        }
        let process = Process()
        process.executableURL = path
        process.currentDirectoryURL = path.deletingLastPathComponent()
        process.environment = NintendoSteamDirect.environment(base:ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            steamDirectProcess = process
            nintendoResult = "已发起 Steam 任天堂直连启动，完整 21 键映射已传给本次进程。请检查 Steam 输入测试；不需要再导入映射。"
        } catch { nintendoResult = "Steam 启动失败：\(error.localizedDescription)" }
        settings.refreshController()
    }
    func reconnectNintendoInput() {
        guard statusReports, !nintendoDiagnosticBusy else { return }
        selectNintendoSource("waiting")
        nintendoRouter.invalidate()
        pollNintendoInput()
    }
    func runNintendoSwitch2TransportCheck() {
        guard !nintendoDiagnosticBusy else { return }
        nintendoDiagnosticBusy = true
        nintendoResult = "正在检查 USB / HID 注册表…"
        settings.refreshController()
        let connected = nintendoConnected
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = NintendoSwitch2Transport.inspect() +
                "\n检查开始时 DeskCat 有效输入：\(connected ? "有" : "无")"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.nintendoDiagnosticBusy = false
                self.nintendoResult = result
                self.settings.refreshController()
            }
        }
    }
    var nintendoGamePreference: String {
        get { defaults.string(forKey: "nintendoGamePreference") ?? "auto" }
        set {
            defaults.set(newValue, forKey: "nintendoGamePreference")
            pollNintendoGameMode(force: true)
        }
    }

    var nintendoPosePreference: String {
        get { defaults.string(forKey: "nintendoPosePreference") == "grip" ? "grip" : "float" }
        set {
            defaults.set(newValue == "grip" ? "grip" : "float", forKey: "nintendoPosePreference")
            sendNintendoPose()
        }
    }

    private func sendNintendoPose() {
        js("window.dispatchEvent(new CustomEvent('deskcat-controller', {detail: {kind:'pose',value:'\(nintendoPosePreference)'}}))")
    }

    private func pollNintendoGameMode(force: Bool = false) {
        guard statusReports else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - nintendoLastGamePoll >= 1 else { return }
        nintendoLastGamePoll = now
        // Native Steam games normally run as an app under steamapps/common.
        // Steam itself is not a game; wrappers or nonstandard libraries can use manual mode.
        let game = nintendoGamePreference == "on" ||
            (nintendoConnected && nintendoGamePreference == "auto" && NSWorkspace.shared.runningApplications.contains { app in
                guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
                return [app.bundleURL, app.executableURL].compactMap { $0?.standardizedFileURL.path.lowercased() }
                    .contains { $0.contains("/steamapps/common/") }
            })
        guard force || game != nintendoGaming else { return }
        nintendoGaming = game
        js("window.dispatchEvent(new CustomEvent('deskcat-controller', {detail: {kind:'gameMode',active:\(game)}}))")
    }

    var scale: CGFloat {
        get { CGFloat(defaults.object(forKey: "catScale") as? Double ?? 0.9) }
        set { defaults.set(Double(newValue), forKey: "catScale") }
    }
    var coat: String {
        get { defaults.string(forKey: "coat") ?? "black" }
        set { defaults.set(newValue, forKey: "coat") }
    }
    /// The second cat's coat; it shares the rest of the look with the main cat.
    var coat2: String {
        get { defaults.string(forKey: "cat2.coat") ?? "orange" }
        set { defaults.set(newValue, forKey: "cat2.coat") }
    }
    /// "2d" (flat, the default) or "3d" (soft shading).
    var style: String {
        get { defaults.string(forKey: "style") ?? "2d" }
        set { defaults.set(newValue, forKey: "style") }
    }
    /// Stripes are remembered per coat: "auto" lets the page pick (orange is a tabby, grey is plain).
    var pattern: String {
        get { defaults.string(forKey: "pattern.\(coat)") ?? "auto" }
        set { defaults.set(newValue, forKey: "pattern.\(coat)") }
    }
    var eyeColor: String {
        get { defaults.string(forKey: "eyeColor") ?? "auto" }
        set { defaults.set(newValue, forKey: "eyeColor") }
    }
    var eyeShine: String {
        get { defaults.string(forKey: "eyeShine") ?? "classic" }
        set { defaults.set(newValue, forKey: "eyeShine") }
    }
    var blush: Bool {
        get { defaults.bool(forKey: "blush") }
        set { defaults.set(newValue, forKey: "blush") }
    }
    var whiskers: Bool {
        get { defaults.object(forKey: "whiskers") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "whiskers") }
    }
    var collar: String {
        get { defaults.string(forKey: "collar") ?? "none" }
        set { defaults.set(newValue, forKey: "collar") }
    }
    var gloves: String {
        get { defaults.string(forKey: "gloves") ?? "auto" }
        set { defaults.set(newValue, forKey: "gloves") }
    }
    var mouseCable: Bool {
        get { defaults.object(forKey: "mouseCable") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "mouseCable") }
    }
    var keyboardColor: String {
        get { defaults.string(forKey: "keyboardColor") ?? "cream" }
        set { defaults.set(newValue, forKey: "keyboardColor") }
    }
    /// How see-through the whole picture is, 1 solid.
    var opacity: Double {
        get { defaults.object(forKey: "opacity") as? Double ?? 1 }
        set { defaults.set(newValue, forKey: "opacity") }
    }
    /// Behaviour settings from the 调节 window, only those changed from the defaults in web/tuning.js.
    var tune: [String: Any] {
        get { defaults.dictionary(forKey: "tune") ?? [:] }
        set { defaults.set(newValue, forKey: "tune") }
    }
    var privacy: Bool {
        get { defaults.bool(forKey: "privacy") }
        set {
            if newValue != privacy {
                flushPhysicalMotion(force: true)
                physicalMotion.setRecording(statusReports && !newValue && DeskCatFeatures.enabled(.pointerDistance))
            }
            defaults.set(newValue, forKey: "privacy")
            if newValue { nintendoGameKeyboard.releaseAll() }
        }
    }
    /// Clicks always pass through to the window underneath; the menu is then reached from the menu bar.
    var clickThrough: Bool {
        get { defaults.bool(forKey: "clickThrough") }
        set {
            defaults.set(newValue, forKey: "clickThrough")
            for cat in cats { cat.updateMouseTarget() }
        }
    }
    var sleepAfter: Int {
        get { defaults.object(forKey: "sleepAfter") as? Int ?? 60 }
        set { defaults.set(newValue, forKey: "sleepAfter") }
    }
    /// The purr; off unless asked for.
    var sound: Bool {
        get { defaults.bool(forKey: "sound") }
        set { defaults.set(newValue, forKey: "sound") }
    }
    /// Holiday hats and scarf, and the winter fluff.
    var festival: Bool {
        get { defaults.object(forKey: "festival") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "festival") }
    }
    /// The mug on the desk that the cat now and then pushes off.
    var cup: Bool {
        get { defaults.object(forKey: "cup") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "cup") }
    }
    var secondCat: Bool {
        get { defaults.bool(forKey: "secondCat") }
        set { defaults.set(newValue, forKey: "secondCat") }
    }
    /// "play": both cats have a keyboard and mouse; "split": the main cat types, the second works the mouse.
    var pairMode: String {
        get { defaults.string(forKey: "pairMode") ?? "play" }
        set { defaults.set(newValue, forKey: "pairMode") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DeskCatLegacy.migratePreferences()
        NSApp.setActivationPolicy(.accessory)
        cats = [CatPanel(app: self, index: 0)]
        applyScale(scale, keepOrigin: false)
        panel.orderFrontRegardless()
        if secondCat { setSecondCat(true) }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🐈‍⬛"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if statusReports { _ = inputStatistics }
        installMouseMonitors()
        archiveController.start()
        DeskCatImageOrganizer.shared.start()
        // Backfill every surviving day, including yesterday, on first launch.
        if let raw = defaults.data(forKey: "memory"),
           let saved = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            inputStatistics.saveDailyRewards(memory: saved)
        }
        clipboardHUD.start()

        if statusReports {
            systemStateMonitor.start()
            if DeskCatFeatures.enabled(.appActivity) { appActivityMonitor.start() }
        }
        startKeyboardTap()
        let check = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseLostKeys() }
        }
        RunLoop.main.add(check, forMode: .common)
        heldCheck = check
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        updater.start()
        if statusReports { startNintendoController() }
    }

    private func startNintendoController() {
        configureNintendoCallbacks()
        nintendoController.allowActivation = false
        pollNintendoInput()
    }
    private func configureNintendoCallbacks() {
        nintendoController.onEvent = { [weak self] event in
            guard let self, self.nintendoInputSource == "native" else { return }
            self.handleNintendoEvent(event)
        }
        nintendoController.onButtonDown = { [weak self] name in
            guard let self, self.nintendoInputSource == "native" else { return }
            self.recordNintendoButton(name)
        }
        nintendoController.onDiagnostic = { message in
            NSLog("DeskCat Nintendo: %@", message)
        }
        nintendoOJD.onEvent = { [weak self] event in
            guard let self, self.nintendoInputSource == "ojd" else { return }
            if event["kind"] as? String == "button", event["down"] as? Bool == true,
               let name = event["name"] as? String, !self.nintendoPhysicalButtons.contains(name) {
                self.recordNintendoButton(name)
            }
            self.handleNintendoEvent(event)
        }
        nintendoOJD.onStatus = { [weak self] message in
            guard let self, self.nintendoInputSource == "ojd" else { return }
            self.nintendoResult = message
            self.settings.refreshController()
            NSLog("DeskCat OJD: %@", message)
        }
        nintendoOJD.onEnd = { [weak self] in self?.settings.refreshController() }
    }
    private func recordNintendoButton(_ name: String) {
        guard statusReports, !privacy else { return }
        // Keep the existing statistics source so historical totals are continuous.
        inputStatistics.record("controller_button", name, "nintendo_usb")
    }
    private func handleNintendoEvent(_ event: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: event),
                  let json = String(data: data, encoding: .utf8) else { return }
            self.js("window.dispatchEvent(new CustomEvent('deskcat-controller', {detail: \(json)}))")
            if let kind = event["kind"] as? String {
                if kind == "connected" || kind == "disconnected" {
                    let connected = kind == "connected"
                    if connected != self.nintendoConnected {
                        self.nintendoConnected = connected
                        if !connected {
                            self.nintendoAxes = [0, 0, 0, 0]; self.nintendoKeyboardAxes = [0, 0, 0, 0]
                            self.nintendoPhysicalButtons.removeAll(); self.nintendoGameKeyboard.releaseAll()
                        }
                        self.settings.refreshPhysicalButtons()
                        NSLog("DeskCat Nintendo: %@", kind)
                        self.pollNintendoGameMode(force: true)
                    }
                } else if kind == "snapshot", let buttons = event["buttons"] as? [String] {
                    self.nintendoPhysicalButtons = Set(buttons)
                    self.settings.refreshPhysicalButtons()
                } else if kind == "button", let name = event["name"] as? String, let down = event["down"] as? Bool {
                    if down { self.nintendoPhysicalButtons.insert(name) } else { self.nintendoPhysicalButtons.remove(name) }
                    self.settings.refreshPhysicalButtons()
                } else if kind == "sticks", let raw = event["raw"] as? [Int], raw.count == 4 {
                    self.nintendoAxes = raw
                    if let axes = event["axes"] as? [Double], axes.count == 4 { self.nintendoKeyboardAxes = axes }
                }
                self.updateNintendoKeyboard()
            }
    }

    func applicationWillTerminate(_ notification: Notification) {
        nintendoRouter.shutdown()
        nintendoInputSource = "waiting"
        nintendoOJD.stop()
        nintendoGameKeyboard.releaseAll()
        nintendoController.stop()
        screenshots.stop()
        feedbackOverlay.reset()

        adjustmentMonitor.reset()
        setMusicAudio(false)
        systemStateMonitor.stop()
        appActivityMonitor.stop()
        capsLockMonitor.stop()
        dictationMonitor.stop()
        flushPhysicalMotion(force: true)
        if statusReports {
            inputStatistics.finish()
        }
        updater.install()
    }

    /// Adds or removes the second cat, next to the main one.
    func setSecondCat(_ on: Bool) {
        secondCat = on
        if on, cats.count == 1 {
            let cat = CatPanel(app: self, index: 1)
            cats.append(cat)
            let size = panel.frame.size
            let origin = savedOrigin(for: cat) ?? CGPoint(x: panel.frame.minX - size.width * 0.72, y: panel.frame.minY)
            cat.panel.setFrame(CGRect(origin: origin, size: size), display: true)
            if panel.isVisible { cat.panel.orderFrontRegardless() }
        } else if !on, cats.count > 1 {
            let cat = cats.removeLast()
            cat.panel.orderOut(nil)
            cat.webView.configuration.userContentController.removeScriptMessageHandler(forName: "cat")
            main.js("cat.friend(null)")
        }
        pushOptions()
    }

    func pageLoaded(_ cat: CatPanel) {
        if cat.isMain { feedbackOverlay.reset() }
        // The main cat keeps the memory; hand it over before anything else happens.
        if cat.isMain { cat.js("cat.memory(\(memoryJSON))") }
        pushOptions(to: cat)
        if statusReports {
            if nintendoOJDSelected {
                handleNintendoEvent(["kind":nintendoConnected ? "connected":"disconnected"])
                if nintendoConnected {
                    handleNintendoEvent(["kind":"snapshot","buttons":nintendoPhysicalButtons.sorted()])
                    handleNintendoEvent(["kind":"sticks","raw":nintendoAxes,"axes":nintendoKeyboardAxes])
                }
            } else { nintendoController.sendSnapshot() }
            sendNintendoPose()
            pollNintendoGameMode(force: true)
        }
        cat.js("cat.musicPlaying(\(musicPresentationPlaying),\(musicMode == "on" && DeskCatFeatures.enabled(.musicPose)))")
        cat.js("cat.musicTempo(\(musicEffectiveBPM),false)")
        cat.js("cat.pointerDevice('\(pointerDevice)')")
        cat.lastFriend = nil
        cat.js(feedbackSymbolCatalogScript())

        cat.js(characterModifierScript(
            CGEventSource.flagsState(.combinedSessionState)
        ))

        cat.js(capsLockMonitor.presentationScript(
            CGEventSource.flagsState(.combinedSessionState)
        ))

        if dictationMonitor.active ||
           dictationMonitor.voiceKeyHeld {
            cat.js(dictationMonitor.presentationScript())
        }

        guard cat.isMain, statusReports else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.reportStatus() }
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportStatus() }
        }
    }

    /// ~/Library/Application Support/DeskCat/<name>, creating the folder if needed.
    func supportFile(_ name: String) -> URL {
        return DeskCatLegacy.supportFile(name)
    }

    /// Appends to log.txt in the support folder (lifecycle only, never input).
    func log(_ text: String) {
        let url = supportFile("log.txt")
        let line = "\(Date()) \(text)\n".data(using: .utf8)!
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    /// What the cat remembers (web/life.js), kept as the JSON the page posted.
    var memoryJSON: String {
        guard let data = defaults.data(forKey: "memory"), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }

    func options(for cat: CatPanel) -> [String: Any] {
        let role = secondCat && pairMode == "split" ? (cat.isMain ? "keys" : "mouse") : "both"
        return ["style": style, "coat": cat.isMain ? coat : coat2, "pattern": cat.isMain ? pattern : "auto",
                "eye": eyeColor, "shine": eyeShine, "blush": blush, "whiskers": whiskers, "collar": collar,
                "gloves": gloves, "cable": mouseCable, "board": keyboardColor, "opacity": opacity,
                "privacy": privacy, "sleepAfter": sleepAfter > 0 ? sleepAfter : 1e9, "tune": tune,
                "sound": sound, "festival": festival, "cup": cup, "pomodoro": cat.isMain && pomodoro,
                "role": role, "persist": cat.isMain]
    }

    func pushOptions() {
        for cat in cats { pushOptions(to: cat) }
    }

    func pushOptions(to cat: CatPanel) {
        guard let data = try? JSONSerialization.data(withJSONObject: options(for: cat)),
              let json = String(data: data, encoding: .utf8) else { return }
        cat.js("cat.options(\(json))")
    }

    /// Input and anything else every cat should hear.
    func js(_ script: String) {
        for cat in cats { cat.js(script) }
    }

    // MARK: Frame loop: forward the pointer to the page.

    func flushPhysicalMotion(force: Bool = false) {
        physicalMotion.finishReports()
        physicalMotion.flush(force: force) { bucket, count in
            guard statusReports else { return }
            inputStatistics.record(bucket.metric.category, bucket.metric.name, bucket.metric.source,
                                   timeMS: bucket.timeMS, count: count)
        }
    }

    func tick() {
        if screenshots.isCapturing {
            nintendoGameKeyboard.releaseAll()
            pendingDelta = .zero
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastCaptureInputFlush >= 1 {
                lastCaptureInputFlush = now
                flushCaptureInput()
            }
            return
        }
        pollNintendoInput()
        updateNintendoKeyboard()
        pollNintendoGameMode()
        physicalMotion.setRecording(statusReports && !privacy && DeskCatFeatures.enabled(.pointerDistance))
        flushPhysicalMotion()
        let physicalCalls = physicalMotion.animationCalls()
        let delta = pendingDelta
        pendingDelta = .zero
        systemStateMonitor.poll()
        systemStateMonitor.pollMusicPlayback()
        pollMusicPresentation()
        adjustmentMonitor.poll()
        systemStateMonitor.pollSpotlightFast()
        feedbackOverlay.tick()
        let screen = NSEvent.mouseLocation
        for cat in cats {
            let page = cat.pagePoint(screen: screen)
            var calls: [String] = []
            if page != cat.lastCursor {
                cat.lastCursor = page
                calls.append("cat.cursor(\(Int(page.x)),\(Int(page.y)))")
            }
            if delta != .zero { calls.append(String(format: "cat.mouseMove(%.1f,%.1f,true)", delta.x, delta.y)) }
            calls.append(contentsOf: physicalCalls)
            // Each cat knows where the other one's head is, to look at it and play.
            if cats.count > 1 {
                let other = cats[1 - cat.index]
                let at = cat.pagePoint(screen: other.headOnScreen)
                if cat.lastFriend.map({ abs($0.x - at.x) + abs($0.y - at.y) > 2 }) ?? true {
                    cat.lastFriend = at
                    calls.append("cat.friend(\(Int(at.x)),\(Int(at.y)))")
                }
            }
            if !calls.isEmpty {
                let script = calls.joined(separator: ";")
                cat.js(script)
            }
            if cat.hit != "none" && !cat.dragging { refreshCursor(cat) }
        }
    }

    /// Messages from a cat's page: what is under the pointer, the memory to keep, a file to save,
    /// a picture for the 今日小结 card, something to pass on to the other cat.
    func catMessage(_ cat: CatPanel, _ body: [String: Any]) {
        if let pose = body["musicPose"] as? String {
            if cat.isMain { musicPoseStatus = pose }
        } else if let geometry = body["feedbackGeometry"] as? [String: Any] {
            feedbackOverlay.receiveGeometry(geometry, from: cat)
        } else if cat.isMain, let feedback = body["feedbackOverlay"] as? [String: Any] {
            feedbackOverlay.receive(feedback)
        } else if let value = body["hit"] as? String {
            cat.hit = value
            cat.updateMouseTarget()
            refreshCursor(cat)
        } else if cat.isMain, let event = body["catStatEvent"] as? [String: Any] {
            if statusReports, !privacy, let name = event["name"] as? String,
               ["pets","pushes","breaks","focus","blinks"].contains(name),
               let timestamp = event["timeMS"] as? NSNumber, let count = event["count"] as? NSNumber {
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                let ms = timestamp.int64Value
                if ms >= now - 60000 && ms <= now + 1000 && count.int64Value > 0 && count.int64Value <= 1000 {
                    inputStatistics.record("cat_event", name, "cat", timeMS: ms, count: count.int64Value)
                }
            }
        } else if cat.isMain, let memory = body["memory"] as? [String: Any] {
            if let data = try? JSONSerialization.data(withJSONObject: memory) { defaults.set(data, forKey: "memory") }
            inputStatistics.saveDailyRewards(memory: memory)
            stats.memoryChanged()
        } else if let file = body["saveFile"] as? [String: Any], let name = file["name"] as? String,
                  let base64 = file["base64"] as? String {
            saveToPictures(name: name, base64: base64)
        } else if let portrait = body["portrait"] as? String {
            stats.showPortrait(portrait)
        } else if let event = body["friend"] as? String, ["swat", "blink"].contains(event), cats.count > 1 {
            cats[1 - cat.index].js("cat.friendEvent('\(event)')")
        }
    }

    /// Saves GIFs to the iCloud DeskCat folder when enabled, otherwise to ~/Pictures/DeskCat, and reveals the file in Finder.
    func saveToPictures(name: String, base64: String) {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard ["gif", "png"].contains((safe as NSString).pathExtension.lowercased()), !safe.hasPrefix("."),
              let data = Data(base64Encoded: base64) else { return }
        let dir: URL
        if (safe as NSString).pathExtension.lowercased() == "gif", DeskCatFeatures.enabled(.gifCloudOutput) {
            dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Pictures/Applications/DeskCat/GIF", isDirectory: true)
        } else {
            dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DeskCat", isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(safe)
            try data.write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            log("saved \(safe)")
        } catch {
            log("saving \(safe) failed: \(error.localizedDescription)")
        }
    }

    func refreshCursor(_ cat: CatPanel) {
        guard !screenshots.isCapturing, cat.panel.isVisible, cat.hit != "none", !clickThrough else { return }
        (cat.dragging ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    func pet(_ cat: CatPanel, down: Bool, x: CGFloat) {
        let script = "cat.pet(\(down), \(Int(x)))"
        cat.js(script)
    }

    // MARK: Input

    func installMouseMonitors() {
        startPointerTracking()
        startMouseHIDProbe()
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] event in
            MainActor.assumeIsolated { self?.addDelta(event) }
        }
        NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
            MainActor.assumeIsolated { self?.addDelta(event) }
            return event
        }

        NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.routePointerScroll(event)
            }
        }
        NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel]
        ) { [weak self] event in

            MainActor.assumeIsolated {
                self?.routePointerScroll(event)
            }

            return event
        }

        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .leftMouseDown, let point = event.cgEvent?.location {
                    self?.systemStateMonitor.desktopClick(at: point)
                }
                let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
                self?.selectPointer(self?.pointerSource(event) ?? "mouse")
                self?.js("cat.mouseButton(\(down))")
                if down {
                    if self?.pointerDevice == "trackpad" {
                        self?.showMouseInput(
                            event.buttonNumber == 1 ? "PadRight" : "PadTap",
                            event.buttonNumber == 1 ? "辅助点按" : "点按"
                        )
                    } else {
                        self?.handleMouseButton(event.buttonNumber)
                    }
                }
            }
        }
    }

    func addDelta(_ event: NSEvent) {
        let source = pointerSource(event)

        statisticsPointerDistance(
            event,
            source: source
        )

        guard !screenshots.isCapturing else { return }
        selectPointer(source)
        pendingDelta.x += event.deltaX
        pendingDelta.y += event.deltaY
    }

    /// Only which key went down or up reaches the page; nothing typed is stored or logged.
    func handleKey(_ keyCode: Int, down: Bool) {
        if !down,
           keyCode == 96,
           specialHID == nil {
            dictationMonitor.voiceKeyChanged(
                source: 0,
                down: false
            )
        }
        if let code = KeyMap.code(keyCode),
           code == "CapsLock" ||
           (code.hasPrefix("F") && Int(code.dropFirst()) != nil) {
            if down { pulseSpecial(code) }
            return
        }
        keyEvents += 1
        // Caps lock sends no key-up; the page lets it spring back by itself.
        if keyCode != 57 { heldKeys[keyCode] = down ? Date() : nil }
        guard let code = KeyMap.code(keyCode) else { return }
        js("cat.key('\(code)',\(down))")
    }

    /// The tap never sees some key-ups: locking the screen (⌃⌘Q), a password field's secure input,
    /// or the tap being switched off for a moment. The key would then stay down on the page and its
    /// label hang over the keyboard until pressed again. So a key held for a while is checked
    /// against the keyboard itself, and let go if it is not actually down.
    func releaseLostKeys() {
        syncCharacterModifiers(
            CGEventSource.flagsState(.combinedSessionState)
        )
        let now = Date()
        for (keyCode, since) in heldKeys where now.timeIntervalSince(since) > 0.4 {
            if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(keyCode)) { continue }
            heldModifiers.remove(keyCode)
            handleKey(keyCode, down: false)
        }
    }

    /// A listen-only tap can be created without Input Monitoring and then never fire,
    /// so the permission itself decides whether the keyboard counts as working.
    func startKeyboardTap() {
        if CGPreflightListenEventAccess(), createTap() {
            keyboardAllowed = true
            return
        }
        keyboardAllowed = false
        CGRequestListenEventAccess()
        updateStatusTitle()
        // Give the system prompt a moment; if access is still missing, say what to do.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.keyboardAllowed else { return }
            self.explainPermission()
        }
        tapRetry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, CGPreflightListenEventAccess(), self.createTap() else { return }
                self.keyboardAllowed = true
                self.updateStatusTitle()
                timer.invalidate()
                self.reportStatus()
            }
        }
    }

    func explainPermission() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "DeskCat 需要「输入监控」权限才能跟着你敲键盘"
        alert.informativeText = "请在「系统设置 › 隐私与安全性 › 输入监控」里打开 DeskCat。"
            + "如果列表里已有 DeskCat 但打开后仍没反应，先用「−」删掉它，再重新打开 DeskCat 授权。"
            + "DeskCat 只用按键位置驱动动画，不记录你输入的内容。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn { openPrivacy() }
    }

    func updateStatusTitle() {
        statusItem?.button?.title = keyboardAllowed ? "🐈‍⬛" : "🐈‍⬛⚠️"
    }

    /// Troubleshooting line in ~/Library/Application Support/DeskCat/status.txt:
    /// keyboard permission and how many animation frames the page drew in the last second.
    func reportStatus() {
        main.js("cat.state.ticks = 0; 1")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.main.webView.evaluateJavaScript("cat.state.ticks") { result, _ in
                let fps = (result as? NSNumber).map { "\($0.intValue)" } ?? "?"
                let access = CGPreflightListenEventAccess() ? "granted" : "missing"
                let line = "\(Date()) keyboard=\(self.keyboardAllowed ? "active" : "waiting for permission") "
                    + "inputMonitoring=\(access) keyEvents=\(self.keyEvents) fps=\(fps)\n"
                try? line.write(to: self.supportFile("status.txt"), atomically: true, encoding: .utf8)
            }
        }
    }

    func createTap() -> Bool {
        guard eventTap == nil else { return true }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue) | (1 << NSEvent.EventType.systemDefined.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(mask), callback: keyTapCallback, userInfo: refcon)
        else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        startSpecialHID()
        installCaptureShortcutFilter()
        return true
    }

    // Keep the original input monitor listen-only. A separate tail tap consumes
    // just the enabled Fn+F3 shortcut after statistics/animation have observed it.
    // If active interception is unavailable, normal keyboard monitoring remains usable.
    func installCaptureShortcutFilter() {
        guard captureShortcutFilterTap == nil else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: captureShortcutFilterCallback, userInfo: refcon) else {
            log("DeskCat capture: shortcut suppression unavailable; Accessibility permission may be required")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        captureShortcutFilterTap = tap
    }

    func characterModifierScript(
        _ flags: CGEventFlags
    ) -> String {
        let shift = flags.contains(.maskShift)
        let caps = flags.contains(.maskAlphaShift)

        let chinese = DeskCatFeatures.enabled(.characterPresentation) && DeskCatCharacterMode.isChinese()

        let shortcut =
            flags.contains(.maskCommand) ||
            flags.contains(.maskControl) ||
            flags.contains(.maskAlternate)

        return "cat.characterModifiers(\(shift),\(caps),\(chinese),\(shortcut))"
    }

    func syncCharacterModifiers(
        _ flags: CGEventFlags
    ) {
        capsLockMonitor.sync(flags)
        let script = characterModifierScript(flags)

        guard lastCharacterModifierState != script else {
            return
        }

        lastCharacterModifierState = script
        js(script)
    }

    func handleFlags(_ keyCode: Int, _ flags: CGEventFlags) {
        syncCharacterModifiers(flags)
        if keyCode == 57 {
            handleKey(keyCode, down: true)
            return
        }
        let flag: CGEventFlags
        switch keyCode {
        case 56, 60: flag = .maskShift
        case 59, 62: flag = .maskControl
        case 58, 61: flag = .maskAlternate
        case 54, 55: flag = .maskCommand
        case 63: flag = .maskSecondaryFn
        default: return
        }
        // flagsChanged names the key that toggled; with its family flag cleared it was released.
        let isDown = flags.contains(flag) && !heldModifiers.contains(keyCode)
        if isDown { heldModifiers.insert(keyCode) } else { heldModifiers.remove(keyCode) }
        handleKey(keyCode, down: isDown)
    }
}

// Only consume the physical F3 down/repeat/up sequence when Fn+F3 is enabled.
private let captureShortcutFilterCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
    let consume = MainActor.assumeIsolated { () -> Bool in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            app.captureShortcutF3Consumed = false
            if let tap = app.captureShortcutFilterTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != NintendoGameKeyboard.marker,
              event.getIntegerValueField(.keyboardEventKeycode) == 99 else { return false }
        if type == .keyUp {
            let wasConsumed = app.captureShortcutF3Consumed
            app.captureShortcutF3Consumed = false
            return wasConsumed
        }
        guard type == .keyDown else { return false }
        if app.captureShortcutF3Consumed { return true }
        guard DeskCatFeatures.enabled(.captureCards), app.screenshots.shortcutEnabled,
              event.flags.contains(.maskSecondaryFn) || app.heldModifiers.contains(63) else { return false }
        app.captureShortcutF3Consumed = true
        // The passive/HID path normally invokes this already; shortcut() deduplicates.
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { app.screenshots.shortcut() }
        return true
    }
    return consume ? nil : Unmanaged.passUnretained(event)
}

private let keyTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        // Don't count or animate our own generated game keyboard events again.
        if event.getIntegerValueField(.eventSourceUserData) == NintendoGameKeyboard.marker { return }
        if type.rawValue == UInt32(NSEvent.EventType.systemDefined.rawValue) {
            if let native = NSEvent(cgEvent: event) {
                app.handleSystemKey(native)
            }
            return
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = app.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            if keyCode == 53 { app.screenshots.cancelSelection() }
            app.statisticsKeyDown(keyCode, event: event)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { app.handleCGKeyDown(keyCode, flags: event.flags)
            app.handleLogiShortcut(
                keyCode,
                flags: event.flags,
                pid: Int32(truncatingIfNeeded:
                    event.getIntegerValueField(.eventSourceUnixProcessID))
            ) }
        case .keyUp:
            app.handleKey(keyCode, down: false)
        case .flagsChanged:
            let previouslyHeld =
                app.heldModifiers.contains(keyCode)

            app.handleFlags(keyCode, event.flags)

            if !previouslyHeld &&
               app.heldModifiers.contains(keyCode) {
                app.statisticsModifier(keyCode)
            }
        default:
            break
        }
    }
    return Unmanaged.passUnretained(event)
}


// Apple HID special-key support.

private let specialUsages: [UInt32: String] = [
    // Keyboard / Keypad
    0x00070039: "CapsLock",
    0x00070090: "CapsLock",
    0x00070091: "CapsLock",
    0x0007003A: "F1",
    0x0007003B: "F2",
    0x0007003C: "F3",
    0x0007003D: "F4",
    0x0007003E: "F5",
    0x0007003F: "F6",
    0x00070040: "F7",
    0x00070041: "F8",
    0x00070042: "F9",
    0x00070043: "F10",
    0x00070044: "F11",
    0x00070045: "F12",

    // Consumer controls
    0x000C019E: "ScreenLock",
    0x000C0070: "F1",
    0x000C006F: "F2",
    0x000C029F: "F3",
    0x000C0221: "F4",
    0x000C00CF: "F5",
    0x000C00B6: "F7",
    0x000C00B4: "F7",
    0x000C00CD: "F8",
    0x000C00B5: "F9",
    0x000C00B3: "F9",
    0x000C00E2: "F10",
    0x000C00EA: "F11",
    0x000C00E9: "F12",

    // Generic Desktop
    0x0001009B: "F6",

    // Apple Vendor Keyboard
    0xFF010010: "F3",
    0xFF010001: "F4",
    0xFF010004: "F4",
    0xFF010020: "F2",
    0xFF010021: "F1",
    0xFF010030: "CapsLock",

    // Apple Vendor Top Case
    0xFF000004: "F2",
    0xFF000005: "F1"
]

private let specialHIDCallback: IOHIDValueCallback = {
    context, result, _, value in

    guard result == kIOReturnSuccess,
          let context = context else { return }

    let element = IOHIDValueGetElement(value)
    let page = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)

    if page == 0x0C || page >= 0xFF00 ||
       (page == 0x07 && (usage == 0x39 ||
       (0x3A...0x45).contains(usage))) {
        specialDiagnostic(
            String(format: "HID page=0x%04X usage=0x%04X", page, usage)
            + " active=\(IOHIDValueGetIntegerValue(value) != 0)"
        )
    }

    let usageID = (page << 16) | usage

    guard let code = specialUsages[usageID] else {
        return
    }

    let down = IOHIDValueGetIntegerValue(value) != 0

    let app = Unmanaged<AppDelegate>
        .fromOpaque(context).takeUnretainedValue()

    MainActor.assumeIsolated {
        // Standard physical Caps Lock key.
        // Handle real press and release instead of
        // treating every report as a short pulse.
        if code == "CapsLock" &&
           page == 0x07 &&
           usage == 0x39 {

            app.capsLockMonitor.hidChanged(
                down: down
            )

            return
        }

        if code == "F5" {
            if down, app.heldModifiers.contains(63) || CGEventSource.keyState(.combinedSessionState, key: 63) {
                app.pulseSpecial("F5", fnOverride: true)
                return
            }
            // Bypass pulseSpecial entirely.
            // Standard HID F5 is the confirmed hardware
            // report on this Magic Keyboard.
            app.dictationMonitor.voiceKeyChanged(
                source: usageID,
                down: down
            )

            return
        }

        if down {
            app.pulseSpecial(code)
        }
    }
}

extension AppDelegate {
    func startSpecialHID() {
        guard specialHID == nil else { return }
        specialDiagnostic("HID initialization started")

        let manager = IOHIDManagerCreate(
            kCFAllocatorDefault, IOOptionBits(0)
        )

        let devices: [[String: Int]] = [
            ["VendorID": 0x004C, "ProductID": 0x029C],
            ["DeviceUsagePage": 1, "DeviceUsage": 6],
            ["DeviceUsagePage": 1, "DeviceUsage": 0x80],
            ["DeviceUsagePage": 12, "DeviceUsage": 1],
            ["DeviceUsagePage": 0xFF00],
            ["DeviceUsagePage": 0xFF01]
        ]

        IOHIDManagerSetDeviceMatchingMultiple(
            manager, devices as CFArray
        )

        let elements: [[String: Int]] = specialUsages.keys.map {
            ["UsagePage": Int($0 >> 16),
             "Usage": Int($0 & 0xFFFF)]
        }

        if ProcessInfo.processInfo.environment["DESKCAT_SPECIAL_DEBUG"] != "1" {
            IOHIDManagerSetInputValueMatchingMultiple(
                manager, elements as CFArray
            )
        }

        IOHIDManagerRegisterInputValueCallback(
            manager, specialHIDCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )

        IOHIDManagerScheduleWithRunLoop(
            manager, CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )

        let result = IOHIDManagerOpen(manager, IOOptionBits(0))
        specialDiagnostic("IOHIDManagerOpen result: \(result)")

        guard result == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(
                manager, CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )
            NSLog("DeskCat special HID failed: %d", result)
            return
        }

        specialHID = manager
        NSLog("DeskCat special HID enabled")
        specialDiagnostic("HID enabled")

        if ProcessInfo.processInfo.environment["DESKCAT_SPECIAL_DEBUG"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                [weak self] in
                specialDiagnostic("Testing F8 animation and SF Symbol")
                self?.pulseSpecial("F8")
            }
        }
    }

    func pulseSpecial(_ code: String, fnOverride: Bool? = nil) {
        // Both HID and CG callbacks can report the same physical F3.
        if code == "F3", fnOverride ?? (heldModifiers.contains(63) || CGEventSource.keyState(.combinedSessionState, key: 63)) {
            screenshots.shortcut()
        }

        if code == "CapsLock" &&
           capsLockMonitor.suppressFallback {
            return
        }

        if code == "F5", fnOverride != true {
            if specialHID == nil {
                dictationMonitor.voiceKeyChanged(
                    source: 0,
                    down: true
                )
            }

            return
        }

        let presentation = functionKeyPresentation(code, fnOverride: fnOverride)
        let systemKey = presentation != "null" && (code == "ScreenLock" || (code.hasPrefix("F") && Int(code.dropFirst()) != nil))
        if systemKey, ["F1", "F2", "F10", "F11", "F12"].contains(code) {
            adjustmentMonitor.request(code)
        }
        specialDiagnostic("Animation dispatch: \(code)")

        let now = ProcessInfo.processInfo.systemUptime

        if let last = specialTimes[code],
           now - last < 0.10 {
            return
        }

        specialTimes[code] = now

        statisticsSpecial(code)

        if systemKey, !["F1", "F2", "F10", "F11", "F12"].contains(code) {
            systemFunctionFeedback(code)
        }
        keyEvents += 1

        js("cat.key('\(code)',true,\(systemKey || !DeskCatFeatures.enabled(.keyboardAdvanced) ? "null" : presentation),\(systemKey))")

        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.16
        ) { [weak self] in
            guard let self,
                  self.specialTimes[code] == now else {
                return
            }

            if code == "CapsLock" &&
               self.capsLockMonitor.held {
                return
            }

            self.js("cat.key('\(code)',false)")
        }
    }

    func handleSystemKey(_ event: NSEvent) {
        guard event.type == .systemDefined,
              event.subtype.rawValue == 8 else { return }

        let data = event.data1
        let key = (data >> 16) & 0xFFFF
        let state = (data >> 8) & 0xFF

        guard state == 0x0A else { return }

        let mapping: [Int: String] = [
            3: "F1",
            2: "F2",
            4: "CapsLock",
            18: "F7",
            20: "F7",
            16: "F8",
            17: "F9",
            19: "F9",
            7: "F10",
            1: "F11",
            0: "F12"
        ]

        if let code = mapping[key] {
            // Repeated system key events extend live sampling without
            // counting a second physical key press or creating popups.
            if (data & 1) != 0 {
                if ["F1", "F2", "F11", "F12"].contains(code) {
                    adjustmentMonitor.request(code)
                }
                return
            }
            pulseSpecial(code)
        }
    }
}


// Native Apple SF Symbols for the Magic Keyboard.
extension AppDelegate {
    func functionKeyPresentation(_ code: String, fnOverride: Bool? = nil) -> String {
        let fnDown = fnOverride ?? (
            heldModifiers.contains(63) ||
            CGEventSource.keyState(.combinedSessionState, key: 63)
        )

        guard !fnDown || code == "ScreenLock" else { return "null" }

        let symbols: [String: (String, String)] = [
            "ScreenLock": ("lock", "锁定屏幕"),
            "MouseForward": ("arrow.right", "前进"),
            "MouseBack": ("arrow.left", "后退"),
            "MouseThumb": ("hand.point.up.left", "拇指"),
            "MouseTop": ("button.programmable", "顶部"),
            "ScrollUp": ("arrowtriangle.up.fill", "上滚"),
            "ScrollDown": ("arrowtriangle.down.fill", "下滚"),
            "ScrollLeft": ("arrowtriangle.left.fill", "左滚"),
            "ScrollRight": ("arrowtriangle.right.fill", "右滚"),
            "PadTap": ("hand.tap", "点按"),
            "PadRight": ("hand.tap", "辅助点按"),
            "PadScrollUp": ("arrow.up", "↑"),
            "PadScrollDown": ("arrow.down", "↓"),
            "PadScrollLeft": ("arrow.left", "←"),
            "PadScrollRight": ("arrow.right", "→"),
            "PadVertical": ("arrow.up.and.down", "纵向滚动"),
            "PadHorizontal": ("arrow.left.and.right", "横向滚动"),
            "PadZoomIn": ("plus.magnifyingglass", "放大"),
            "PadZoomOut": ("minus.magnifyingglass", "缩小"),
            "PadRotateCW": ("arrow.clockwise", "顺时针旋转"),
            "PadRotateCCW": ("arrow.counterclockwise", "逆时针旋转"),
            "PadSwipeLeft": ("arrow.left", "左滑"),
            "PadSwipeRight": ("arrow.right", "右滑"),
            "PadSwipeUp": ("arrow.up", "上滑"),
            "PadSwipeDown": ("arrow.down", "下滑"),
            "PadSmartZoom": ("magnifyingglass", "智能缩放"),
            "F1": ("sun.min", "调低亮度"),
            "F2": ("sun.max", "调高亮度"),
            "F3": ("rectangle.3.group", "调度中心"),
            "F4": ("magnifyingglass", "聚焦"),
            "CapsLockState": ("capslock", "⇪"),
            "F5": ("mic", "听写"),
            "F6": ("moon", "勿扰模式"),
            "F7": ("backward", "上一首"),
            "F8": ("playpause", "播放/暂停"),
            "F9": ("forward", "下一首"),
            "F10": ("speaker", "静音"),
            "F11": ("speaker.wave.1", "调低音量"),
            "F12": ("speaker.wave.3", "调高音量")
        ]

        guard let spec = symbols[code] else {
            return "null"
        }

        if let cached = functionSymbolCache[code] {
            return cached
        }

        var payload = ["fallback": spec.1]

        if let original = NSImage(
            systemSymbolName: spec.0,
            accessibilityDescription: spec.1
        ) {
            let config = NSImage.SymbolConfiguration(
                pointSize: 64,
                weight: .regular
            )
            let image = original.withSymbolConfiguration(config)
                ?? original

            let rendered = NSImage(
                size: NSSize(width: 96, height: 96),
                flipped: false
            ) { rect in
                let scale = min(
                    80 / max(image.size.width, 1),
                    80 / max(image.size.height, 1)
                )
                let w = image.size.width * scale
                let h = image.size.height * scale
                image.draw(in: NSRect(
                    x: rect.midX - w / 2,
                    y: rect.midY - h / 2,
                    width: w,
                    height: h
                ))
                return true
            }

            if let tiff = rendered.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(
                   using: .png, properties: [:]
               ) {
                payload["image"] = "data:image/png;base64,"
                    + png.base64EncodedString()
            }
        }

        guard let data = try? JSONSerialization.data(
            withJSONObject: payload
        ), let json = String(data: data, encoding: .utf8) else {
            return "null"
        }

        functionSymbolCache[code] = json
        return json
    }
}


private func specialDiagnostic(_ message: String) {
    guard ProcessInfo.processInfo.environment[
        "DESKCAT_SPECIAL_DEBUG"
    ] == "1" else { return }

    FileHandle.standardError.write(
        Data(("[DeskCat Debug] " + message + "\n").utf8)
    )
}


// Reconstruct modifiers carried by software-generated shortcuts.
extension AppDelegate {
    func handleCGKeyDown(_ keyCode: Int, flags: CGEventFlags) {
        syncCharacterModifiers(flags)
        systemStateMonitor.shortcut(keyCode, flags: flags)
        // Observe asynchronously without delaying the input event.
        if keyCode == 9 &&
           flags.contains(.maskCommand) {
            DispatchQueue.main.async { [weak self] in
                self?.clipboardHUD.observeCG(keyCode, flags: flags)
            }
        }

        let families: [(CGEventFlags, [Int], String)] = [
            (.maskCommand, [55, 54], "MetaLeft"),
            (.maskAlternate, [58, 61], "AltLeft"),
            (.maskControl, [59, 62], "ControlLeft"),
            (.maskShift, [56, 60], "ShiftLeft"),
            (.maskSecondaryFn, [63], "Fn")
        ]

        guard let code = KeyMap.code(keyCode) else {
            handleKey(keyCode, down: true)
            return
        }

        if families.contains(where: { $0.1.contains(keyCode) }) {
            handleKey(keyCode, down: true)
            return
        }

        // A mouse macro may attach flags without separate modifier events.
        for (flag, keys, _) in families {
            guard flags.contains(flag) else { continue }

            // macOS arrow keys carry the secondary-Fn flag
            // even when the physical Fn key is not pressed.
            // Never synthesize Fn for these navigation keys.
            if flag == .maskSecondaryFn &&
               (123...126).contains(keyCode) {
                continue
            }

            let physicallyHeld = keys.contains {
                heldModifiers.contains($0)
            }

            if !physicallyHeld {
                pulseShortcutModifier(keys[0])
            }
        }

        let fnDown = flags.contains(.maskSecondaryFn)
            || heldModifiers.contains(63)

        if code.hasPrefix("F"),
           let number = Int(code.dropFirst()),
           (1...12).contains(number) {
            specialDiagnostic(
                "CG function key: \(code), Fn=\(fnDown)"
            )
            pulseSpecial(code, fnOverride: fnDown)
        } else {
            handleKey(keyCode, down: true)
        }
    }

    func pulseShortcutModifier(_ keyCode: Int) {
        guard let code = KeyMap.code(keyCode) else { return }

        let token = UUID()
        let alreadyActive = shortcutModifierTokens[keyCode] != nil

        shortcutModifierTokens[keyCode] = token

        if !alreadyActive {
            js("cat.key('\(code)',true)")
            specialDiagnostic("Shortcut modifier: \(code)")
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            [weak self] in

            guard let self,
                  self.shortcutModifierTokens[keyCode] == token
            else { return }

            self.shortcutModifierTokens.removeValue(forKey: keyCode)

            // Do not release a modifier the user is physically holding.
            guard !self.heldModifiers.contains(keyCode) else {
                return
            }

            self.js("cat.key('\(code)',false)")
        }
    }
}


// Mouse button and Logitech shortcut visualization.

extension AppDelegate {
    func showMouseInput(_ kind: String, _ label: String) {
        statisticsPopup(kind)
        guard !screenshots.isCapturing else { return }
        guard kind.hasPrefix("Pad") ? DeskCatFeatures.enabled(.trackpad) : DeskCatFeatures.enabled(.mouseAdvanced) else { return }
        selectPointer(kind.hasPrefix("Pad") ? "trackpad" : "mouse")
        let now = ProcessInfo.processInfo.systemUptime

        if let last = mousePopupTimes[kind],
           now - last < 0.15 { return }

        mousePopupTimes[kind] = now

        let symbol = functionKeyPresentation(
            kind, fnOverride: false
        )

        guard let data = try? JSONSerialization.data(
            withJSONObject: [kind, label]
        ), let json = String(data: data, encoding: .utf8)
        else { return }

        js("cat.mousePopup(...\(json),\(symbol))")
        specialDiagnostic("Mouse popup: \(kind)")
    }

    func handleMouseButton(_ number: Int) {
        specialDiagnostic("Mouse button: \(number)")

        switch number {
        case 0: showMouseInput("MouseLeft", "左键")
        case 1: showMouseInput("MouseRight", "右键")
        case 2: showMouseInput("MouseMiddle", "中键")
        case 3: showMouseInput("MouseBack", "后退")
        case 4: showMouseInput("MouseForward", "前进")
        default:
            showMouseInput("Mouse\(number)", "鼠标 \(number)")
        }
    }

    func handleMouseScroll(x: CGFloat, y: CGFloat) {
        if abs(x) > 0.1 {
            showMouseInput(
                x > 0 ? "ScrollLeft" : "ScrollRight",
                x > 0 ? "左滚" : "右滚"
            )
        }

        if abs(y) > 0.1 {
            showMouseInput(
                y > 0 ? "ScrollUp" : "ScrollDown",
                y > 0 ? "上滚" : "下滚"
            )
        }
    }

    func handleLogiShortcut(
        _ keyCode: Int,
        flags: CGEventFlags,
        pid: Int32
    ) {
        guard DeskCatFeatures.enabled(.mouseAdvanced), [8, 9, 25, 36, 120].contains(keyCode)
        else { return }

        let modifiers = flags.intersection([
            .maskCommand,
            .maskControl,
            .maskAlternate,
            .maskShift
        ])

        let process = NSRunningApplication(
            processIdentifier: pid
        )

        let source = [
            process?.localizedName ?? "",
            process?.bundleIdentifier ?? ""
        ].joined(separator: " ").lowercased()

        specialDiagnostic(
            "Shortcut candidate: key=\(keyCode), " +
            "flags=\(modifiers.rawValue), " +
            "pid=\(pid), source=\(source)"
        )

        // Never classify ordinary keyboard input as a mouse button.
        guard source.contains("logitech") ||
              source.contains("logioptions") ||
              source.contains("logi options") ||
              source.contains("com.logi.") ||
              source.contains("logi_")
        else { return }

        if keyCode == 8 && modifiers == .maskCommand {
            showMouseInput("MouseForward", "前进")
        } else if keyCode == 9 && modifiers == .maskCommand {
            showMouseInput("MouseBack", "后退")
        } else if keyCode == 36 && modifiers.isEmpty {
            showMouseInput("MouseMiddle", "中键")
        } else if keyCode == 120 && modifiers.isEmpty {
            showMouseInput("MouseThumb", "拇指")
        } else if keyCode == 25 &&
            modifiers == [.maskCommand, .maskControl, .maskAlternate] {
            showMouseInput("MouseTop", "顶部")
        }
    }

    func startMouseHIDProbe() {
        guard ProcessInfo.processInfo.environment[
            "DESKCAT_SPECIAL_DEBUG"
        ] == "1", mouseHIDProbe == nil else { return }

        let manager = IOHIDManagerCreate(
            kCFAllocatorDefault, IOOptionBits(0)
        )

        IOHIDManagerSetDeviceMatching(
            manager, ["VendorID": 0x046D] as CFDictionary
        )

        IOHIDManagerRegisterInputValueCallback(
            manager, { _, result, _, value in

                guard result == kIOReturnSuccess else { return }

                let element = IOHIDValueGetElement(value)
                let page = IOHIDElementGetUsagePage(element)
                let usage = IOHIDElementGetUsage(element)

                guard page == 9 || page == 12 ||
                      page >= 0xFF00 ||
                      (page == 1 && usage == 0x38)
                else { return }

                guard IOHIDValueGetLength(value) <=
                    MemoryLayout<Int>.size else { return }

                let v = IOHIDValueGetIntegerValue(value)

                specialDiagnostic(
                    String(
                        format: "Logi HID page=0x%04X usage=0x%04X",
                        page, usage
                    ) + " value=\(v)"
                )
            }, nil
        )

        IOHIDManagerScheduleWithRunLoop(
            manager, CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )

        let result = IOHIDManagerOpen(manager, IOOptionBits(0))

        specialDiagnostic("Logi HID open: \(result)")

        if result == kIOReturnSuccess {
            mouseHIDProbe = manager
        } else {
            IOHIDManagerUnscheduleFromRunLoop(
                manager, CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )
        }
    }
}


// Magic Trackpad + MX Master 3S device routing.
extension AppDelegate {
    func selectPointer(_ source: String) {
        guard !screenshots.isCapturing else { return }
        guard source != "trackpad" || DeskCatFeatures.enabled(.trackpad) else { return }
        guard source != pointerDevice else { return }
        pointerDevice = source
        js("cat.pointerDevice('\(source)')")
        specialDiagnostic("Pointer device: \(source)")
    }

    func pointerSource(_ event: NSEvent) -> String {
        let t = ProcessInfo.processInfo.systemUptime

        if rawPadLibrary != nil && rawPadLastCount >= 2 {
            return "trackpad"
        }

        if t - pointerMouseAt < 0.12 &&
           pointerMouseAt >= rawPadMotionAt {
            return "mouse"
        }

        if event.subtype == .touch {
            return "trackpad"
        }

        if rawPadLastCount > 0 &&
           t - rawPadMotionAt < 0.15 {
            return "trackpad"
        }

        if t - pointerMouseAt < 0.12 {
            return "mouse"
        }

        return pointerDevice
    }

    func startPointerTracking() {
        startRawTrackpad()
        guard pointerManagers.isEmpty else { return }

        for isPad in [false, true] {
            let manager = IOHIDManagerCreate(
                kCFAllocatorDefault, IOOptionBits(0)
            )

            let device = [
                "VendorID": isPad ? 0x004C : 0x046D,
                "ProductID": isPad ? 0x0265 : 0xB034
            ]

            IOHIDManagerSetDeviceMatching(
                manager, device as CFDictionary
            )

            let elements: [[String: Int]] = [
                ["UsagePage": 1, "Usage": 0x30],
                ["UsagePage": 1, "Usage": 0x31],
                ["UsagePage": 1, "Usage": 0x38],
                ["UsagePage": 9],
                ["UsagePage": 12, "Usage": 0x0238]
            ]

            IOHIDManagerSetInputValueMatchingMultiple(
                manager, elements as CFArray
            )

            let callback: IOHIDValueCallback = isPad
                ? padInputCallback : mouseInputCallback

            IOHIDManagerRegisterInputValueCallback(
                manager, callback,
                Unmanaged.passUnretained(self).toOpaque()
            )

            IOHIDManagerScheduleWithRunLoop(
                manager, CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue
            )

            let result = IOHIDManagerOpen(manager, IOOptionBits(0))
            specialDiagnostic(
                "Pointer HID \(isPad ? "trackpad" : "mouse"): \(result)"
            )

            if result == kIOReturnSuccess {
                pointerManagers.append(manager)
            } else {
                IOHIDManagerUnscheduleFromRunLoop(
                    manager, CFRunLoopGetMain(),
                    CFRunLoopMode.commonModes.rawValue
                )
            }
        }

        let gestures: NSEvent.EventTypeMask = [
            .magnify, .rotate, .swipe, .smartMagnify
        ]

        if let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: gestures,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handlePadGesture(event)
                }
            }
        ) {
            pointerGestureMonitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: gestures,
            handler: { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handlePadGesture(event)
                }
                return event
            }
        ) {
            pointerGestureMonitors.append(monitor)
        }
    }

    func routePointerScroll(_ event: NSEvent) {
        // Inertial scrolling does not mean the fingers are still touching.
        guard event.momentumPhase.isEmpty else { return }

        let x = event.scrollingDeltaX
        let y = event.scrollingDeltaY

        guard abs(x) + abs(y) > 0.01 else { return }

        let t = ProcessInfo.processInfo.systemUptime

        let isPad: Bool

        let mouseWheelRecent =
            t - pointerMouseWheelAt < 0.15

        if rawPadLibrary != nil {

            if rawPadLastCount >= 2 {
                // Physical contact owns the gesture session.
                // Never switch to mouse during this session.
                isPad = true

                // Pending, pinch, rotate and swipe must not
                // be dispatched as ordinary scroll events.
                guard rawPadLastCount == 2,
                      rawPadMode == "scroll"
                else { return }

            } else if mouseWheelRecent {
                isPad = false

            } else if rawPadLastCount > 0 ||
                      t - rawPadContactEndedAt < 0.18 {
                // Ignore residual scroll events after release.
                return

            } else {
                isPad = false
            }

        } else if mouseWheelRecent {
            isPad = false

        } else {
            isPad = t - pointerPadWheelAt < 0.10
        }

        let route = isPad ? "trackpad" : "mouse"

        statisticsScrollDistance(
            event,
            source: route
        )

        if route != rawPadLastScrollRoute {
            rawPadLastScrollRoute = route
            specialDiagnostic(
                "Raw scroll route: \(route), " +
                "fingers=\(rawPadLastCount), " +
                "mode=\(rawPadMode), " +
                "mouseWheel=\(mouseWheelRecent)"
            )
        }

        selectPointer(isPad ? "trackpad" : "mouse")

        if isPad {
            // Do not overwrite advanced gesture popups.
            if rawPadLibrary != nil {
                guard rawPadLastCount == 2,
                      rawPadMode == "scroll"
                else { return }
            }

            guard rawPadLastCount < 3,
                  t >= rawPadGestureUntil else { return }

            pendingDelta.x += x * 0.4
            pendingDelta.y += -y * 0.4

            if abs(x) > abs(y) {
                showMouseInput(
                    x > 0 ? "PadScrollLeft" : "PadScrollRight",
                    x > 0 ? "←" : "→"
                )
            } else {
                showMouseInput(
                    y > 0 ? "PadScrollUp" : "PadScrollDown",
                    y > 0 ? "↑" : "↓"
                )
            }
        } else {
            pendingDelta.y += -y * 0.4
            if abs(x) > abs(y) {
                handleMouseScroll(x: x, y: 0)
            } else {
                handleMouseScroll(x: 0, y: y)
            }
        }
    }

    func handlePadGesture(_ event: NSEvent) {
        guard DeskCatFeatures.enabled(.trackpad), rawPadLibrary == nil else { return }
        selectPointer("trackpad")

        switch event.type {
        case .magnify:
            guard abs(event.magnification) > 0.001 else { return }
            let zoomIn = event.magnification > 0
            pendingDelta.x += event.magnification * 80

            showMouseInput(
                zoomIn ? "PadZoomIn" : "PadZoomOut",
                zoomIn ? "放大" : "缩小"
            )

        case .rotate:
            guard abs(event.rotation) > 0.05 else { return }
            let ccw = event.rotation > 0
            pendingDelta.x += CGFloat(event.rotation) * 0.8

            showMouseInput(
                ccw ? "PadRotateCCW" : "PadRotateCW",
                "旋转"
            )

        case .swipe:
            if abs(event.deltaX) > abs(event.deltaY) {
                let left = event.deltaX > 0
                pendingDelta.x += event.deltaX * 25
                showMouseInput(
                    left ? "PadSwipeLeft" : "PadSwipeRight",
                    left ? "左滑" : "右滑"
                )
            } else {
                let up = event.deltaY > 0
                pendingDelta.y += event.deltaY * 25
                showMouseInput(
                    up ? "PadSwipeUp" : "PadSwipeDown",
                    up ? "上滑" : "下滑"
                )
            }

        case .smartMagnify:
            showMouseInput("PadSmartZoom", "智能缩放")

        default:
            break
        }

        specialDiagnostic("Trackpad gesture: \(event.type.rawValue)")
    }
}

private func recordPointerHID(
    _ context: UnsafeMutableRawPointer?,
    _ result: IOReturn,
    _ value: IOHIDValue,
    _ isPad: Bool
) {
    guard result == kIOReturnSuccess,
          let context = context,
          IOHIDValueGetLength(value) <= MemoryLayout<Int>.size
    else { return }

    let integerValue = IOHIDValueGetIntegerValue(value)

    let element = IOHIDValueGetElement(value)
    let page = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)

    let wheel = (page == 1 && usage == 0x38) ||
                (page == 12 && usage == 0x0238)

    let app = Unmanaged<AppDelegate>
        .fromOpaque(context).takeUnretainedValue()

    MainActor.assumeIsolated {
        let t = ProcessInfo.processInfo.systemUptime
        let hidDevice: IOHIDDevice? = IOHIDElementGetDevice(element)
        if !isPad, page == 1, (usage == 0x30 || usage == 0x31),
           IOHIDElementIsRelative(element), let device = hidDevice {
            let service = IOHIDDeviceGetService(device)
            if service != 0 {
                app.physicalMotion.mouse(device: service, report: IOHIDElementGetReportID(element),
                    stamp: IOHIDValueGetTimeStamp(value), axis: usage, value: Double(integerValue),
                    recording: app.statusReports && !app.privacy && DeskCatFeatures.enabled(.pointerDistance))
            }
        }
        guard integerValue != 0 else { return }
        if isPad {
            app.pointerPadAt = t
            if wheel { app.pointerPadWheelAt = t }
        } else {
            app.pointerMouseAt = t
            if page == 1, (usage == 0x30 || usage == 0x31), IOHIDElementIsRelative(element) {
                app.selectPointer("mouse")
            }
            if wheel { app.pointerMouseWheelAt = t }
        }
    }
}

private let padInputCallback: IOHIDValueCallback = {
    context, result, _, value in
    recordPointerHID(context, result, value, true)
}

private let mouseInputCallback: IOHIDValueCallback = {
    context, result, _, value in
    recordPointerHID(context, result, value, false)
}


// MARK: - Raw multitouch gesture recognition

private typealias RawMTCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutableRawPointer?,
    Int32, Double, Int32
) -> Int32

private typealias RawMTCreateList = @convention(c) ()
    -> UnsafeMutableRawPointer?

private typealias RawMTRegister = @convention(c) (
    UnsafeMutableRawPointer, RawMTCallback
) -> Void

private typealias RawMTStart = @convention(c) (
    UnsafeMutableRawPointer, Int32
) -> Void

private weak var rawPadOwner: AppDelegate?
private var rawPadLibrary: UnsafeMutableRawPointer?
private var rawPadDevices: CFArray?
private var rawPadAnchor: [Int32: CGPoint] = [:]
private var rawPadLastCount = 0
private var rawPadContactEndedAt: TimeInterval = -100
private var rawPadMode = "pending"
private var rawPadMotionAt: TimeInterval = -100
private var rawPadPrevious: [Int32: CGPoint] = [:]
private var rawPadLastScrollRoute = ""
private var rawPadGestureUntil: TimeInterval = -100

private let rawPadCallback: RawMTCallback = {
    _, data, count, timestamp, frameNumber in

    guard count >= 0, count <= 16, count == 0 || data != nil else { return 0 }

    var points: [Int32: CGPoint] = [:]

    if let data = data {
        for i in 0..<Int(count) {
            let base = data.advanced(by: i * 96)

            let id = base.load(
                fromByteOffset: 16, as: Int32.self
            )

            let state = base.load(
                fromByteOffset: 20, as: Int32.self
            )

            let x = base.load(
                fromByteOffset: 32, as: Float.self
            )

            let y = base.load(
                fromByteOffset: 36, as: Float.self
            )

            guard x.isFinite, y.isFinite,
                  (0...1).contains(x),
                  (0...1).contains(y)
            else { return 0 }

            guard state == 3 || state == 4 else {
                continue
            }

            points[id] = CGPoint(
                x: CGFloat(x), y: CGFloat(y)
            )
        }
    }

    let frame = points

    DispatchQueue.main.async {
        rawPadOwner?.handleRawTrackpad(frame, timestamp: timestamp, frame: frameNumber)
    }

    return 0
}

extension AppDelegate {
    func startRawTrackpad() {
        guard rawPadLibrary == nil else { return }

        guard ProcessInfo.processInfo.environment[
            "DESKCAT_DISABLE_RAW_PAD"
        ] != "1" else { return }

        let path = "/System/Library/PrivateFrameworks/" +
            "MultitouchSupport.framework/MultitouchSupport"

        guard let lib = dlopen(path, RTLD_NOW) else {
            specialDiagnostic("Raw trackpad unavailable")
            return
        }

        guard let create = dlsym(lib, "MTDeviceCreateList"),
              let register = dlsym(
                lib, "MTRegisterContactFrameCallback"
              ),
              let start = dlsym(lib, "MTDeviceStart")
        else {
            dlclose(lib)
            return
        }

        let createList = unsafeBitCast(
            create, to: RawMTCreateList.self
        )

        let registerCallback = unsafeBitCast(
            register, to: RawMTRegister.self
        )

        let startDevice = unsafeBitCast(
            start, to: RawMTStart.self
        )

        guard let list = createList() else {
            dlclose(lib)
            return
        }

        let devices = Unmanaged<CFArray>
            .fromOpaque(list).takeRetainedValue()

        let count = CFArrayGetCount(devices)

        specialDiagnostic("Raw multitouch devices: \(count)")

        // Only enable when there is one multitouch device.
        guard count == 1,
              let device = CFArrayGetValueAtIndex(devices, 0)
        else {
            dlclose(lib)
            return
        }

        rawPadLibrary = lib
        rawPadDevices = devices
        rawPadOwner = self

        let pointer = UnsafeMutableRawPointer(mutating: device)

        registerCallback(pointer, rawPadCallback)
        startDevice(pointer, 0)

        specialDiagnostic("Raw trackpad listener requested")
    }

    func handleRawTrackpad(_ points: [Int32: CGPoint], timestamp: Double, frame: Int32) {
        guard DeskCatFeatures.enabled(.trackpad) else { return }
        physicalMotion.trackpad(points, timestamp: timestamp, frame: frame,
                                 recording: statusReports && !privacy && DeskCatFeatures.enabled(.pointerDistance))
        statisticsContacts(points.count)
        let t = ProcessInfo.processInfo.systemUptime
        let count = points.count
        let ids = points.keys.sorted()
        let ratio: CGFloat = 114.9 / 160

        let previous = rawPadPrevious
        rawPadPrevious = points

        if count == 0 && rawPadLastCount > 0 {
            rawPadContactEndedAt = t
        }

        if count != rawPadLastCount {
            rawPadLastCount = count
            specialDiagnostic("Trackpad fingers: \(count)")
        }

        guard count > 0 else {
            rawPadAnchor = [:]
            rawPadMode = "pending"
            return
        }

        // A new contact configuration starts a new gesture.
        if Set(points.keys) != Set(rawPadAnchor.keys) {
            rawPadAnchor = points
            rawPadMode = "pending"
            rawPadMotionAt = t
            selectPointer("trackpad")
            return
        }

        // Ignore stationary fingers and small sensor noise.
        var movement: CGFloat = 0

        for id in ids {
            if let p = points[id], let q = previous[id] {
                movement = max(
                    movement,
                    hypot(p.x - q.x, (p.y - q.y) * ratio)
                )
            }
        }

        if movement > 0.0025 {
            rawPadMotionAt = t

            if pointerMouseAt < t - 0.06 {
                selectPointer("trackpad")
            }
        }

        guard count >= 2 else { return }

        var tx: CGFloat = 0
        var ty: CGFloat = 0

        for id in ids {
            guard let p = points[id],
                  let q = rawPadAnchor[id]
            else { return }

            tx += p.x - q.x
            ty += p.y - q.y
        }

        tx /= CGFloat(count)
        ty /= CGFloat(count)

        let translation = hypot(tx, ty * ratio)

        if count == 2 {
            guard let a = points[ids[0]],
                  let b = points[ids[1]],
                  let oa = rawPadAnchor[ids[0]],
                  let ob = rawPadAnchor[ids[1]]
            else { return }

            let dx = b.x - a.x
            let dy = (b.y - a.y) * ratio
            let ox = ob.x - oa.x
            let oy = (ob.y - oa.y) * ratio

            let distance = hypot(dx, dy)
            let oldDistance = hypot(ox, oy)

            guard distance > 0.025,
                  oldDistance > 0.025
            else { return }

            let zoom = CGFloat(
                Darwin.log(Double(distance / oldDistance))
            )

            let angle = atan2(dy, dx) - atan2(oy, ox)
            let rotation = atan2(sin(angle), cos(angle))

            // Classify once per contact configuration.
            if rawPadMode == "pending" {
                let scrollScore = translation / 0.025
                let zoomScore = abs(zoom) / 0.12
                let rotateScore = abs(rotation) / 0.22

                let strongest = max(
                    scrollScore,
                    max(zoomScore, rotateScore)
                )

                guard strongest >= 1 else { return }

                if scrollScore == strongest {
                    rawPadMode = "scroll"
                } else if zoomScore == strongest {
                    rawPadMode = "pinch"
                } else {
                    rawPadMode = "rotate"
                }

                specialDiagnostic(
                    "Raw gesture locked: \(rawPadMode)"
                )
            }

            if rawPadMode == "scroll" {
                // Ordinary scrolling remains scrolling.
                return
            }

            if rawPadMode == "pinch" &&
               abs(zoom) >= 0.045 {

                rawPadAnchor = points
                rawPadGestureUntil = t + 0.25

                showMouseInput(
                    zoom > 0 ? "PadZoomIn" : "PadZoomOut",
                    zoom > 0 ? "放大" : "缩小"
                )
            }

            if rawPadMode == "rotate" &&
               abs(rotation) >= 0.08 {

                rawPadAnchor = points
                rawPadGestureUntil = t + 0.25

                showMouseInput(
                    rotation > 0
                        ? "PadRotateCCW" : "PadRotateCW",
                    "旋转"
                )
            }

        } else {
            rawPadMode = "swipe"

            guard translation > 0.055 else { return }

            rawPadAnchor = points
            rawPadGestureUntil = t + 0.25

            let horizontal = abs(tx) > abs(ty * ratio)

            let direction = horizontal
                ? (tx > 0 ? "Right" : "Left")
                : (ty > 0 ? "Up" : "Down")

            pendingDelta.x += tx * 100
            pendingDelta.y += ty * 100

            showMouseInput(
                "Pad\(count)Swipe\(direction)",
                "\(count) 指 " +
                (horizontal
                    ? (tx > 0 ? "→" : "←")
                    : (ty > 0 ? "↑" : "↓"))
            )

            specialDiagnostic(
                "Raw gesture: \(count)-finger \(direction)"
            )
        }
    }
}


// MARK: - Passive clipboard HUD

@MainActor
final class CatClipboardHUD {
    weak var app: AppDelegate?

    private var clipboardTimer: Timer?
    private var candidateChange: Int?
    private var candidateAt: TimeInterval = 0
    private var monitors: [Any] = []

    private var pendingCopy: Int?
    private var copyDeadline: TimeInterval = 0
    private var lastChange: Int?
    private var lastPoll: TimeInterval = 0

    private var started = false
    private var lastShortcutCode = -1
    private var lastShortcutAt: TimeInterval = -100

    init(app: AppDelegate) {
        self.app = app
    }

    private func diagnostic(_ message: String) {
        if ProcessInfo.processInfo.environment[
            "DESKCAT_SPECIAL_DEBUG"
        ] == "1" {
            NSLog("%@", "[DeskCat HUD] \(message)")
        }
    }

    func start() {
        guard !started else { return }
        started = true

        lastChange = NSPasteboard.general.changeCount

        let timer = Timer(
            timeInterval: 0.05,
            repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollClipboard()
            }
        }

        RunLoop.main.add(timer, forMode: .common)
        clipboardTimer = timer

        diagnostic("HUD clipboard observer v3 ready")

        if ProcessInfo.processInfo.environment[
            "DESKCAT_HUD_TEST"
        ] == "1" {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 2
            ) { [weak self] in
                self?.show(
                    "HUD 显示测试",
                    "checkmark.circle.fill",
                    true
                )
            }
        }
    }

    // Only paste requires shortcut observation.
    // Copy is detected from actual pasteboard changes.
    func observeCG(
        _ keyCode: Int,
        flags: CGEventFlags
    ) {
        guard started,
              app?.privacy == false,
              keyCode == 9,
              flags.contains(.maskCommand),
              !flags.contains(.maskControl)
        else { return }

        let t = ProcessInfo.processInfo.systemUptime

        if lastShortcutCode == keyCode &&
           t - lastShortcutAt < 0.12 {
            return
        }

        lastShortcutCode = keyCode
        lastShortcutAt = t

        diagnostic("Paste shortcut detected")
        app?.statisticsClipboard("paste")
        if let app, !app.cats.isEmpty {
            app.main.js("cat.clipboardPaste()")
        }
        show("检测到粘贴", "doc.on.clipboard", false)
    }

    private func pollClipboard() {
        guard started, let app else { return }

        if app.privacy {
            lastChange = nil
            candidateChange = nil
            return
        }

        let pb = NSPasteboard.general
        let revision = pb.changeCount
        let t = ProcessInfo.processInfo.systemUptime

        // Establish a baseline at startup or after privacy mode.
        guard let previous = lastChange else {
            lastChange = revision
            return
        }

        guard revision != previous else {
            candidateChange = nil
            return
        }

        // Briefly coalesce intermediate clear/write operations.
        if candidateChange != revision {
            candidateChange = revision
            candidateAt = t
            return
        }

        guard t - candidateAt >= 0.04 else {
            return
        }

        // Follow Nexus: inspect every item's type metadata.
        // Do not read text, image bytes or file paths.
        var types = Set(
            pb.types?.map(\.rawValue) ?? []
        )

        for item in pb.pasteboardItems ?? [] {
            types.formUnion(
                item.types.map(\.rawValue)
            )
        }

        // Clipboard changed during inspection.
        guard pb.changeCount == revision else {
            return
        }

        // Consume this revision exactly once.
        lastChange = revision
        candidateChange = nil

        guard !types.isEmpty else {
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardClear()")
            }
            return
        }

        let sensitive: Set<String> = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType"
        ]

        guard types.isDisjoint(with: sensitive) else {
            diagnostic("Sensitive clipboard skipped")
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardClear()")
            }
            return
        }

        let files: Set<String> = [
            "public.file-url",
            "NSFilenamesPboardType"
        ]

        let images: Set<String> = [
            "public.image",
            "public.png",
            "public.tiff",
            "public.jpeg",
            "public.heic",
            "public.heif",
            "public.webp",
            "com.compuserve.gif"
        ]

        let texts: Set<String> = [
            "public.utf8-plain-text",
            "public.utf16-plain-text",
            "public.plain-text",
            "public.text",
            "public.rtf",
            "public.html",
            "public.url",
            "NSStringPboardType"
        ]

        if !types.isDisjoint(with: files) {
            diagnostic("Clipboard changed: files")
            app.statisticsClipboard("files")
            app.archiveController.capture("files", pasteboard: pb, revision: revision)
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardCopy('files')")
            }
            show(
                "已复制的文件",
                "checkmark.circle.fill",
                true
            )
        } else if !types.isDisjoint(with: images) {
            diagnostic("Clipboard changed: image")
            app.statisticsClipboard("image")
            app.archiveController.capture("image", pasteboard: pb, revision: revision)
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardCopy('image')")
            }
            show(
                "已复制的图片",
                "checkmark.circle.fill",
                true
            )
        } else if !types.isDisjoint(with: texts) {
            diagnostic("Clipboard changed: text")
            app.statisticsClipboard("text")
            app.archiveController.capture("text", pasteboard: pb, revision: revision)
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardCopy('text')")
            }
            show(
                "已复制的文字",
                "checkmark.circle.fill",
                true
            )
        } else {
            diagnostic("Clipboard changed: other")
            app.statisticsClipboard("other")
            if !app.cats.isEmpty {
                app.main.js("cat.clipboardCopy('other')")
            }
            show(
                "剪贴板已更新",
                "checkmark.circle.fill",
                true
            )
        }
    }

    private func show(
        _ text: String,
        _ icon: String,
        _ success: Bool
    ) {
        guard let app, !app.cats.isEmpty, app.panel.isVisible,
              !app.privacy, app.main.pageReady else { return }
        diagnostic("Show requested: \(text)")
        let kind = success ? "clipboardCopy" : "clipboardPaste"
        guard let data = try? JSONSerialization.data(withJSONObject: [text, kind]),
              let json = String(data: data, encoding: .utf8) else { return }
        app.main.js("cat.clipboardActivity(...\(json))")
    }
}


@MainActor
extension AppDelegate {
    var musicMode: String {
        get {
            let value = defaults.string(forKey: "musicMode") ?? "auto"
            return ["auto","on","off"].contains(value) ? value : "auto"
        }
        set {
            guard ["auto","on","off"].contains(newValue) else { return }
            defaults.set(newValue, forKey: "musicMode")
            if newValue == "off" { setMusicAudio(false) }
            // Explicitly selecting manual audio mode opts in to sound detection.
            if newValue == "on", !privacy, !musicAudioEnabled { setMusicAudio(true) }
            publishMusicPresentation()
        }
    }
    var musicManualBPM: Int {
        get { min(220, max(40, defaults.object(forKey: "musicManualBPM") as? Int ?? 120)) }
        set {
            defaults.set(min(220, max(40,newValue)), forKey: "musicManualBPM")
            publishMusicTempo(resetPhase: false)
        }
    }
    var musicPresentationPlaying: Bool {
        guard DeskCatFeatures.enabled(.musicPose), !privacy, musicMode != "off" else { return false }
        return (DeskCatFeatures.enabled(.musicPlayback) && systemStateMonitor.musicPlaying) ||
            (musicAudioEnabled && musicBeatMonitor.hasRecentSound)
    }
    var musicEffectiveBPM: Double {
        musicUseAudioTempo && musicAudioEnabled && musicBeatMonitor.hasRecentSound && musicBeatMonitor.bpm > 0
            ? musicBeatMonitor.bpm : Double(musicManualBPM)
    }
    func publishMusicPresentation() {
        let playing = musicPresentationPlaying
        lastMusicPresentation = playing
        js("cat.musicPlaying(\(playing),\(musicMode == "on" && DeskCatFeatures.enabled(.musicPose)))")
        publishMusicTempo(resetPhase: false)
    }
    func publishMusicTempo(resetPhase: Bool) {
        js("cat.musicTempo(\(musicEffectiveBPM),\(resetPhase))")
    }
    func setMusicAudio(_ enabled: Bool) {
        musicAudioEnabled = enabled && DeskCatFeatures.enabled(.musicAudio) && !privacy && musicMode != "off"
        if musicAudioEnabled {
            musicBeatMonitor.onUpdate = { [weak self] bpm, _, beat, _ in
                guard let self, self.musicAudioEnabled, !self.privacy else { return }
                let playing = self.musicPresentationPlaying
                if playing != self.lastMusicPresentation {
                    self.lastMusicPresentation = playing
                    self.js("cat.musicPlaying(\(playing),\(self.musicMode == "on" && DeskCatFeatures.enabled(.musicPose)))")
                }
                if self.musicUseAudioTempo {
                    self.publishMusicTempo(resetPhase: beat && bpm > 0)
                }
            }
            musicBeatMonitor.start()
        } else {
            musicBeatMonitor.stop()
        }
        publishMusicPresentation()
    }
    func showMusicTapPanel() {
        guard DeskCatFeatures.enabled(.musicManualTempo) else { return }
        if musicMode == "off" { musicMode = "on" }
        musicUseAudioTempo = false
        musicTaps.removeAll()
        let alert = NSAlert()
        alert.messageText = "跟着音乐点拍"
        alert.informativeText = "每个节拍点击一次，至少连续点击 3 次。当前节奏会即时更新。"
        let button = NSButton(title: "点拍 · \(musicManualBPM) BPM", target: self,
                              action: #selector(musicTapButton(_:)))
        button.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
        button.bezelStyle = .rounded
        alert.accessoryView = button
        alert.addButton(withTitle: "完成")
        alert.runModal()
    }
    @objc func musicTapButton(_ sender: NSButton) {
        tapMusicTempo()
        sender.title = "点拍 · \(musicManualBPM) BPM"
    }
    func showCustomMusicBPM() {
        guard DeskCatFeatures.enabled(.musicManualTempo) else { return }
        let alert = NSAlert()
        alert.messageText = "设置手动 BPM"
        alert.informativeText = "输入 40–220 之间的整数。手动节奏不会关闭系统声音检测。"
        let field = NSTextField(string: String(musicManualBPM))
        field.frame = NSRect(x: 0,y: 0,width: 180,height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn,
           let value = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
           (40...220).contains(value) {
            musicUseAudioTempo = false
            musicManualBPM = value
        }
    }
    func tapMusicTempo() {
        guard DeskCatFeatures.enabled(.musicManualTempo) else { return }
        // Tempo selection is independent of sound presence monitoring.
        musicUseAudioTempo = false
        let t = ProcessInfo.processInfo.systemUptime
        if let last = musicTaps.last, t-last > 2 { musicTaps.removeAll() }
        musicTaps.append(t)
        if musicTaps.count > 7 { musicTaps.removeFirst(musicTaps.count-7) }
        let intervals = zip(musicTaps.dropFirst(),musicTaps).map { $0.0-$0.1 }
            .filter { $0 >= 60.0/220 && $0 <= 60.0/40 }.sorted()
        if intervals.count >= 2 {
            musicManualBPM = Int((60 / intervals[intervals.count/2]).rounded())
        }
        publishMusicTempo(resetPhase: true)
    }
    func pollMusicPresentation() {
        if (privacy || !DeskCatFeatures.enabled(.musicAudio)) && musicAudioEnabled { setMusicAudio(false) }
        let playing = musicPresentationPlaying
        if playing != lastMusicPresentation {
            lastMusicPresentation = playing
            js("cat.musicPlaying(\(playing),\(musicMode == "on" && DeskCatFeatures.enabled(.musicPose)))")
        }
        guard playing, musicMode == "auto" else { return }
        let t = ProcessInfo.processInfo.systemUptime
        guard t-lastMusicIdlePoll >= 0.20 else { return }
        lastMusicIdlePoll = t
        let types: [CGEventType] = [.keyDown,.keyUp,.flagsChanged,.mouseMoved,.leftMouseDown,.leftMouseUp,
            .rightMouseDown,.rightMouseUp,.otherMouseDown,.otherMouseUp,.scrollWheel,
            .leftMouseDragged,.rightMouseDragged,.otherMouseDragged]
        // Query physical HID events rather than the combined session's synthetic events.
        let readings = types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }
            .filter { $0.isFinite && $0 >= 0 }
        let idle = readings.min() ?? 0
        let held = heldKeys.keys.contains { CGEventSource.keyState(.combinedSessionState,key:CGKeyCode($0)) } ||
            heldModifiers.contains { CGEventSource.keyState(.combinedSessionState,key:CGKeyCode($0)) } ||
            [CGMouseButton.left,.right,.center].contains { CGEventSource.buttonState(.combinedSessionState,button:$0) }
        guard idle.isFinite else { return }
        musicIdleReading = max(0,min(3600,idle))
        js("cat.musicIdle(\(musicIdleReading),\(held))")
    }
}
