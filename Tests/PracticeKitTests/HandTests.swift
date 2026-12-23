import XCTest
import simd
@testable import PracticeKit

/// 手势动作：客观检查，以及与安卓端共用的核对数据。
final class HandTests: XCTestCase {
    private let content = try! Content.load(from: repo.appendingPathComponent("Resources/content"))
    private let shape = try! HandShape(Data(contentsOf: repo.appendingPathComponent("Resources/hand/shape.json")))
    private static let songs = ["czerny599-36", "scale-C", "ode", "jingle", "elise"]

    private func notes(_ song: String) throws -> [HandNote] { shape.notes(Timeline.of(try content.sheet(song))) }

    /// 每首内置曲目的前六十个音：指定的手指按在对的键上，别的手指不误碰、不交叉，骨头不变长。
    func testFingersLandOnTheRightKeys() throws {
        let songs = try content.songs.map { try notes($0.score) }, lock = NSLock()
        var problems: [String] = []
        DispatchQueue.concurrentPerform(iterations: songs.count) { k in
            let p = HandPerformer(songs[k], shape), name = content.songs[k].title
            func report(_ s: String) { lock.lock(); problems.append("\(name)：\(s)"); lock.unlock() }
            for e in p.events.prefix(60) {
                p.at(e.time)
                let h = e.note.right ? p.right : p.left, i = e.finger - 1, side: Double = e.note.right ? 1 : -1, key = shape.keys[e.note.pitch - 21], x = h.pads[i].x * side
                if !h.tips[i].touch || x < key.limits.0 - 0.5 || x > key.limits.1 + 0.5 || abs(h.pads[i].z - e.touchZ) > 1.5 || abs(p.keys(e.time)[e.note.pitch - 21]) < 0.99 { report("第 \(e.time) 秒没按准") }
                for (h, side) in [(p.left, -1.0), (p.right, 1.0)] {
                    for f in 0..<5 {
                        for j in 0..<3 where abs(simd_length(h.joints[f][j + 1] - h.joints[f][j]) - shape.digits[f].length[j]) > 1e-6 { report("第 \(e.time) 秒骨头变长") }
                        if h.tips[f].touch || h.tips[f].pin > 0.9 { continue }
                        let q = h.pads[f], black = q.z < -52 && shape.keys.contains { $0.black && q.x * side > $0.limits.0 && q.x * side < $0.limits.1 }
                        if q.z < -2, q.z > -148, surface(black, q.z, 0) - (q.y - shape.digits[f].radius) > 1.5 { report("第 \(e.time) 秒 \(f + 1) 指误碰") }
                    }
                    for f in 1..<4 where h.pads[f + 1].x - h.pads[f].x < 2 { report("第 \(e.time) 秒 \(f + 1)、\(f + 2) 指交叉") }
                }
            }
        }
        XCTAssertEqual(problems, [])
    }

    /// 同一时刻的姿势不受之前看过哪里影响：快进、循环、变速都一样。
    func testSeekingGivesTheSamePose() throws {
        let p = HandPerformer(try notes("czerny599-36"), shape)
        p.at(6.3); let first = p.right.joints
        for t in stride(from: 15.0, to: 9, by: -0.13) { p.at(t) }
        p.at(6.3); XCTAssertEqual(first, p.right.joints)
    }

    /// 核对数据由这里生成：TEST_RUNNER_PM_WRITE_HAND=1 时重写 docs/hand-vectors.json，再复制到安卓仓库。
    func testVectors() throws {
        let url = repo.appendingPathComponent("docs/hand-vectors.json"), write = ProcessInfo.processInfo.environment["PM_WRITE_HAND"] == "1"
        func r(_ x: Double) -> Double { (x * 1e6).rounded() / 1e6 }
        func pose(_ h: HandPose) -> [Double] {
            var v = [h.origin, h.elbow].flatMap { [$0.x, $0.y, $0.z] } + h.joints.flatMap { $0 }.flatMap { [$0.x, $0.y, $0.z] }
            for b in h.bones { let q = b.q.vector * (b.q.real < 0 ? -1 : 1); v += [q.x, q.y, q.z, q.w] }
            return v.map(r)
        }
        let made = try Self.songs.map { s -> [String: Any] in
            let n = try notes(s), p = HandPerformer(n, shape), end = min(n.map(\.release).max()! + 1, 24)
            let frames = (0..<20).map { i -> [Any] in let t = r(end * Double(i) / 19); p.at(t); return [t, pose(p.left), pose(p.right), p.keys(t).map(r).enumerated().filter { $0.element != 0 }.map { [Double($0.offset), $0.element] }] }
            return ["song": s, "notes": n.map { [Double($0.pitch), r($0.time), r($0.release), r($0.velocity), $0.right ? 1 : 0, Double($0.finger)] }, "frames": frames]
        }
        if write { try JSONSerialization.data(withJSONObject: made, options: [.sortedKeys]).write(to: url); return }
        XCTAssertNil(difference(try readJSON("docs/hand-vectors.json"), made.map { $0 as [String: Any?] }))
    }
}
