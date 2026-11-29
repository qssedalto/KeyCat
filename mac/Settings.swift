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
            "busy":app.nintendoDiagnosticBusy,
            "result":app.nintendoResult,
            "keyboardCompatibility":app.nintendoKeyboardCompatibility,
            "keyboardPermission":app.nintendoKeyboardPermission,
            "keyboardSwapAB":app.nintendoKeyboardSwapAB,
            "keyboardSwapXY":app.nintendoKeyboardSwapXY,
            "ojdMode":app.nintendoOJDMode,
            "ojdGain":app.nintendoOJDGain,
            "ojdFloor":app.nintendoOJDFloor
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
            // Only local main-frame settings may launch Steam or reconnect the native observer.
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true else { return }
            if controller["steamDirect"] as? Bool == true {
                app.launchNintendoDirectSteam()
            } else if let mode = controller["ojdMode"] as? String {
                if mode=="off" {app.stopNintendoOJD()}
                else if ["observe","enhance"].contains(mode) {app.startNintendoOJD(mode)}
            } else if let gain = controller["ojdGain"] as? Int {
                app.nintendoOJDGain=gain
            } else if let floor = controller["ojdFloor"] as? Int {
                app.nintendoOJDFloor=floor
            } else if let enabled = controller["keyboardCompatibility"] as? Bool {
                app.nintendoKeyboardCompatibility = enabled
            } else if let enabled = controller["keyboardSwapAB"] as? Bool {
                app.nintendoKeyboardSwapAB = enabled
            } else if let enabled = controller["keyboardSwapXY"] as? Bool {
                app.nintendoKeyboardSwapXY = enabled
            } else if controller["keyboardPermission"] as? Bool == true {
                app.requestNintendoKeyboardPermission()
            } else if controller["reconnect"] as? Bool == true {
                app.reconnectNintendoInput()
            } else if controller["switch2TransportCheck"] as? Bool == true {
                app.runNintendoSwitch2TransportCheck()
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
