import AppKit
import ScoreKit
import WebKit

/// 排好版的曲谱。排版由 Resources/engraver 里的 Verovio 完成，不联网。
final class ScorePane: NSView, WKScriptMessageHandler, WKNavigationDelegate {
    private let web: WKWebView
    var onNote: ((String) -> Void)?
    var onMeasure: ((Int?) -> Void)?
    private(set) var zoom: CGFloat = 42

    override init(frame: NSRect) {
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(EngraverFiles(), forURLScheme: "pm")
        c.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: c)
        super.init(frame: frame)
        c.userContentController.add(WeakScriptHandler(self), name: "pm")
        web.navigationDelegate = self
        SelfTestHook.keepRendering(web)
        fill(web)
        web.load(URLRequest(url: URL(string: "pm://engraver/index.html")!))
    }
    required init?(coder: NSCoder) { fatalError() }

    func load(_ xml: String) { call("pm.load(xml)", ["xml": xml]) }

    func state(selected: String?, doubts: [String], wrong: [Int], measure: Int?, reveal: Bool) {
        call("pm.state(s)", ["s": ["selected": selected ?? NSNull(), "doubts": doubts, "wrong": wrong, "measure": measure ?? -1, "reveal": reveal] as [String: Any]])
    }
    func play(_ ids: [String]) { call("pm.play(ids)", ["ids": ids]) }
    func setZoom(_ v: CGFloat) { zoom = min(max(v, 22), 90); call("pm.zoom(v)", ["v": zoom]) }

    private var loaded = false
    private var waiting: [(String, [String: Any])] = []
    private func call(_ js: String, _ args: [String: Any]) {
        guard loaded else { waiting.append((js, args)); return }
        web.callAsyncJavaScript(js, arguments: args, in: nil, in: .page) { r in if case .failure(let e) = r { NSLog("曲谱页面：%@", String(describing: e)) } }
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        loaded = true
        let all = waiting; waiting = []
        for (js, a) in all { call(js, a) }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { a.request.url?.scheme == "pm" ? .allow : .cancel }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded = false; w.reload() }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let type = b["type"] as? String else { return }
        switch type {
        case "note": if let id = b["id"] as? String { onNote?(id) }
        case "measure": let i = b["index"] as? Int ?? -1; onMeasure?(i >= 0 ? i : nil)
        case "error": NSLog("曲谱页面：%@", b["text"] as? String ?? "")
        default: break
        }
    }
}

/// WKUserContentController 会强引用处理者，隔一层避免窗口关掉后放不掉。
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

/// 只提供程序包里 engraver 目录下的文件。
final class EngraverFiles: NSObject, WKURLSchemeHandler {
    private let types = ["html": "text/html", "js": "text/javascript", "css": "text/css", "otf": "font/otf"]
    func webView(_ w: WKWebView, start t: any WKURLSchemeTask) {
        guard let url = t.request.url, let type = types[url.pathExtension],
              let file = Bundle.main.resourceURL?.appendingPathComponent("engraver").appendingPathComponent(url.lastPathComponent), let data = try? Data(contentsOf: file) else {
            t.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        t.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type + (type.hasPrefix("text") ? "; charset=utf-8" : ""), "Content-Length": "\(data.count)"])!)
        t.didReceive(data); t.didFinish()
    }
    func webView(_ w: WKWebView, stop t: any WKURLSchemeTask) {}
}
