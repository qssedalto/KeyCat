import Cocoa

/// What a menu item does when picked; kept in `representedObject` so one selector serves every option.
final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

let coatOptions = [("黑猫", "black"), ("奶牛猫", "tuxedo"), ("橘猫", "orange"), ("蓝灰猫", "grey"),
                   ("白猫", "white"), ("三花猫", "calico"), ("暹罗猫", "siamese"), ("布偶猫", "ragdoll"),
                   ("德文卷毛猫", "devon"), ("美短银虎斑", "silver"), ("狸花猫", "lihua")]

extension AppDelegate {
    /// Resizes every cat; the second keeps its place next to the main one.
    func applyScale(_ s: CGFloat, keepOrigin: Bool) {
        scale = s
        let size = CGSize(width: designSize.width * s, height: designSize.height * s)
        for cat in cats {
            var origin = cat.panel.frame.origin
            if !keepOrigin {
                origin = savedOrigin(for: cat) ?? (cat.isMain ? defaultOrigin(for: size)
                    : CGPoint(x: panel.frame.minX - size.width * 0.72, y: panel.frame.minY))
            }
            cat.panel.setFrame(CGRect(origin: origin, size: size), display: true)
        }
    }

    func defaultOrigin(for size: CGSize) -> CGPoint {
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: area.maxX - size.width - 20, y: area.minY)
    }

    func savedOrigin(for cat: CatPanel) -> CGPoint? {
        guard let x = defaults.object(forKey: cat.prefix + "originX") as? Double,
              let y = defaults.object(forKey: cat.prefix + "originY") as? Double else { return nil }
        let p = CGPoint(x: x, y: y)
        let probe = CGRect(origin: p, size: CGSize(width: 80, height: 80))
        return NSScreen.screens.contains { $0.frame.intersects(probe) } ? p : nil
    }

    func saveOrigin(_ cat: CatPanel) {
        defaults.set(Double(cat.panel.frame.origin.x), forKey: cat.prefix + "originX")
        defaults.set(Double(cat.panel.frame.origin.y), forKey: cat.prefix + "originY")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        buildMenu(menu)
    }

    func showMenu(_ event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        buildMenu(menu)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    /// Things to do first, then the settings in three groups (the cat, the desk, its habits), then
    /// window and app items.
    func buildMenu(_ menu: NSMenu) {
        menu.addItem(toggle(pomodoro ? "结束番茄钟" : "开始番茄钟", pomodoro) { $0.pomodoro.toggle() })
        menu.addItem(item("今日小结…") { $0.stats.show() })
        menu.addItem(item("统计归档浏览器…") { _ in
            let workspace = NSWorkspace.shared
            let installed = workspace.urlForApplication(withBundleIdentifier: "com.local.keycatstats")
            let fallback = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/KeyCat Stats.app", isDirectory: true)
            let url = installed ?? fallback
            if FileManager.default.fileExists(atPath: url.path), workspace.open(url) { return }
            let alert = NSAlert()
            alert.messageText = "未找到 KeyCat Stats"
            alert.informativeText = "请先按 STATS 仓库的安装步骤安装统计归档浏览器。现有备份与采集设置不受影响。"
            alert.addButton(withTitle: "好")
            alert.runModal()
        })
        menu.addItem(group("音乐与律动", [
            submenu("听歌模式", [("自动检测播放器", "auto"), ("手动开启（检测系统音频）", "on"), ("关闭", "off")],
                    selected: musicMode) { $0.musicMode = $1 },
            note(musicMode == "on" ? (musicPresentationPlaying ? "播放中 · 外设持续隐藏，后台统计" : "已开启 · 等待音乐或系统声音") :
                (musicPresentationPlaying ? "自动模式 · 空闲 5 秒收起外设" : "听歌未开启")),
            note("动画状态：\(musicPoseStatus)"),
            toggle("实时系统音频节拍检测（需授权）", musicAudioEnabled) {
                let enable = !$0.musicAudioEnabled
                if enable && $0.musicMode == "off" { $0.musicMode = "auto" }
                $0.setMusicAudio(enable)
            },
            note(musicBeatMonitor.status),
            note("当前 BPM：\(Int(musicEffectiveBPM.rounded()))" +
                (musicUseAudioTempo && musicAudioEnabled && musicBeatMonitor.hasRecentSound && musicBeatMonitor.bpm > 0 ? "（音频估计）" : "（手动节奏）")),
            toggle("使用音频估计 BPM", musicUseAudioTempo) {
                $0.musicUseAudioTempo.toggle()
                $0.publishMusicTempo(resetPhase: false)
            },
            submenu("手动 BPM", [("60 BPM",60),("80 BPM",80),("100 BPM",100),("120 BPM",120),
                ("128 BPM",128),("140 BPM",140),("160 BPM",160),("180 BPM",180),("200 BPM",200)],
                selected: musicManualBPM) { $0.musicUseAudioTempo = false; $0.musicManualBPM = $1 },
            item("自定义 BPM…") { $0.showCustomMusicBPM() },
            item("跟着歌曲点拍…") { $0.showMusicTapPanel() },
            toggle("允许读取播放器状态（Apple Events）", defaults.bool(forKey: "systemMediaAutomation")) {
                $0.defaults.set(!$0.defaults.bool(forKey: "systemMediaAutomation"), forKey: "systemMediaAutomation")
            }
        ]))
        menu.addItem(item("拍一张动图（3 秒）") { $0.main.js("cat.record(3)") })
        menu.addItem(group("截图与悬浮卡片", [
            item("局部截图（Fn + F3）") { app in
                DispatchQueue.main.async { [weak app] in app?.screenshots.capture() }
            },
            toggle("启用 Fn + F3", screenshots.shortcutEnabled) { $0.screenshots.shortcutEnabled.toggle() },
            toggle("截图完成提示音（系统快门声）", screenshots.completionSound) { $0.screenshots.completionSound.toggle() },
            item("显示全部截图卡片") { $0.screenshots.showAll() },
            item("隐藏全部截图卡片") { $0.screenshots.hideAll() },
            toggle("卡片鼠标穿透", screenshots.clickThrough) { $0.screenshots.clickThrough.toggle() },
            item("关闭全部截图卡片") { $0.screenshots.closeAll() },
            item("屏幕录制权限…") { $0.screenshots.openPermissionSettings() },
        ]))
        let organizer = DeskCatImageOrganizer.shared
        menu.addItem(group("iCloud 图片整理", [
            toggle("截图自动重命名（1 小时）", organizer.screenshotsEnabled) { _ in organizer.toggleScreenshots() },
            note("截图：" + organizer.screenshotStatus),
            toggle("iPad 互通相机重命名（60 秒）", organizer.cameraEnabled) { _ in organizer.toggleCamera() },
            note("互通相机：" + organizer.cameraStatus),
            toggle("iPad 速绘重命名（60 秒）", organizer.sketchEnabled) { _ in organizer.toggleSketch() },
            note("速绘：" + organizer.sketchStatus),
            note(organizer.migrationStatus),
            item("立即整理（跳过延迟）…") { _ in organizer.organizeNow() },
            note("上次手动整理：" + organizer.manualStatus),
            item("刷新状态（保留延迟）") { _ in organizer.scanNow() },
            item("文件与文件夹权限…") { _ in organizer.openFolderPermissions() },
            item("完全磁盘访问权限…") { _ in organizer.openPrivacy() },
            item("打开迁移备份与状态…") { _ in organizer.openBackup() },
        ]))
        menu.addItem(.separator())
        menu.addItem(group("外观", lookItems()))
        menu.addItem(group("桌面", [
            submenu("键盘颜色", [("奶白", "cream"), ("黑灰", "dark"), ("樱粉", "pink"), ("薄荷", "mint")],
                    selected: keyboardColor) { $0.keyboardColor = $1 },
            toggle("鼠标线", mouseCable) { $0.mouseCable.toggle() },
            toggle("桌上的杯子（它会推下去）", cup) { $0.cup.toggle() },
            submenu("透明度", [("不透明", 1.0), ("85%", 0.85), ("70%", 0.7), ("55%", 0.55)] as [(String, Double)],
                    selected: opacity) { $0.opacity = $1 },
        ]))
        menu.addItem(group("习性", [
            submenu("多久睡着", [("30 秒", 30), ("1 分钟", 60), ("3 分钟", 180), ("10 分钟", 600), ("不睡", 0)],
                    selected: sleepAfter) { $0.sleepAfter = $1 },
            toggle("声音（摸它时呼噜）", sound) { $0.sound.toggle() },
            item("调节反应…") { $0.settings.show() },
        ]))
        menu.addItem(secondCatMenu())
        menu.addItem(group("游戏手柄", [
            note(nintendoConnected ? "Nintendo Pro 2：已收到输入" : "Nintendo Pro 2：未连接或等待输入"),
            note(nintendoConnected ? "摇杆原始值 L: \(nintendoAxes[0]), \(nintendoAxes[1]) · R: \(nintendoAxes[2]), \(nintendoAxes[3])" : "摇杆：无有效报告"),
            item("Steam 任天堂直连启动…") { $0.launchNintendoDirectSteam(); $0.settings.show() },
            item("重新连接手柄") { $0.reconnectNintendoInput() },
            item("手柄与 Steam 设置…") { $0.settings.show() },
            submenu("动画模式", [("自动检测 Steam 游戏", "auto"), ("手动手柄模式", "on"), ("仅统计，不切换", "off")],
                    selected: nintendoGamePreference) { $0.nintendoGamePreference = $1 },
            submenu("手柄操作姿势", [("悬浮 · 伸爪按键", "float"), ("双爪握持", "grip")],
                    selected: nintendoPosePreference) { $0.nintendoPosePreference = $1 }
        ]))
        menu.addItem(.separator())
        menu.addItem(toggle("隐私模式（不显示键名）", privacy) { $0.privacy.toggle() })
        menu.addItem(toggle("鼠标穿透（点击直接落到下层窗口）", clickThrough) { $0.clickThrough.toggle() })
        menu.addItem(item("回到右下角") { $0.resetPosition() })
        menu.addItem(item(panel.isVisible ? "隐藏" : "显示") { $0.toggleVisible() })
        menu.addItem(.separator())
        if !keyboardAllowed {
            menu.addItem(item("开启「输入监控」权限…") { $0.openPrivacy() })
            menu.addItem(item("授权后重新启动") { $0.relaunch() })
            menu.addItem(.separator())
        }
        if updater.enabled {
            menu.addItem(updateItem())
            menu.addItem(.separator())
        }
        menu.addItem(item("退出 DeskCat") { _ in NSApp.terminate(nil) })
    }

    /// The cat itself: coat and size first, then the details.
    private func lookItems() -> [NSMenuItem] {
        var items = [submenu("毛色", coatOptions, selected: coat) { $0.coat = $1 }]
        // Only coats whose stripes would show get the choice; black and white stay plain.
        if coat == "orange" || coat == "grey" {
            let striped = pattern == "tabby" || (pattern == "auto" && coat == "orange")
            items.append(submenu("花纹", [("纯色", "solid"), ("虎斑条纹", "tabby")],
                                 selected: striped ? "tabby" : "solid") { $0.pattern = $1 })
        }
        items += [
            submenu("大小", [("特小", 0.5), ("小", 0.7), ("中", 0.9), ("大", 1.1), ("特大", 1.35)] as [(String, CGFloat)],
                    selected: scale) { $0.applyScale($1, keepOrigin: true) },
            // Off is the flat 2D sticker look; on adds soft volume shading.
            toggle("立体效果（3D）", style == "3d") { $0.style = $0.style == "3d" ? "2d" : "3d" },
            .separator(),
            submenu("眼睛颜色", [("跟随毛色", "auto"), ("金色", "gold"), ("绿色", "green"), ("蓝色", "blue"),
                                 ("琥珀色", "amber"), ("鸳鸯眼（一蓝一金）", "odd")], selected: eyeColor) { $0.eyeColor = $1 },
            submenu("眼睛高光", [("无", "none"), ("经典", "classic"), ("闪亮", "sparkle")], selected: eyeShine) { $0.eyeShine = $1 },
            submenu("手套颜色", [("跟随毛色", "auto"), ("白色", "white"), ("黑色", "black"), ("粉色", "pink")],
                    selected: gloves) { $0.gloves = $1 },
            submenu("项圈", [("无", "none"), ("红色铃铛", "red"), ("蓝色铃铛", "blue"), ("粉色铃铛", "pink"),
                             ("绿色铃铛", "green")], selected: collar) { $0.collar = $1 },
            toggle("腮红", blush) { $0.blush.toggle() },
            toggle("胡须", whiskers) { $0.whiskers.toggle() },
            toggle("节日装扮", festival) { $0.festival.toggle() },
        ]
        return items
    }

    private func group(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for i in items { sub.addItem(i) }
        parent.submenu = sub
        return parent
    }

    private func secondCatMenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "第二只猫", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(toggle("陪着它", secondCat) { $0.setSecondCat(!$0.secondCat) })
        sub.addItem(submenu("它的毛色", coatOptions, selected: coat2) { $0.coat2 = $1 })
        sub.addItem(submenu("怎么相处", [("一起玩（各有键盘鼠标，会互相打闹）", "play"), ("分工（一只打字，一只管鼠标）", "split")],
                            selected: pairMode) { $0.pairMode = $1 })
        parent.submenu = sub
        return parent
    }

    /// 重启 swaps the new app in on the way out (applicationWillTerminate).
    private func updateItem() -> NSMenuItem {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        guard updater.enabled else { return note("v\(version)（不在「应用程序」文件夹里，不自动更新）") }
        switch updater.state {
        case .ready(let new): return item("重启并更新到 v\(new)") { $0.relaunch() }
        case .downloading: return note("正在下载更新…")
        case .checking: return note("正在检查更新…")
        case .current: return note("已是最新版本 v\(version)")
        case .failed: return item("检查更新失败，点击重试") { $0.updater.check() }
        case .idle: return item("检查更新…") { $0.updater.check() }
        }
    }

    private func note(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    /// Radio-style submenu. Picking an option runs `pick` and pushes the new look to the page.
    private func submenu<T: Equatable>(_ title: String, _ options: [(String, T)], selected: T,
                                       pick: @escaping (AppDelegate, T) -> Void) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (label, value) in options {
            let i = item(label) { app in
                pick(app, value)
                app.pushOptions()
            }
            i.state = value == selected ? .on : .off
            sub.addItem(i)
        }
        parent.submenu = sub
        return parent
    }

    private func toggle(_ title: String, _ on: Bool, flip: @escaping (AppDelegate) -> Void) -> NSMenuItem {
        let i = item(title) { app in
            flip(app)
            app.pushOptions()
        }
        i.state = on ? .on : .off
        return i
    }

    private func item(_ title: String, _ run: @escaping (AppDelegate) -> Void) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = MenuAction { [weak self] in if let self { run(self) } }
        return i
    }

    @objc func runMenuAction(_ sender: NSMenuItem) { (sender.representedObject as? MenuAction)?.run() }

    func resetPosition() {
        for cat in cats {
            defaults.removeObject(forKey: cat.prefix + "originX")
            defaults.removeObject(forKey: cat.prefix + "originY")
        }
        applyScale(scale, keepOrigin: false)
    }

    func toggleVisible() {
        let show = !panel.isVisible
        for cat in cats { if show { cat.panel.orderFrontRegardless() } else { cat.panel.orderOut(nil) } }
    }

    func openPrivacy() {
        CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this process to exit; `open` on a running app only brings it forward.
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$0\"",
                          Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? task.run()
        NSApp.terminate(nil)
    }
}
