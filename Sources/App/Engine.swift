import Foundation
import ScoreKit
import PracticeKit

/// 识谱引擎进程。第一次用时启动，之后一直留着，省去反复载入模型；本程序退出时它随之退出。
@MainActor
final class Engine {
    static let shared = Engine()

    enum Failure: LocalizedError {
        case missing, stopped, notAScore, notExact, failed(String)
        /// 原文，显示时再翻译：替平板识谱失败时，这句话要发给平板。
        var errorDescription: String? {
            switch self {
            case .missing: "找不到识谱引擎，请重新安装 Piano Master"
            case .stopped: "识谱引擎意外退出，请再试一次"
            case .notAScore: "这张照片里没有找到五线谱。检查框选的范围和照片方向，再试一次"
            case .notExact: "这份 PDF 不能直接读"
            case .failed(let m): "识别失败：\(m)"
            }
        }
    }

    private struct Job {
        let progress: (String, Double) -> Void
        let finish: (Result<Message, Error>) -> Void
    }

    private struct Message: Decodable {
        var id: Int?
        var event: String
        var stage: String?
        var value: Double?
        var code: String?
        var message: String?
        var result: Recognition?
        var reading: PDFReading?
    }

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var jobs: [Int: Job] = [:]
    private var next = 0
    private(set) var log = Data()  // 引擎的错误输出，出错时供排查

    func recognize(_ image: URL, progress: @escaping (String, Double) -> Void) async throws -> Recognition {
        guard let r = try await ask(["image": image.path], progress).result else { throw Failure.failed("结果不完整") }
        return r
    }

    /// 直接读制谱软件导出的 PDF。扫描件之类不能直接读的返回 nil。
    func read(pdf: URL, progress: @escaping (String, Double) -> Void) async throws -> PDFReading? {
        do { return try await ask(["pdf": pdf.path], progress).reading } catch Failure.notExact { return nil }
    }

    private func ask(_ request: [String: Any], _ progress: @escaping (String, Double) -> Void) async throws -> Message {
        try start()
        next += 1
        let id = next
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                jobs[id] = Job(progress: progress) { c.resume(with: $0) }
                let line = try! JSONSerialization.data(withJSONObject: request.merging(["id": id]) { $1 })
                input?.write(line + Data([10]))
            }
        } onCancel: {
            // 识别中途停不下来，直接结束进程，下次再启动
            Task { @MainActor in self.stop(CancellationError()) }
        }
    }

    func stop(_ error: Error = Failure.stopped) {
        let p = process
        process = nil; input = nil; buffer = Data()
        p?.terminationHandler = nil
        if p?.isRunning == true { p?.terminate() }
        let waiting = jobs; jobs = [:]
        for j in waiting.values { j.finish(.failure(error)) }
    }

    static var python: URL? {
        let candidates = [
            (Bundle.main.object(forInfoDictionaryKey: "PMEngineDev") as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).appendingPathComponent(".venv/bin/python") },
            Bundle.main.resourceURL?.appendingPathComponent("engine/python/bin/python3"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func start() throws {
        if process?.isRunning == true { return }
        guard let python = Self.python else { throw Failure.missing }
        let p = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.executableURL = python
        // -I：不读环境变量和当前目录里的 Python 设置；-B：不往程序包里写缓存，否则会破坏签名
        p.arguments = ["-I", "-B", "-m", "pm_engine.worker"]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8"]
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            // 必须用主队列而不是 Task：结果分几块到达，Task 不保证先后，会把内容拼乱
            DispatchQueue.main.async { MainActor.assumeIsolated { Engine.shared.receive(d, from: p) } }
        }
        stderr.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { Engine.shared.log = (Engine.shared.log + d).suffix(20_000) } }
        }
        p.terminationHandler = { q in DispatchQueue.main.async { MainActor.assumeIsolated { if Engine.shared.process === q { Engine.shared.stop() } } } }
        try p.run()
        process = p; input = stdin.fileHandleForWriting; buffer = Data(); log = Data()
    }

    private func receive(_ data: Data, from p: Process) {
        guard p === process else { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<end]
            buffer = Data(buffer[(end + 1)...])
            guard let m = try? JSONDecoder().decode(Message.self, from: line) else {
                stop(Failure.failed("引擎返回的内容读不懂"))
                return
            }
            guard let id = m.id, let job = jobs[id] else { continue }
            switch m.event {
            case "progress": job.progress(m.stage ?? "", m.value ?? 0)
            case "result":
                jobs[id] = nil
                job.finish(.success(m))
            default:
                jobs[id] = nil
                job.finish(.failure(m.code == "notAScore" ? Failure.notAScore : m.code == "notExact" ? Failure.notExact : Failure.failed(m.message ?? "未知原因")))
            }
        }
    }
}
