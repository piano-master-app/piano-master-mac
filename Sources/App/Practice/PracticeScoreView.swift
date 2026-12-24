import AppKit
import PracticeKit
import WebKit

/// 练习用的曲谱：带光标、着色、选段。页面与安卓端共用同一份 practice.js。
final class PracticeScoreView: NSView, WKScriptMessageHandler, WKNavigationDelegate {
    private let web: WKWebView
    private let spinner = NSProgressIndicator(), message = label("", .body, .systemRed)
    private let cover = NSView()
    private var ready = false, waiting: [(String, [String: Any])] = []
    var onMeasure: (Int) -> Void = { _ in }
    var isShowing: Bool { cover.isHidden }
    var onReady: () -> Void = {}

    init() {
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(EngraverFiles(), forURLScheme: "pm"); c.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: c)
        super.init(frame: .zero)
        c.userContentController.add(WeakScriptHandler(self), name: "pm")
        web.navigationDelegate = self
        SelfTestHook.keepRendering(web)
        fill(web)
        cover.wantsLayer = true; cover.layer?.backgroundColor = Palette.paper.cgColor
        fill(cover)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.startAnimation(nil)
        for v in [spinner, message] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cover.addSubview(v); v.centerXAnchor.constraint(equalTo: cover.centerXAnchor).isActive = true; v.centerYAnchor.constraint(equalTo: cover.centerYAnchor).isActive = true }
        web.load(URLRequest(url: URL(string: "pm://engraver/practice.html")!))
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ sheet: SheetMusic, _ t: Timeline, fingers: [String: Int], names: [String: String], scale: Int) {
        cover.isHidden = false; spinner.isHidden = false; message.stringValue = ""
        let steps: [String: Any] = ["steps": t.steps.map { $0.notes.map { $0.ids[0] } }, "suggested": Array(fingers.keys), "names": names]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: steps), as: UTF8.self)
        call("given = { xml, steps }; pm.load(scale)", ["xml": sheet.engravingXML(fingers: fingers), "steps": json, "scale": scale])
    }
    func zoom(_ v: Int) { call("pm.zoom(v)", ["v": v]) }
    func run(_ js: String) { if ready { web.evaluateJavaScript(js) } }

    private func call(_ js: String, _ args: [String: Any]) {
        guard ready else { waiting.append((js, args)); return }
        web.callAsyncJavaScript(js, arguments: args, in: nil, in: .page) { r in if case .failure(let e) = r { NSLog("曲谱页面：%@", String(describing: e)) } }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { a.request.url?.scheme == "pm" ? .allow : .cancel }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { ready = false; fail(loc("曲谱显示被系统中断，请关掉窗口重新打开")) }
    private func fail(_ s: String) { cover.isHidden = false; spinner.isHidden = true; message.stringValue = s }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let type = b["type"] as? String else { return }
        switch type {
        case "ready": ready = true; let all = waiting; waiting = []; for (js, a) in all { call(js, a) }
        case "loaded": cover.isHidden = true; onReady()
        case "measure": if let i = b["value"] as? Int { onMeasure(i) }
        case "error": fail(b["value"] as? String ?? loc("曲谱排版失败"))
        default: break
        }
    }
}
