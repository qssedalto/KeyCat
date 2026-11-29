import Cocoa
import WebKit

/// The 调节 window: web/settings.html lists the behaviour settings defined in web/tuning.js.
/// Each change is saved at once (only values that differ from the defaults) and pushed to the cat.
@MainActor
final class SettingsWindow: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var app: AppDelegate?
    var window: NSWindow?
    var view: WKWebView?

    init(app: AppDelegate) { self.app = app }

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshController()
    }

    private func build() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptHandler(self), name: "settings")
        let height = min(860, (NSScreen.main?.visibleFrame.height ?? 900) - 60)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: height), configuration: config)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "KeyCat 调节"
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.center()
        if let page = Bundle.main.url(forResource: "settings", withExtension: "html", subdirectory: "web") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        self.window = window
        self.view = view
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let app, let data = try? JSONSerialization.data(withJSONObject: app.tune),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("initTune(\(json))", completionHandler: nil)
        refreshController()
    }

    func refreshController() {
        guard let app, let view else { return }
        let state: [String:Any] = [
            "source":app.nintendoInputPreference,
            "autoStart":app.nintendoOJDAutoStart,
            "installed":NintendoOJDService.installed,
            "busy":app.nintendoOJDBusy,
            "result":app.nintendoOJDResult,
            "letters":app.nintendoLetterLayout,
            "extras":app.nintendoExtraMapping
        ]
        guard let bytes = try? JSONSerialization.data(withJSONObject:state),
              let json = String(data:bytes,encoding:.utf8) else { return }
        view.evaluateJavaScript("window.initControllerSettings?.(\(json))", completionHandler:nil)
        refreshPhysicalButtons()
    }

    func refreshPhysicalButtons() {
        guard let app, let view, window?.isVisible == true else { return }
        let state: [String:Any] = ["connected":app.nintendoConnected,
            "buttons":app.privacy ? [] : app.nintendoPhysicalButtons.sorted(),"private":app.privacy]
        guard let data = try? JSONSerialization.data(withJSONObject:state),
              let json = String(data:data,encoding:.utf8) else { return }
        view.evaluateJavaScript("window.showPhysicalButtons?.(\(json))",completionHandler:nil)
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let app, let body = message.body as? [String: Any] else { return }
        if let controller = body["controller"] as? [String:Any] {
            // Only local main-frame settings can change driver state; no arbitrary CLI arguments.
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true else { return }
            if let source = controller["source"] as? String, ["native","ojd","passive"].contains(source) {
                app.nintendoInputPreference = source
            } else if let autoStart = controller["autoStart"] as? Bool {
                app.nintendoOJDAutoStart = autoStart
            } else if let letters = controller["letters"] as? Bool, !app.nintendoOJDBusy {
                app.nintendoLetterLayout = letters
            } else if let key = controller["extra"] as? String, NintendoOJDMapping.sources[key] != nil,
                      let target = controller["target"] as? String, NintendoOJDMapping.valid(target), !app.nintendoOJDBusy {
                var values = app.nintendoExtraMapping
                values[key] = target
                app.nintendoExtraMapping = values
            } else if let name = controller["action"] as? String, let action = NintendoOJDAction(rawValue:name) {
                app.runNintendoOJDAction(action)
            } else if controller["steamDirect"] as? Bool == true {
                app.launchNintendoDirectSteam()
            } else if controller["copySteamMapping"] as? Bool == true {
                app.copyNintendoSteamMapping()
            } else if controller["switch2TransportCheck"] as? Bool == true {
                app.runNintendoSwitch2TransportCheck()
            } else if controller["switch2SelfTest"] as? Bool == true {
                app.runNintendoSwitch2SelfTest()
            } else if controller["download"] as? Bool == true {
                if let url = URL(string:"https://github.com/OpenJoystickDriver/OpenJoystickDriver/releases") {
                    NSWorkspace.shared.open(url)
                }
            }
            refreshController()
        } else if let change = body["tune"] as? [String: Any] {
            var tune = app.tune
            for (key, value) in change { tune[key] = value }
            app.tune = tune
            app.pushOptions()
        } else if let preset = body["preset"] as? [String: Any] {
            // A personality replaces every saved value at once.
            app.tune = preset
            app.pushOptions()
        } else if body["reset"] != nil {
            app.tune = [:]
            app.pushOptions()
        } else if let test = body["test"] as? String, test.allSatisfy({ $0.isLetter && $0.isASCII }) {
            app.main.js("cat.test('\(test)')")
        }
    }
}
