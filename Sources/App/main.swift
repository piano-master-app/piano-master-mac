import AppKit
import PracticeKit

/// 系统会吞掉界面线程上的异常，只留一行看不到原因的日志；这里把原因和位置写出来，便于排查。
final class PianoMasterApp: NSApplication {
    override func reportException(_ e: NSException) {
        FileHandle.standardError.write(Data("异常 \(e.name.rawValue)：\(e.reason ?? "")\n\(e.callStackSymbols.prefix(24).joined(separator: "\n"))\n".utf8))
        super.reportException(e)
    }
}

Language.start()
let app = PianoMasterApp.shared
let delegate = AppDelegate()
app.delegate = delegate
#if DEBUG || SELFTEST
app.setActivationPolicy(SelfTest.isOn ? .accessory : .regular)
#else
app.setActivationPolicy(.regular)
#endif
app.run()
