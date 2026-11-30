import Cocoa
import WebKit

/// The 今日小结 window: web/stats.html shows today's counts from the cat's memory, a picture of
/// the cat, and saves the card as a picture. Opening or refreshing it asks the cat to save its
/// memory first, so the numbers are current.
@MainActor
final class StatsWindow: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var app: AppDelegate?
    var window: NSWindow?
    var view: WKWebView?
    private var loaded = false
    private var inputQueryGeneration = 0

    init(app: AppDelegate) { self.app = app }

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if loaded { refresh() }
    }

    private func build() {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptHandler(self), name: "stats")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 620, height: 780), configuration: config)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "DeskCat 统计中心"
        window.minSize = NSSize(width: 440, height: 480)
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.center()
        if let page = Bundle.main.url(forResource: "stats", withExtension: "html", subdirectory: "web") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        self.window = window
        self.view = view
    }

    /// The cat posts its memory and a portrait; both come back here through the app.
    func refresh() {
        app?.main.js("cat.saveMemory(); cat.portrait()")
        memoryChanged()
    }

    func memoryChanged() {
        guard loaded, window?.isVisible == true, let app else { return }
        view?.evaluateJavaScript("initStats(\(app.memoryJSON))", completionHandler: nil)
        app.inputStatistics.queryDailyRewards { [weak self] json in
            guard let self, self.window?.isVisible == true else { return }
            self.view?.evaluateJavaScript("window.initDailyRewards?.(\(json))", completionHandler: nil)
        }
    }


    func queryInputStatistics(_ range: String) {
        guard DeskCatFeatures.enabled(.statisticsQueries), let app else { return }

        inputQueryGeneration += 1
        let generation = inputQueryGeneration

        app.inputStatistics.query(range: range) {
            [weak self] json in

            guard let self,
                  self.inputQueryGeneration == generation
            else { return }

            self.view?.evaluateJavaScript(
                "window.initInputStats(\(json))",
                completionHandler: nil
            )
        }
    }

    func archiveResult(_ result: [String: Any]) {
        guard loaded, let bytes = try? JSONSerialization.data(withJSONObject: result),
              let json = String(data: bytes, encoding: .utf8) else { return }
        view?.evaluateJavaScript("window.initArchive(\(json))", completionHandler: nil)
    }

    func showPortrait(_ dataURL: String) {
        guard loaded, dataURL.hasPrefix("data:image/png;base64,"),
              let data = try? JSONSerialization.data(withJSONObject: [dataURL]),
              let json = String(data: data, encoding: .utf8) else { return }
        view?.evaluateJavaScript("showPortrait(\(json)[0])", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        refresh()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let app, let body = message.body as? [String: Any] else { return }
        if let save = body["save"] as? [String: Any], let name = save["name"] as? String, let base64 = save["base64"] as? String {
            app.saveToPictures(name: name, base64: base64)
        } else if let request = body["features"] as? [String: Any] {
            guard message.frameInfo.isMainFrame else { return }
            let action = request["action"] as? String ?? "status"
            if action == "set", let raw = request["id"] as? String,
               let id = DeskCatFeature(rawValue: raw), let on = request["enabled"] as? Bool {
                app.setOptionalFeature(id, enabled: on)
            }
            if let bytes = try? JSONSerialization.data(withJSONObject: app.optionalFeatureSnapshot()),
               let json = String(data: bytes, encoding: .utf8) {
                view?.evaluateJavaScript("window.initOptionalFeatures?.(\(json))", completionHandler: nil)
            }
        } else if let action = body["archive"] as? [String: Any] {
            app.archiveController.handle(action)
        } else if let range =
            body["queryInputStats"] as? String {
            queryInputStatistics(range)

        } else if body["refresh"] != nil {
            refresh()
        }
    }
}
