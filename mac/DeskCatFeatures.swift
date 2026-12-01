import Cocoa
import CoreGraphics

// Optional extension policy. Existing user consent, privacy gates and system
// permissions remain authoritative. No preference is migrated or deleted.
enum DeskCatFeature: String, CaseIterable {
    case keyboardAdvanced
    case capsLock
    case characterPresentation
    case mouseAdvanced
    case trackpad
    case pointerDistance
    case inputStatistics
    case keyboardStatistics
    case characterStatistics
    case shortcutStatistics
    case repeatStatistics
    case mouseStatistics
    case trackpadStatistics
    case clipboardStatistics
    case catInteractionStatistics
    case dailyRewards
    case statisticsQueries
    case appActivity
    case appInputStatistics
    case windowActivity
    case rectangle
    case systemVolume
    case systemBrightness
    case monitorControl
    case spotlight
    case missionControl
    case showDesktop
    case screenLock
    case customFocus
    case dictation
    case mediaFeedback
    case systemFeedbackOverlay
    case musicPlayback
    case musicPose
    case musicAudio
    case musicManualTempo
    case clipboardHistory
    case clipboardText
    case clipboardFiles
    case clipboardImages
    case clipboardMirror
    case clipboardOperations
    case capture
    case captureShortcut
    case captureSound
    case captureZoom
    case captureMagnifier
    case capturePrecision
    case captureCards
    case cardZoom
    case cardOpacity
    case cardStash
    case cardCopy
    case cardSave
    case cardCloudSave
    case cardClickThrough
    case ocr
    case ocrEditing
    case screenshotOrganizer
    case cameraOrganizer
    case sketchOrganizer
    case cloudImageDownloads
    case imageOrganizeNow
    case backup
    case autoBackup
    case restoreBackup
    case databaseTools
    case csvExport
    case databaseIntegrity
    case databaseReveal
    case gifCloudOutput
}

enum DeskCatFeatures {
    private static let prefix = "deskcat.feature."
    static func configured(_ id: DeskCatFeature, defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: prefix + id.rawValue) as? Bool ?? true
    }

    static func enabled(_ id: DeskCatFeature, defaults: UserDefaults = .standard) -> Bool {
        guard configured(id, defaults: defaults) else { return false }
        if let parent = dependency(id) { return enabled(parent, defaults: defaults) }
        return true
    }

    static func set(_ id: DeskCatFeature, enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: prefix + id.rawValue)
    }

    static func dependency(_ id: DeskCatFeature) -> DeskCatFeature? {
        switch id {
        case .keyboardStatistics: return .inputStatistics
        case .characterStatistics: return .keyboardStatistics
        case .shortcutStatistics: return .keyboardStatistics
        case .repeatStatistics: return .keyboardStatistics
        case .mouseStatistics: return .inputStatistics
        case .trackpadStatistics: return .inputStatistics
        case .clipboardStatistics: return .inputStatistics
        case .catInteractionStatistics: return .inputStatistics
        case .pointerDistance: return .inputStatistics
        case .appInputStatistics: return .appActivity
        case .windowActivity: return .appActivity
        case .rectangle: return .windowActivity
        case .monitorControl: return .systemBrightness
        case .musicAudio: return .musicPose
        case .musicManualTempo: return .musicPose
        case .clipboardText: return .clipboardHistory
        case .clipboardFiles: return .clipboardHistory
        case .clipboardImages: return .clipboardHistory
        case .clipboardMirror: return .clipboardHistory
        case .clipboardOperations: return .clipboardHistory
        case .captureShortcut: return .capture
        case .captureSound: return .capture
        case .captureZoom: return .capture
        case .captureMagnifier: return .capture
        case .capturePrecision: return .capture
        case .captureCards: return .capture
        case .cardZoom: return .captureCards
        case .cardOpacity: return .captureCards
        case .cardStash: return .captureCards
        case .cardCopy: return .captureCards
        case .cardSave: return .captureCards
        case .cardCloudSave: return .cardSave
        case .cardClickThrough: return .captureCards
        case .ocr: return .captureCards
        case .ocrEditing: return .ocr
        case .autoBackup: return .backup
        case .csvExport: return .databaseTools
        case .databaseIntegrity: return .databaseTools
        case .databaseReveal: return .databaseTools
        default: return nil
        }
    }

    static func snapshot(defaults: UserDefaults = .standard) -> [[String: Any]] {
        DeskCatFeature.allCases.map { id in
            ["id": id.rawValue, "configured": configured(id, defaults: defaults),
             "allowed": enabled(id, defaults: defaults),
             "dependency": dependency(id)?.rawValue as Any? ?? NSNull()]
        }
    }

    static func allowsMetric(_ category: String, source: String) -> Bool {
        if category.hasPrefix("app_input_") { return enabled(.appInputStatistics) && enabled(.inputStatistics) }
        if category.hasPrefix("app_event_window_") || ["app_event_layout", "app_event_native_layout", "app_event_layout_v8", "app_event_minimize", "app_event_restore", "app_event_maximize", "app_event_fullscreen", "app_event_normal", "app_event_folder"].contains(category) { return enabled(.windowActivity) }
        if category.hasPrefix("app_") { return enabled(.appActivity) }
        if source.hasPrefix("character_daily_") { return enabled(.characterStatistics) }
        switch category {
        case "keyboard", "modifier": return enabled(.keyboardStatistics)
        case "shortcut": return enabled(.shortcutStatistics)
        case "key_repeat": return enabled(.repeatStatistics)
        case "mouse_click", "mouse_scroll": return enabled(.mouseStatistics)
        case "trackpad_click", "trackpad_contact", "trackpad_gesture": return enabled(.trackpadStatistics)
        case "clipboard_copy", "clipboard_paste": return enabled(.clipboardStatistics)
        case "cat_event": return enabled(.catInteractionStatistics)
        default:
            if category.contains("distance") || category.hasPrefix("physical_") { return enabled(.pointerDistance) }
            return enabled(.inputStatistics)
        }
    }

    static func allowsFeedback(_ kind: String) -> Bool {
        // Focus/DND deliberately bypass optional policy; the existing privacy
        // and authorization checks still apply.
        if kind.hasPrefix("focus") { return true }
        switch kind {
        case "volume", "volumeDown", "volumeUp", "muted": return enabled(.systemVolume)
        case "brightness", "brightnessDown": return enabled(.systemBrightness)
        case "spotlight": return enabled(.spotlight)
        case "mission": return enabled(.missionControl)
        case "desktop": return enabled(.showDesktop)
        case "lock": return enabled(.screenLock)
        case "previous", "next", "playing", "paused", "stopped", "media": return enabled(.mediaFeedback)
        default: return true
        }
    }

    static func allowsClipboard(_ kind: String) -> Bool {
        switch kind {
        case "text": return enabled(.clipboardText)
        case "files": return enabled(.clipboardFiles)
        case "image": return enabled(.clipboardImages)
        default: return false
        }
    }
}

@MainActor
extension AppDelegate {
    // Native entry point for the future management page. This is a policy
    // gate, not a permission prompt or a replacement for existing opt-ins.
    @discardableResult
    func setOptionalFeature(_ id: DeskCatFeature, enabled: Bool) -> Bool {
        if DeskCatFeatures.configured(id) == enabled { return true }
        // Flush already accepted motion before changing the recording policy.
        flushPhysicalMotion(force: true)
        DeskCatFeatures.set(id, enabled: enabled)
        switch id {
        case .appActivity, .windowActivity:
            appActivityMonitor.stop()
            if statusReports && DeskCatFeatures.enabled(.appActivity) { appActivityMonitor.start() }
        case .capsLock:
            if enabled { capsLockMonitor.sync(CGEventSource.flagsState(.combinedSessionState)) }
            else { capsLockMonitor.stop() }
        case .dictation:
            if !enabled { dictationMonitor.stop() }
        case .trackpad:
            if !enabled { selectPointer("mouse"); js("cat.rawTrackpadPosition(0,0,false)") }
        case .inputStatistics, .pointerDistance:
            physicalMotion.setRecording(statusReports && !privacy && DeskCatFeatures.enabled(.pointerDistance))
            inputCollector.resetSessions()
        case .musicPose, .musicPlayback, .musicAudio:
            if !DeskCatFeatures.enabled(.musicAudio) { setMusicAudio(false) }
            publishMusicPresentation()
        case .capture, .captureCards:
            screenshots.refreshClickThroughPolicy()
            if !DeskCatFeatures.enabled(.captureCards) {
                screenshots.cancelSelection()
                // Unsaved cards remain in memory; never destroy them on disable.
            }
        case .cardClickThrough:
            screenshots.refreshClickThroughPolicy()
        case .ocr, .ocrEditing:
            screenshots.refreshOCRPolicy()
        case .screenshotOrganizer, .cameraOrganizer, .sketchOrganizer, .cloudImageDownloads, .imageOrganizeNow:
            DeskCatImageOrganizer.shared.scanNow()
        case .backup, .autoBackup, .clipboardHistory, .clipboardMirror:
            archiveController.refreshOptionalPolicy()
        case .systemVolume, .systemBrightness, .monitorControl:
            adjustmentMonitor.reset()
        case .characterPresentation:
            syncCharacterModifiers(CGEventSource.flagsState(.combinedSessionState))
        default: break
        }
        return true
    }

    func optionalFeatureSnapshot() -> [[String: Any]] {
        DeskCatFeatures.snapshot().map { item in
            var result = item
            guard let raw = item["id"] as? String, let id = DeskCatFeature(rawValue: raw) else { return result }
            let note: String?
            switch id {
            case .clipboardHistory, .clipboardText, .clipboardFiles, .clipboardImages:
                let key: String
                switch id {
                case .clipboardText: key = "deskcatClipboardHistoryText"
                case .clipboardFiles: key = "deskcatClipboardHistoryFiles"
                case .clipboardImages: key = "deskcatClipboardHistoryImages"
                default: key = "deskcatClipboardHistoryEnabled"
                }
                note = !defaults.bool(forKey: "deskcatClipboardHistoryEnabled") || !defaults.bool(forKey: key)
                    ? "需在「剪贴板」页面启用对应保存授权" : nil
            case .autoBackup:
                note = defaults.data(forKey: "deskcatArchiveFolderBookmark") == nil
                    ? "需在「备份」页面选择目录" : (!defaults.bool(forKey: "deskcatArchiveAutomatic") ? "需在「备份」页面启用自动备份" : nil)
            case .backup:
                note = defaults.data(forKey: "deskcatArchiveFolderBookmark") == nil ? "需在「备份」页面选择目录" : nil
            case .screenshotOrganizer:
                note = defaults.bool(forKey: "imageOrganizer.screenshots") ? nil : "需在菜单栏「iCloud 图片整理」中启用并授权"
            case .cameraOrganizer:
                note = defaults.bool(forKey: "imageOrganizer.camera") ? nil : "需在菜单栏「iCloud 图片整理」中启用并授权"
            case .sketchOrganizer:
                note = defaults.bool(forKey: "imageOrganizer.sketch") ? nil : "需在菜单栏「iCloud 图片整理」中启用并授权"
            case .musicAudio:
                note = musicAudioEnabled ? nil : "需在菜单栏启用实时系统音频节拍检测"
            case .musicPose, .musicPlayback:
                note = musicMode == "off" ? "听歌模式当前关闭；可在菜单栏设置" : nil
            case .captureShortcut:
                note = (defaults.object(forKey: "capture.fnF3.enabled") as? Bool ?? true) ? nil : "菜单栏的截图快捷键设置当前关闭"
            case .captureSound:
                note = (defaults.object(forKey: "capture.completionSound") as? Bool ?? true) ? nil : "菜单栏的截图提示音设置当前关闭"
            case .cardClickThrough:
                note = defaults.bool(forKey: "capture.clickThrough") ? nil : "当前鼠标穿透设置关闭"
            default:
                note = nil
            }
            if let note { result["preferenceNote"] = note }
            return result
        }
    }
}
