// 钢琴手部动作：由“什么时候、用第几指、按哪个键”算出两只手每个关节的位置。
// 与安卓端 score/hand/HandMotion.kt 逐行对应，改一边必须同时改另一边，再用 docs/hand-vectors 核对。
// 起点是 OpenPiano（MIT，https://github.com/qiao/openpiano）的动作算法，之后按教学需要改过，见 docs/hand-motion.md。
// 单位：毫米、秒。x 向右，y 向上，z 朝弹琴的人；z = 0 是白键前沿，y = 0 是白键表面。左手先按右手算，画的时候再镜像。
import Foundation
import simd

public typealias V3 = SIMD3<Double>
public typealias Q = simd_quatd

func limit(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { max(a, min(x, b)) }
func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
func ease(_ x: Double) -> Double { let t = limit(x); return t * t * (3 - 2 * t) }
func smoother(_ x: Double) -> Double { let t = limit(x); return t * t * t * (t * (t * 6 - 15) + 10) }
func pulse(_ t: Double, _ c: Double, _ w: Double) -> Double { let u = (t - c) / w; return exp(-(u * u)) }
private func sq(_ x: Double) -> Double { x * x }
private func cube(_ x: Double) -> Double { x * x * x }

/// 动作的节奏：先到位、再按下，这是初学者最该看到的。
enum Pace {
    /// 最多提前多久开始移向下一个键；到位后离落键还有多久；悬停在键上方多高。
    static let lead = 0.62, settle = 0.16, hover = 7.0
    /// 松键后多久完全放开；快按下和刚松开时，多长时间内从“抹平的”过渡到“精确的”。
    static let letGo = 0.2, blend = 0.08
}

let KEY_TRAVEL = 0.0454, BALANCE = 222.0
private let home: [Double] = [-54, -28, -5, 17, 39]
private let reaches: [Double] = [112, 160, 174, 165, 146]
private let offsetsBlack: [Double] = [63.5, 75, 82, 77, 68]
private let reachMin: [Double] = [-7, 12, 36, 63, 93]
private let reachMax: [Double] = [-103, -75, -46, -18, 1]
private let fingerY: [Double] = [13.2, 18.6, 19.3, 18.4, 16.5]
private let fingerZ: [Double] = [-110, -158, -171, -161, -133]
private let webFractions: [Double] = [0, 0.36, 0.59, 0.82, 1.0]
/// 弹白键时，闲着的手指最深悬到哪里：刚好在黑键前面。
private let hoverZ: [Double] = [0, -45, -49, -45, -34]

final class Strike {
    let note: HandNote, dark: Bool
    var x: Double, down: Double, up: Double, leave: Double, touchZ = 0.0, center = 0.0
    var time: Double { note.time }
    var release: Double { note.release }
    var finger: Int { note.finger }
    init(_ n: HandNote, _ k: HandShape.Key) {
        note = n; dark = k.black; x = k.x
        down = n.time - mix(0.078, 0.031, n.velocity); up = n.release + 0.049; leave = n.release + 0.018
    }
    /// 琴键按下的程度，0–1。
    func depression(_ t: Double) -> Double {
        if t < down || t > up { return 0 }
        if t < time { return ease((t - down) / (time - down)) }
        if t > release { return 1 - ease((t - release) / (up - release)) }
        return 1
    }
}

func surface(_ dark: Bool, _ z: Double, _ depression: Double) -> Double {
    let a = KEY_TRAVEL * depression
    return ((dark ? 12.5 : 0) + 15 - sin(a) * (z + BALANCE)) / cos(a) - 15
}

private func after(_ n: [Strike], _ t: Double) -> Int {
    var l = 0, r = n.count
    while l < r { let m = (l + r) >> 1; if n[m].time > t { r = m } else { l = m + 1 } }
    return l
}

/// 排好每个音的落键、离键时间，同一根手指、同一个键前后不打架。
func prepare(_ notes: [HandNote], _ data: HandShape) -> [Strike] {
    var byKey: [Int: Strike] = [:], byFinger: [Int: Strike] = [:], out: [Strike] = []
    for note in notes {
        let slot = (note.right ? 10 : 0) + note.finger, other = byKey[note.pitch], before = byFinger[slot], start = note.time
        let n = Strike(note, data.keys[note.pitch - 21])
        if let o = other { n.down = max(n.down, mix(o.release, start, 0.49)); o.up = min(o.up, n.down) }
        if let b = before, b.note.pitch != note.pitch {
            let gap = start - b.release
            n.down = max(n.down, b.release + max(gap * 0.7, gap - max(0.018, gap * 0.223)))
            b.up = min(b.up, b.release + gap * 0.29)
        }
        if let b = before { b.leave = min(b.leave, b.up) }
        if let o = other { o.leave = min(o.leave, o.up) }
        byFinger[slot] = n; byKey[note.pitch] = n; out.append(n)
    }
    return out
}

struct Guide { var position = V3(), pitch = 0.0, yaw = 0.0, roll = 0.0, leap = 0.0, idle = 0.0, wide = 0.0, deep = 0.0 }

private func rotation(_ w: Guide) -> Q {
    Q(angle: w.yaw, axis: V3(0, 1, 0)) * Q(angle: w.pitch, axis: V3(1, 0, 0)) * Q(angle: w.roll, axis: V3(0, 0, 1))
}

private struct Cluster {
    var time = Double.infinity, down = Double.infinity, release = -Double.infinity, leave = -Double.infinity, x = 0.0, low = -Double.infinity, high = Double.infinity, z = 0.0
    var yOffset = 0.0, depth = 0.0, thumb = 0.0, across = 0.0, outer = 0.0, inside = 0.0, wide = 0.0, roll = 0.0
}

private func hermiteSlope(_ tp: Double, _ vp: Double, _ tc: Double, _ vc: Double, _ tn: Double, _ vn: Double, _ flow: Double) -> Double {
    if flow <= 0.001 { return 0 }
    let h0 = tc - tp, h1 = tn - tc
    if h0 <= 1e-4 || h1 <= 1e-4 { return 0 }
    let d0 = (vc - vp) / h0, d1 = (vn - vc) / h1
    if d0 * d1 <= 0 { return 0 }
    let w0 = 2 * h1 + h0, w1 = h1 + 2 * h0
    return (w0 + w1) / (w0 / d0 + w1 / d1) * flow
}
private func evalHermite(_ v0: Double, _ v1: Double, _ m0: Double, _ m1: Double, _ u: Double, _ span: Double) -> Double {
    let u2 = u * u, u3 = u2 * u
    let a = (2 * u3 - 3 * u2 + 1) * v0, b = (u3 - 2 * u2 + u) * m0 * span, c = (-2 * u3 + 3 * u2) * v1, d = (u3 - u2) * m1 * span
    return a + b + c + d
}

/// 一只手要弹的全部音，和手腕随时间走的大致路线。
final class Part {
    let side: Double, all: [Strike], fingers: [[Strike]]
    private var clusters: [Cluster] = []
    private let data: HandShape

    init(_ events: [Strike], right: Bool, _ data: HandShape) {
        self.data = data
        let side: Double = right ? 1 : -1; self.side = side
        let mine = events.filter { $0.note.right == right }; all = mine
        fingers = (1...5).map { f in mine.filter { $0.finger == f } }
        for n in all { n.center = n.x * side - home[n.finger - 1] }
        clusters = buildClusters()
        // 每个音在键上的落点只定一次，按住时不随手腕滑动
        for n in all {
            let landing = phrase(n.time), f = n.finger
            let z = 0.5 * (landing.guide.position.z + phrase(n.release).guide.position.z)
            let natural = limit(reaches[f - 1] - z, f == 1 ? 8 : 36, f == 1 ? 12 : 42.3)
            let deeper = f == 1 ? 0 : limit(83 - z, 0, 28) * 0.77
            let wide = landing.guide.wide
            n.touchZ = -(n.dark ? offsetsBlack[f - 1] + deeper : natural)
            if !n.dark && f != 1 {
                if f == 5 { place(n, mix(limit(natural - 14, 22, 28), 36.5, wide)) } else { place(n, min(f == 3 ? 36.5 : 39.0, natural)) }
            } else if !n.dark {
                let reach = landing.guide.position.x - n.x * side
                n.x -= 1.42 * side * ease((reach - 30) / 38)
                n.touchZ = -mix(4.7, 19.0, wide)
            }
        }
    }

    private func buildClusters() -> [Cluster] {
        var groups: [[Strike]] = []
        for n in all { if let first = groups.last?.first, n.time - first.time < 0.035 { groups[groups.count - 1].append(n) } else { groups.append([n]) } }
        var cs = groups.map { notes -> Cluster in
            var c = Cluster(), sx = 0.0, sw = 0.0, blackW = 0.0, thumb = 0.0, rollSum = 0.0, lo = Double.infinity, hi = -Double.infinity
            for n in notes {
                lo = min(lo, n.x); hi = max(hi, n.x)
                c.time = min(c.time, n.time); c.down = min(c.down, n.down); c.release = max(c.release, n.release); c.leave = max(c.leave, n.leave)
                let w = (n.finger == 1 || n.finger == 5 ? 1.25 : 1.0) * (0.75 + 0.45 * n.note.velocity)
                sx += w * n.center; sw += w
                if n.dark { blackW += w }
                if n.finger == 1 { thumb = max(thumb, n.dark ? 2 : 1) }
                if n.dark && n.finger == 5 { c.outer = 1 }
                if !n.dark && n.finger != 1 { c.inside = 1 }
                rollSum += w * Double(n.finger - 3) * 0.04
                let p = n.x * side
                c.low = max(c.low, p - reachMin[n.finger - 1]); c.high = min(c.high, p - reachMax[n.finger - 1])
            }
            c.wide = ease(((notes.count > 1 ? hi - lo : 0) - 95) / 48)
            let meanX = sx / sw - 4.8 * c.wide
            c.x = c.low <= c.high ? limit(meanX, c.low, c.high) : (c.low + c.high) / 2
            c.depth = blackW / sw; c.across = max(0, thumb - 1)
            c.z = mix(122 - 19 * c.depth - 22 * min(1, thumb), 47, c.across) + 6 * c.wide * (1 - c.across)
            c.thumb = min(1, thumb); c.roll = limit(-rollSum / (sw + 0.002), -0.12, 0.12)
            return c
        }
        // 相邻的落点互相照应，跑动时手腕不会一个音一个音地来回拐
        for _ in 0..<2 {
            var nx = cs.map(\.x), nz = cs.map(\.z)
            for k in cs.indices {
                let cur = cs[k], keep = 1 - 0.65 * cur.wide
                var wx = 1.0, sumX = cur.x, wz = 1.0, sumZ = cur.z
                if k > 0 {
                    let p = cs[k - 1], dt = cur.time - p.time
                    if dt < 0.38 { let w = smoother(1 - dt / 0.38) * 0.28 * keep; sumX += p.x * w; wx += w }
                    if dt < 0.45 { let w = smoother(1 - dt / 0.45) * 0.22 * keep; sumZ += p.z * w; wz += w }
                }
                if k + 1 < cs.count {
                    let n = cs[k + 1], dt = n.time - cur.time
                    if dt < 0.42 { let w = smoother(1 - dt / 0.42) * 0.34 * keep; sumX += n.x * w; wx += w }
                    if dt < 0.5 { let w = smoother(1 - dt / 0.5) * (n.across > 0.5 ? 0.36 : 0.24) * keep; sumZ += n.z * w; wz += w }
                }
                let cand = sumX / wx
                nx[k] = cur.low <= cur.high ? limit(cand, cur.low, cur.high) : (cur.low + cur.high) / 2
                nz[k] = sumZ / wz
            }
            for k in cs.indices { cs[k].x = nx[k]; cs[k].z = nz[k] }
        }
        return cs
    }

    /// 手转向时绕着指尖转：手腕要往旁边让这么多，手指才仍对着各自的键。
    private func swing(_ x: Double) -> Double { 150 * sin(limit((184 - x) * 0.00055, -0.24, 0.25)) }

    /// 让每组音的目标手位等于实际够得到的手位。
    func calibrate(_ sample: (Double) -> V3) {
        let targets = clusters.map { c -> (Double, Double, Double) in
            let base = phrase(c.time).guide.position, landed = sample(c.time)
            var x = landed.x
            for _ in 0..<3 { x = landed.x - swing(x) }
            return (x, landed.z, limit(landed.y - base.y, -12, 12))
        }
        for k in clusters.indices { (clusters[k].x, clusters[k].z, clusters[k].yOffset) = targets[k] }
    }

    func place(_ n: Strike, _ depth: Double) {
        let k = data.keys[n.note.pitch - 21]
        n.touchZ = -depth
        n.x = mix(k.x, (k.stem.0 + k.stem.1) * 0.5, mix(0.45, 1, ease((depth - 42) / 10)))
    }

    /// 长休止时手放到腿上的程度。
    func rest(_ t: Double) -> Double {
        let i = after(all, t), next = i < all.count ? all[i] : nil
        var last = 0.0
        for list in fingers { let k = after(list, t); if k > 0 { last = max(last, list[k - 1].leave) } }
        let nextDown = next?.down ?? .infinity
        let long = smoother((nextDown - last - 3.6) / 1.4)
        if !(long > 0) { return 0 }
        let out = smoother((t - last - 0.35) / 1.35)
        let back = nextDown == .infinity ? 1 : ease((nextDown - t + 0.02) / 1.15)
        return long * out * back
    }

    func phrase(_ t: Double) -> (guide: Guide, recent: [Strike]) {
        let i = after(all, t)
        var recent: [Strike] = [], w = 0.0, accent = 0.0, raise = 0.0
        for j in max(i - 22, 0)..<max(min(all.count, i + 21), max(i - 22, 0)) {
            let n = all[j]
            if n.time > t + 1.05 { break }
            let dt = max(0, n.down - t, t - n.leave), v = n.note.velocity
            w += (0.75 + 0.45 * v) * pulse(dt, 0, 0.38)
            if dt < 0.35 {
                recent.append(n)
                accent = max(accent, pulse(t, n.time + 0.021, 0.102) * (0.4 + v))
                raise = max(raise, pulse(t, n.time - 0.105, 0.106) * (0.36 + v))
            }
        }
        var l = 0, r = clusters.count
        while l < r { let m = (l + r) >> 1; if clusters[m].time > t { r = m } else { l = m + 1 } }
        let prev = l > 0 ? clusters[l - 1] : nil, next = l < clusters.count ? clusters[l] : nil
        var c = Cluster(); c.x = 159; c.z = 122
        var leap = 0.0, floatArc = 0.0
        if let prev, let next {
            let freeGap = next.down - prev.leave, holdDur = prev.leave - prev.time, stepDur = next.time - prev.time
            let waitHold = smoother((holdDur - 0.55) / 0.45) * smoother(freeGap / 0.14)
            let tStart = mix(prev.time, max(prev.time, prev.leave - 0.12), waitHold), tEnd = max(tStart + 0.04, next.time), span = tEnd - tStart
            let u = limit((t - tStart) / span)
            let prev2 = l >= 2 ? clusters[l - 2] : nil, next2 = l + 1 < clusters.count ? clusters[l + 1] : nil
            let flow0 = prev2 != nil && waitHold < 0.85 ? (1 - waitHold) * smoother((0.85 - max(stepDur, prev.time - prev2!.time)) / 0.45) : 0
            let flow1 = next2 != nil && waitHold < 0.85 ? (1 - waitHold) * smoother((0.85 - max(stepDur, next2!.time - next.time)) / 0.45) : 0
            let detach = smoother((freeGap - 0.5) / 0.45) * (1 - waitHold) * (1 - max(flow0, flow1))
            let prep = min(span, limit(0.24 + abs(next.x - prev.x) * 0.00075, 0.24, 0.46))
            let uPrep = smoother((t - (tEnd - prep)) / max(0.06, prep))
            let s = mix(smoother(u), 0.18 * smoother(u) + 0.82 * uPrep, detach), blend = max(flow0, flow1) * (1 - detach)
            c.x = mix(prev.x, next.x, s); c.z = mix(prev.z, next.z, s)
            if blend > 0.001 {
                let mx0 = prev2.map { hermiteSlope($0.time, $0.x, prev.time, prev.x, next.time, next.x, flow0) } ?? 0
                let mx1 = next2.map { hermiteSlope(prev.time, prev.x, next.time, next.x, $0.time, $0.x, flow1) } ?? 0
                let mz0 = prev2.map { hermiteSlope($0.time, $0.z, prev.time, prev.z, next.time, next.z, flow0) } ?? 0
                let mz1 = next2.map { hermiteSlope(prev.time, prev.z, next.time, next.z, $0.time, $0.z, flow1) } ?? 0
                c.x = mix(c.x, evalHermite(prev.x, next.x, mx0, mx1, u, span), blend)
                c.z = mix(c.z, evalHermite(prev.z, next.z, mz0, mz1, u, span), blend)
            }
            c.yOffset = mix(prev.yOffset, next.yOffset, s); c.depth = mix(prev.depth, next.depth, s); c.thumb = mix(prev.thumb, next.thumb, s)
            c.across = mix(prev.across, next.across, s); c.outer = mix(prev.outer, next.outer, s); c.inside = mix(prev.inside, next.inside, s)
            let drift = abs(prev.x - next.x), rapid = ease((drift - 55) / 55) * (1 - ease((stepDur - 0.14) / 0.18)) * 0.35
            c.wide = max(mix(prev.wide, next.wide, s), rapid); c.roll = mix(prev.roll, next.roll, s)
            if freeGap > 0.02 {
                let airU = limit((t - prev.leave) / max(0.04, next.down - prev.leave)), arc = sq(sin(airU * .pi))
                leap = min(26, max(0, drift - 42) * 0.132) * smoother(freeGap / 0.08) * arc
                floatArc = smoother((freeGap - 0.35) / 0.85) * arc
            }
        } else if let only = next ?? prev { c = only }

        // 手腕要够得着所有正按着的键
        var x = c.x, z = c.z, low = -Double.infinity, high = Double.infinity, wide = c.wide
        for n in recent {
            let gap = max(n.down - t, t - n.release, 0), p = n.x * side, move = sq(gap * 1.6) * 1000
            low = max(low, p - reachMin[n.finger - 1] - move); high = min(high, p - reachMax[n.finger - 1] + move)
        }
        if low.isFinite { x = low <= high ? limit(x, low, high) : (low + high) / 2 }
        if recent.count > 1 {
            var a = Double.infinity, b = -Double.infinity
            for n in recent where n.down - t < 0.1 && t - n.leave < 0.1 { a = min(a, n.x); b = max(b, n.x) }
            if b > a { wide = max(wide, ease((b - a - 95) / 48)) }
        }
        let ext = c.outer * (1 - 0.9 * c.across)
        var y = 51.4 - 6.5 * wide + c.yOffset + 3.6 * c.depth + 3 * ext * c.inside
        y += 2.6 * raise - 2.6 * accent
        y += floatArc * 4.5 + leap - 5 * c.across
        z += floatArc * 3.5
        var g = Guide(position: V3(x + swing(x), y, z))
        g.idle = 1 - smoother(w / 0.55); g.leap = leap; g.wide = wide; g.deep = c.depth
        g.roll = (c.roll - 0.238 * ext - 0.105 * c.thumb * (1 - c.across)) * (1 - 0.35 * wide)
        g.pitch = 0.016 + 0.034 * raise - 0.021 * accent
        g.pitch += 0.05 * c.across + 0.099 * c.thumb + 0.072 * ext * c.inside
        g.yaw = limit((184 - x) * 0.00055, -0.24, 0.25) - 0.16 * c.across
        return (g, recent)
    }
}

public struct Tip { public var pos: V3, pin: Double; var event: Strike?; public var touch: Bool; var fixed: Bool { touch || pin >= 0.999 } }
/// 一节骨头：先转 q 再移 t。
public struct Bone { public var q = Q(ix: 0, iy: 0, iz: 0, r: 1), t = V3() }

private func fromUnit(_ a: V3, _ b: V3) -> Q {
    var r = simd_dot(a, b) + 1, v: V3
    if r < 1e-8 { r = 0; v = abs(a.x) > abs(a.z) ? V3(-a.y, a.x, 0) : V3(0, -a.z, a.y) } else { v = simd_cross(a, b) }
    return Q(vector: simd_normalize(SIMD4(v, r)))
}
private func bone(_ source: V3, _ target: V3, _ q: Q) -> Bone { Bone(q: q, t: target - q.act(source)) }

/// 由指尖到指根的距离，反推三节手指各弯多少。骨头长度始终不变。
private func flex(_ l: [Double], _ distance: Double, _ thumb: Bool, _ flat: Double) -> [Double] {
    let a = l[0], b = l[1], c = l[2], ratio = thumb ? 0.47 : mix(0.35, 0.23, flat)
    var lo = 0.0, hi = thumb ? 1.42 : 1.94
    let r = distance * distance - a * a - b * b - c * c
    for _ in 0..<12 {
        let g = (lo + hi) * 0.5
        let v = 2 * (a * b * cos(g) + b * c * cos(ratio * g) + a * c * cos((1 + ratio) * g))
        if v > r { lo = g } else { hi = g }
    }
    let v = (lo + hi) * 0.5, w = (1 + ratio) * v
    let start = atan2(b * sin(v) + c * sin(w), a + b * cos(v) + c * cos(w))
    return [start, start - v, start - w]
}

public final class HandPose {
    /// 17 节骨头：手掌、五指各三节（拇指在前）、前臂。joints 是每根手指的四个关节，pads 是指腹。
    public internal(set) var bones = [Bone](repeating: Bone(), count: 17), pads = [V3](repeating: V3(), count: 5), joints = [[V3]](repeating: [V3](repeating: V3(), count: 4), count: 5)
    public internal(set) var origin = V3(), elbow = V3(), tips: [Tip] = [], rot = Q(ix: 0, iy: 0, iz: 0, r: 1)
}

extension HandPose {
    /// 从 eye 看过去，finger 指尖附近的 p 有没有被这只手挡住。p、eye 是这只手自己的坐标（左手要先镜像）；看另一只手时 finger 给 -1。
    public func hides(_ p: V3, from eye: V3, finger: Int) -> Bool {
        let away = simd_normalize(eye - p), start = p + away * 13
        func near(_ a: V3, _ b: V3, _ radius: Double) -> Bool {
            // 视线（射线）到骨头（线段）的最近距离
            let u = b - a, w = start - a, uu = simd_dot(u, u), ud = simd_dot(u, away), uw = simd_dot(u, w), dw = simd_dot(away, w), k = uu - ud * ud
            var s = k > 1e-9 ? limit((uw - ud * dw) / k) : 0
            var t = s * ud - dw
            if t < 0 { t = 0; s = limit(uw / uu) }
            return simd_length(a + u * s - start - away * t) < radius
        }
        for f in 0..<5 {
            if near(origin, joints[f][0], 13) { return true }
            for j in 0..<(f == finger ? 1 : 3) where near(joints[f][j], joints[f][j + 1], 7.5) { return true }
        }
        return false
    }
}

/// 两只手。at(t) 只取决于 t：快进、慢放、循环，同一时刻的姿势都一样。
public final class HandPerformer {
    public let left = HandPose(), right = HandPose()
    let events: [Strike]
    private(set) var lean = 0.0
    private let parts: [Part], data: HandShape, digits: [HandShape.Digit]
    private var knots: [[Int: Guide]] = [[:], [:]], gestures: [Int: [Target]] = [:], sway: [Int: Double] = [:]
    private struct Target { var origin = V3(), pads = [V3](repeating: V3(), count: 5) }
    private var finals: [Int: [Target]] = [:]

    public init(_ notes: [HandNote], _ data: HandShape) {
        self.data = data; digits = data.digits
        let e = prepare(notes, data); events = e
        parts = [false, true].map { Part(e, right: $0, data) }
        for p in parts { settle(p); p.calibrate { steer(p, $0).position } }
    }

    /// 每个键按下的程度和颜色：正数右手，负数左手。
    public func keys(_ t: Double) -> [Double] {
        var out = [Double](repeating: 0, count: 88)
        for n in events where t >= n.down && t <= n.up { let d = n.depression(t), i = n.note.pitch - 21; if d > abs(out[i]) { out[i] = n.note.right ? d : -d } }
        return out
    }

    /// 快要按的键，越近数值越大（0–1），正数右手、负数左手。
    public func upcoming(_ t: Double) -> [Double] {
        var out = [Double](repeating: 0, count: 88)
        for n in events where n.time > t && n.time - t < Pace.lead { let v = 1 - (n.time - t) / Pace.lead, i = n.note.pitch - 21; if v > abs(out[i]) { out[i] = n.note.right ? v : -v } }
        return out
    }

    // MARK: 手指

    private func exact(_ n: Strike, _ t: Double, _ side: Double) -> V3 { V3(n.x * side, surface(n.dark, n.touchZ, n.depression(t)) + digits[n.finger - 1].radius, n.touchZ) }

    private func goal(_ t: Double, _ part: Part, _ i: Int, _ wrist: Guide, _ q: Q) -> Tip {
        let notes = part.fingers[i], k = after(notes, t), prev = k > 0 ? notes[k - 1] : nil, next = k < notes.count ? notes[k] : nil, side = part.side
        let homeX = i >= 1 && i <= 3 ? home[i] * (1 + 0.18 * wrist.wide) : home[i]
        var neutral = q.act(V3(homeX, 0, fingerZ[i])) + wrist.position
        neutral.y = fingerY[i] + wrist.idle * 10 + wrist.leap + limit(wrist.position.y - 51, -3, 4)
        let a = prev.map { t - $0.leave } ?? .infinity, b = next.map { $0.down - t } ?? .infinity
        if a <= 0 || b <= 0 { let n = b <= 0 ? next! : prev!; return Tip(pos: exact(n, t, side), pin: 1, event: n, touch: true) }
        // 刚松开的键先抬起来；同一个键马上再弹一次，就只抬一下，不离开
        let holding = 1 - smoother(a / Pace.letGo), stay = prev != nil && prev?.note.pitch == next?.note.pitch ? 1 - smoother((a + b - 0.3) / 0.5) : 0
        var from = neutral
        if let prev { from = mix(exact(prev, t, side), neutral, (1 - holding) * (1 - stay)); from.y += 5 * sin(.pi * limit(a / Pace.letGo)) }
        guard let next, b < Pace.lead else { return Tip(pos: from, pin: 0.9999 * holding, event: holding > 0 ? prev : nil, touch: false) }
        // 再平着移到下一个键上方，悬停，最后一刻落下
        let lead = min(Pace.lead, a + b), settle = min(Pace.settle, lead * 0.35), target = exact(next, t, side)
        let over = 1 - smoother((b - settle) / max(0.05, lead - settle)), drop = 1 - smoother(b / settle), arc = sin(.pi * over)
        var p = mix(from, target, over)
        p.y = mix(from.y, target.y + Pace.hover * (1 - drop), over) + arc * min(i == 0 ? 5 : 12, 3 + abs(from.x - target.x) * 0.09)
        // 拇指从手掌下面穿过去时贴着键面走，黑键旁边先往外让
        if i == 0 { p.z += arc * (next.dark || prev?.dark == true ? 26 : 6) }
        let coming = 0.94 * over + 0.0599 * drop, leaving = 0.9999 * holding
        return Tip(pos: p, pin: max(coming, leaving, 0.985 * stay), event: leaving > coming ? prev : next, touch: false)
    }

    /// 除拇指外，手指左右顺序不能交叉。
    private func uncross(_ tips: inout [Tip], _ wide: Double, _ passes: Int) {
        func push(_ i: Int, _ j: Int, _ gap: Double) {
            let d = gap - (tips[j].pos.x - tips[i].pos.x)
            if d <= 0 { return }
            let fa = tips[i].fixed ? 0 : 1 - tips[i].pin, fb = tips[j].fixed ? 0 : 1 - tips[j].pin, s = fa + fb
            if s < 1e-5 { return }
            tips[i].pos.x -= d / s * fa; tips[j].pos.x += d / s * fb
        }
        for k in 0..<passes {
            for step in 1..<4 {
                let i = k % 2 == 0 ? step : 4 - step, base = i == 3 ? mix(19.0, 21.0, wide) : mix(19.5, 22.0, wide)
                push(i, i + 1, max(i == 3 ? 16.0 : 17.0, base - limit(abs(tips[i].pos.z - tips[i + 1].pos.z) - 5, 0, 10) * 0.35))
            }
            for i in 1..<4 { for j in stride(from: i + 2, through: 4, by: 1) { push(i, j, Double(j - i) * 16) } }
        }
    }

    private func open(_ tips: inout [Tip], _ wide: Double) {
        uncross(&tips, wide, 3)
        for _ in 0..<3 {
            var pulls = [0.0, 0, 0, 0, 0]
            for i in 1..<4 {
                let excess = tips[i + 1].pos.x - tips[i].pos.x - (i == 3 ? mix(23.5, 32, wide) : mix(24, 40, wide))
                if excess <= 0 { continue }
                let fa = tips[i].fixed ? 0 : pow(1 - tips[i].pin, 1.35), fb = tips[i + 1].fixed ? 0 : pow(1 - tips[i + 1].pin, 1.35)
                if fa + fb < 1e-4 { continue }
                let wa = i == 3 ? fa * 1.35 : fa, pull = 0.65 * excess / max(0.25, wa + fb)
                pulls[i] += pull * wa; pulls[i + 1] -= pull * fb
            }
            for i in 0..<5 { tips[i].pos.x += pulls[i] }
            uncross(&tips, wide, 1)
        }
        // 无名指和小指的筋连在一起，小指伸远时无名指会跟着
        if !tips[3].touch, tips[3].pin < 0.72, tips[4].pos.x - tips[2].pos.x > 30 {
            let free = 1 - tips[3].pin
            tips[3].pos.x = mix(tips[3].pos.x, mix(tips[2].pos.x, tips[4].pos.x, 0.57), free * 0.62)
            let k = free * max(tips[4].pin, 0.25) * 0.22
            if k > 0.005 {
                tips[3].pos.y = max(digits[3].radius + 2, mix(tips[3].pos.y, mix(tips[2].pos.y, tips[4].pos.y, 0.57), k))
                tips[3].pos.z = mix(tips[3].pos.z, mix(tips[2].pos.z, tips[4].pos.z, 0.57), k)
            }
            uncross(&tips, wide, 2)
        }
        // 只有拇指可以从别的手指下面过
        if !tips[0].fixed {
            for i in 1...2 {
                let tuck = ease((47 - (tips[i].pos.x - tips[0].pos.x)) / 50) * ease((1 - tips[0].pin) * 1.18)
                tips[0].pos.z += tuck * limit(tips[i].pos.z + 29 - tips[0].pos.z, 0, 57)
            }
        }
    }

    private func trace(_ i: Int, _ tip: Tip, _ points: inout [V3], _ q: Q) {
        let d = digits[i]
        var dir = tip.pos - points[0], up: V3
        let distance = simd_length(dir)
        dir = distance < 0.001 ? V3(0, -1, 0) : dir / distance
        let flat = i == 0 ? 0 : ease((distance / d.reach - 0.88) / 0.09) * (i == 4 ? max(0.35, tip.pin) : tip.pin)
        if i == 0 {
            let curl = ease((1 - tip.pin) * 3.22)
            up = V3(-0.89, 0.82 - curl * 0.39, -0.31 + curl * 0.76)
            up = simd_normalize(up - dir * simd_dot(up, dir))
        } else {
            let right = q.act(V3(1, 0, 0)), sag = simd_cross(right, dir)
            if simd_length_squared(sag) > 0.01 && sag.y > 0.25 { up = simd_normalize(sag) } else {
                up = q.act(V3(limit(simd_dot(dir, right) * 0.18, -0.08, 0.08), 1, -1.35))
                up = simd_normalize(up - dir * simd_dot(up, dir))
            }
        }
        let bend = flex(d.length, distance, i == 0, flat)
        for j in 0..<3 { points[j + 1] = points[j] + dir * (cos(bend[j]) * d.length[j]) + up * (sin(bend[j]) * d.length[j]) }
    }

    /// 指节上的取样点：s 从指根数，单数是两个关节的中点。
    private func knuckle(_ p: [V3], _ s: Int) -> V3 { s % 2 == 0 ? p[s >> 1] : mix(p[s >> 1], p[(s >> 1) + 1], 0.5) }

    private func shove(_ tip: inout Tip, _ i: Int, _ offset: V3) {
        var o = offset
        if simd_length_squared(o) < 0.0001 { return }
        let ground = mix(digits[i].radius + 1, 21.8, ease((-tip.pos.z - 41) / 17))
        if o.y < 0 { o.y = max(o.y, min(0, ground - tip.pos.y)) }
        if o.z < 0 && tip.pos.y < ground + 2 { o.z *= ease((tip.pos.z + 57) / 16) }
        tip.pos += o
    }

    /// 闲着的手指让开按着的手指，不互相穿过。
    private func avoid(_ tips: inout [Tip], _ joints: inout [[V3]], _ q: Q, _ wide: Double) {
        let freedom = tips.map { $0.fixed ? 0 : ease((1 - $0.pin) * 5.6) }
        for _ in 0..<4 {
            var changed = false, offsets = [V3](repeating: V3(), count: 5)
            for i in 0..<5 { trace(i, tips[i], &joints[i], q) }
            for i in 0..<4 { for j in (i + 1)..<5 {
                let total = freedom[i] + freedom[j]
                if total < 0.001 { continue }
                var largest = 0.0, best = V3()
                for s in 2...6 {
                    let a = knuckle(joints[i], s), ra = (i == 0 ? 10.1 : 8.7) - Double(s - 2) * 0.36
                    for r in 2...6 {
                        let delta = knuckle(joints[j], r) - a, radius = ra + (j == 4 ? 7.5 : 8.68) - Double(r - 2) * 0.35, dsq = simd_length_squared(delta)
                        if dsq > radius * radius { continue }
                        let len = dsq.squareRoot()
                        if radius - len <= largest { continue }
                        largest = radius - len
                        best = simd_normalize(len < 0.01 ? V3(1, 0, 0) : delta)
                        if i >= 1 && best.x < 0.32 { best.x = 0.32; best = simd_normalize(best) }
                    }
                }
                if largest < 0.01 { continue }
                let strength = min(5, largest * 0.79) / max(1, total)
                offsets[i] -= best * (strength * freedom[i]); offsets[j] += best * (strength * freedom[j]); changed = true
            } }
            if !changed { break }
            for i in 0..<5 { shove(&tips[i], i, offsets[i]) }
            uncross(&tips, wide, 2)
        }
        for i in 0..<5 { trace(i, tips[i], &joints[i], q) }
    }

    private func reach(_ origin: inout V3, _ roots: [V3], _ tips: [Tip]) {
        for round in 0..<8 { for j in 0..<5 {
            let i = round % 2 == 0 ? j : 4 - j, tip = tips[i]
            if tip.pin < 0.45 || (round > 3 && !tip.touch) { continue }
            var delta = tip.pos - roots[i] - origin
            let n = simd_length(delta), d = digits[i].reach
            if n < 0.01 { continue }
            let over = n - limit(n, d * (i == 0 ? 0.684 : 0.49), d * 0.993)
            if over == 0 { continue }
            if over < 0 { delta.y *= 0.35; if delta.z > 0 { delta.z = -delta.z * 0.5 } }
            origin += delta * (pow(tip.pin, 8) * over / n)
            origin.y = max(origin.y, 33.2)
        } }
    }

    private func clampFree(_ tips: inout [Tip], _ origin: V3, _ roots: [V3], _ wide: Double) {
        for i in 1...3 where !tips[i].touch && tips[i].pin < 0.25 {
            let start = origin + roots[i], reach = digits[i].reach, maxLat = reach * 0.78, dx = tips[i].pos.x - start.x
            if abs(dx) > maxLat {
                let lo = tips[i - 1].pos.x + 15.2, hi = tips[i + 1].pos.x - 15.2
                if lo <= hi { tips[i].pos.x = limit(start.x + (dx > 0 ? maxLat : -maxLat), lo, hi) }
            }
            let cur = tips[i].pos - start, len = simd_length(cur), maxLen = reach * 0.94
            if len > maxLen {
                let target = mix(len, maxLen, 1 - tips[i].pin / 0.25), remain = max(0.06 * target * target, target * target - cur.x * cur.x), yz = hypot(cur.y, cur.z)
                if yz > 0.01 { let s = min(1, remain.squareRoot() / yz); tips[i].pos.y = start.y + cur.y * s; tips[i].pos.z = start.z + cur.z * s }
                let total = simd_length(tips[i].pos - start)
                if total > target { tips[i].pos = start + (tips[i].pos - start) * (target / total) }
            }
        }
        uncross(&tips, wide, 1)
    }

    // MARK: 手腕

    /// 手腕往够得着的方向修正。
    private func steer(_ part: Part, _ t: Double) -> Guide {
        var (wrist, recent) = part.phrase(t)
        let q = rotation(wrist)
        var origin = wrist.position, anchors: [(point: V3, far: Double, near: Double, weight: Double)] = []
        for n in recent {
            let dt = max(n.down - t, t - n.leave, 0)
            if dt > 0.26 { continue }
            let i = n.finger - 1, r = digits[i].reach
            anchors.append((exact(n, t, part.side) - q.act(digits[i].joints[0]), r * (i == 0 ? 0.95 : 0.939) + dt * (143 + 4250 * dt), r * (i == 0 ? 0.684 : 0.49) - dt * 180, smoother(1 - dt / 0.26)))
        }
        for round in 0..<6 { for k in anchors.indices {
            let a = anchors[round % 2 == 1 ? k : anchors.count - 1 - k]
            var v = a.point - origin
            let n = simd_length(v)
            if n < 0.01 { continue }
            if n > a.far { v.y *= 0.385; origin += v * (a.weight * (n - a.far) / n); origin.y = max(36.5, origin.y) }
            else if n < a.near { v.y *= 0.28; if v.z > 0 { v.z = -v.z * 0.5 }; origin += v * (a.weight * 0.75 * (n - a.near) / n); origin.y = max(36.5, origin.y) }
        } }
        wrist.position = origin; recent = []
        return wrist
    }

    /// 白键上的落点往里挪一点，手指不至于竖着戳键。
    private func settle(_ part: Part) {
        for n in part.all where !n.dark && n.finger != 1 {
            let d = digits[n.finger - 1]
            var knuckle = V3()
            for t in [n.time, n.release] { let w = steer(part, t); knuckle += (rotation(w).act(d.joints[0]) + w.position) * 0.5 }
            let height = knuckle.y - d.radius, used = height * height + sq(n.x * part.side - knuckle.x)
            let long = max(0, sq(d.reach * 0.93) - used).squareRoot(), upright = max(0, sq(height / 1.15) - (used - height * height)).squareRoot()
            let deepest = mix(112, 48, ease((abs(n.x * part.side - knuckle.x) - 14) / 18))
            part.place(n, limit(min(upright, long) - knuckle.z, -n.touchZ, max(-n.touchZ, deepest)))
        }
    }

    private func path(_ k: Int, _ t: Double) -> Guide {
        let i = Int((t * 40).rounded(.down)), u = t * 40 - Double(i), s = 1 - u
        let spline = [cube(s), 3 * cube(u) - 6 * u * u + 4, 3 * cube(s) - 6 * s * s + 4, cube(u)], binomial: [Double] = [1, 4, 6, 4, 1]
        var out = Guide()
        for j in 0..<8 {
            var w = 0.0
            for m in max(0, j - 4)...min(3, j) { w += spline[m] * binomial[j - m] / 96 }
            let f = i + j - 3, p: Guide
            if let c = knots[k][f] { p = c } else { p = steer(parts[k], Double(f) / 40); if knots[k].count >= 256 { knots[k].removeAll() }; knots[k][f] = p }
            out.position += p.position * w; out.pitch += p.pitch * w; out.yaw += p.yaw * w; out.roll += p.roll * w; out.leap += p.leap * w; out.idle += p.idle * w; out.wide += p.wide * w; out.deep += p.deep * w
        }
        return out
    }

    private func withdraw(_ h: inout Guide, _ rest: Double) {
        if rest <= 0 { return }
        let s = smoother(rest)
        h.position = V3(mix(h.position.x, 133, s), mix(h.position.y, 58, s) + 14 * sin(rest * .pi), mix(h.position.z, 355, smoother(limit(rest * 1.22))))
        h.pitch = mix(h.pitch, -0.086, s); h.yaw = mix(h.yaw, 0.153, s); h.roll = mix(h.roll, -0.132, s); h.leap *= 1 - s
    }

    private func guides(_ t: Double) -> (Guide, Guide, [Double]) {
        var l = path(0, t), r = path(1, t)
        let lap = parts.map { $0.rest(t) }
        withdraw(&l, lap[0]); withdraw(&r, lap[1])
        // 两手靠近时互相让开
        let onKeys = (1 - ease((lap[0] - 0.45) / 0.35)) * (1 - ease((lap[1] - 0.45) / 0.35)), zNear = 1 - ease((abs(l.position.z - r.position.z) - 85) / 95), distance = l.position.x + r.position.x
        if onKeys > 0.001 && zNear > 0.001 && distance < 138 {
            let le = (1 - l.idle) * (1 - lap[0]), re = (1 - r.idle) * (1 - lap[1]), ls = 0.5 + 0.32 * tanh((re - le) * 2.5), rs = 1 - ls
            let push = limit((138 - distance) * onKeys * zNear, 0, 72)
            l.position.x += push * ls; r.position.x += push * rs; l.yaw -= push * ls * 0.0024; r.yaw -= push * rs * 0.0024
            let cross = ease((118 - distance) / 68) * onKeys * zNear
            if cross > 0.001 {
                let bias = re - le + 0.18 + limit((l.position.y - r.position.y) * 0.012, -0.12, 0.12), lo = 0.5 + 0.5 * tanh(bias * 4.5), ro = 1 - lo
                let nl = max(0, r.position.y + 44 - l.position.y) * cross, nr = max(0, l.position.y + 44 - r.position.y) * cross
                l.position.y += nl * lo; r.position.y += nr * ro
                l.position.z += cross * 26 * lo * (1 - le); r.position.z += cross * 26 * ro * (1 - re)
            }
        }
        return (l, r, lap)
    }

    // MARK: 先估一遍两手的姿势，再在时间上抹平

    private struct Draft { var origin: V3, tips: [Tip], joints: [[V3]], rot: Q }

    private func draft(_ t: Double, _ part: Part, _ wrist: Guide) -> Draft {
        let q = rotation(wrist), roots = digits.map { q.act($0.joints[0]) }
        var origin = wrist.position, tips = (0..<5).map { goal(t, part, $0, wrist, q) }, joints = [[V3]](repeating: [V3](repeating: V3(), count: 4), count: 5)
        reach(&origin, roots, tips)
        let shift = origin - wrist.position, active = (0..<5).filter { tips[$0].touch || tips[$0].pin >= 0.92 }
        for i in 0..<5 where !tips[i].touch && tips[i].pin > 0 && tips[i].pin < 0.92 {
            var fade = 1.0
            for k in active {
                if let a = tips[i].event, let b = tips[k].event, max(a.down, b.down) <= min(a.leave, b.leave) + 0.015 { continue }
                let sep = abs(tips[i].pos.x - tips[k].pos.x)
                if sep > 136 { fade = min(fade, 1 - ease((sep - 136) / 36)) }
            }
            tips[i].pin *= fade
        }
        let anchored = tips.map { tip in tip.touch || (tip.pin >= 0.42 && (tip.event.map { t <= $0.leave + 0.05 } ?? true) && abs(tip.pos.x - origin.x) <= 98) }
        var spanMax = 0.0
        for l in 0..<4 where anchored[l] { for r in (l + 1)...4 where anchored[r] {
            let span = tips[r].pos.x - tips[l].pos.x
            if span > 172 { continue }
            var overlap = tips[l].touch && tips[r].touch
            if let a = tips[l].event, let b = tips[r].event { overlap = overlap || max(a.down, b.down) <= min(a.leave, b.leave) + 0.035 } else { overlap = true }
            if overlap { spanMax = max(spanMax, span) }
        } }
        let outer = tips[4].pos.x - tips[0].pos.x
        if outer <= 172 && tips[0].pin >= 0.35 && tips[4].pin >= 0.35 { spanMax = max(spanMax, outer) }
        let spread = max(wrist.wide, ease((spanMax - 98) / 48))
        let closed: [Double] = [-34, -6, 0.7, 4, 10], opened: [Double] = [-35, -13, 2, 17, 27], starts = roots.map { $0 + origin }
        let baseX = (0..<5).map { starts[$0].x + mix(closed[$0], opened[$0], spread) + wrist.yaw * fingerZ[$0] * 0.35 }
        let anchorX = (0..<5).map { i in anchored[i] ? tips[i].pos.x : i == 0 ? min(tips[i].pos.x, baseX[0]) : i == 4 ? max(tips[i].pos.x, baseX[4]) : baseX[i] }
        let hasLeft = anchored[0] || spread > 0.08, hasRight = anchored[4] || spread > 0.08
        for i in 0..<5 where !tips[i].touch {
            tips[i].pos += shift * (1 - tips[i].pin)
            var targetX = baseX[i]
            if i >= 1 {
                let li = stride(from: i - 1, through: 0, by: -1).first { anchored[$0] || ($0 == 0 && hasLeft) } ?? -1
                let ri = i == 4 ? -1 : stride(from: i + 1, through: 4, by: 1).first { anchored[$0] || ($0 == 4 && hasRight) } ?? -1
                var slot = baseX[i]
                if li >= 0, ri >= 0, anchorX[ri] - anchorX[li] > Double(ri - li) * 18, anchorX[ri] - anchorX[li] <= 172 {
                    slot = mix(anchorX[li], anchorX[ri], (webFractions[i] - webFractions[li]) / (webFractions[ri] - webFractions[li]))
                } else if li >= 1 { slot = max(baseX[i], anchorX[li] + Double(i - li) * mix(22, 23.5, spread)) }
                else if ri >= 0 && ri <= 3 { slot = min(baseX[i], anchorX[ri] - Double(ri - i) * mix(22, 23.5, spread)) }
                let half = digits[i].reach * 0.55
                targetX = mix(baseX[i], limit(limit(slot, baseX[i] - 25, baseX[i] + 27), starts[i].x - half, starts[i].x + half), 0.78)
            }
            tips[i].pos.x = mix(tips[i].pos.x, targetX, pow(1 - tips[i].pin, 1.08))
        }
        open(&tips, spread)
        for i in 0..<5 where !tips[i].touch {
            let start = starts[i], pin = tips[i].pin, high = ease((-tips[i].pos.z - 43) / 17)
            tips[i].pos.y = min(tips[i].pos.y, max(23, start.y - (i == 0 ? 6 : 16)))
            let floor = mix(digits[i].radius + 2, 22, high)
            tips[i].pos.y = max(tips[i].pos.y, mix(tips[i].pos.y, floor, ease((1 - pin) * 5)))
            let flank = i >= 1 && i <= 3 ? 0.5 * ((tips[i - 1].touch ? 1 : 0) + (tips[i + 1].touch ? 1 : 0)) : 0
            let share = [0.918, 0.898, 0.91, 0.9, 0.915][i]
            let l = digits[i].reach * (i == 0 ? share : mix(share - ease(wrist.leap / 18) * 0.022, i == 4 ? 0.946 : 0.924, spread * (1 - flank * 0.65)))
            let x = tips[i].pos.x - start.x, spanY = max(0.04 * l * l, l * l * 0.92 - x * x).squareRoot()
            if abs(tips[i].pos.y - start.y) > spanY { tips[i].pos.y = start.y - min(start.y - tips[i].pos.y, spanY) }
            let y = tips[i].pos.y - start.y, forward = max(l * l - x * x - y * y, 0.015 * l * l).squareRoot()
            // 弹白键时闲着的手指弯起来，悬在白键上方，不伸到黑键中间去
            let rest = i == 0 ? start.z - forward : max(start.z - forward, mix(hoverZ[i], start.z - forward, wrist.deep))
            tips[i].pos.z = mix(tips[i].pos.z, rest, ease(1 - pin))
            // 弯起来的手指落低一些，贴近键面，不悬在半空
            let curl = ease((rest - (start.z - forward)) / 14) * ease(1 - pin)
            tips[i].pos.y = mix(tips[i].pos.y, min(tips[i].pos.y, digits[i].radius + 4.5), curl)
            let clear = 23.85 + 0.52 * wrist.leap
            if tips[i].pos.z < -48 { tips[i].pos.y = max(tips[i].pos.y, mix(tips[i].pos.y, clear, ease((-tips[i].pos.z - 48) / 10) * ease((1 - pin) * 5))) }
        }
        let by = tips.map(\.pos.y), bz = tips.map(\.pos.z)
        for i in 1...3 where !tips[i].touch && tips[i].pin < 0.3 {
            let w = 0.22 * (1 - tips[i].pin / 0.3), floor = mix(digits[i].radius + 2, 22, ease((-tips[i].pos.z - 43) / 17))
            tips[i].pos.y = max(floor, mix(by[i], 0.5 * (by[i - 1] + by[i + 1]), w)); tips[i].pos.z = mix(bz[i], 0.5 * (bz[i - 1] + bz[i + 1]), w)
        }
        open(&tips, spread)
        clampFree(&tips, origin, roots, spread)
        for i in 0..<5 { joints[i][0] = origin + roots[i] }
        avoid(&tips, &joints, q, spread)
        return Draft(origin: origin, tips: tips, joints: joints, rot: q)
    }

    /// 两只手的手指和手掌互不穿过。
    private func separate(_ lo: V3, _ lt: inout [Tip], _ lj: inout [[V3]], _ lq: Q, _ ro: V3, _ rt: inout [Tip], _ rj: inout [[V3]], _ rq: Q) {
        let gap = ro.x + lo.x
        if gap > 240 || abs(lo.z - ro.z) > 190 || abs(lo.y - ro.y) > 120 { return }
        let fl = lt.map { $0.fixed ? 0 : ease((1 - $0.pin) * 4.5) }, fr = rt.map { $0.fixed ? 0 : ease((1 - $0.pin) * 4.5) }
        if !fl.contains(where: { $0 > 0.001 }) && !fr.contains(where: { $0 > 0.001 }) { return }
        let normal = gap > 20
        func flip(_ v: V3) -> V3 { V3(-v.x, v.y, v.z) }
        for _ in 0..<4 {
            var changed = false, ol = [V3](repeating: V3(), count: 5), or = ol
            for i in 0..<5 { trace(i, lt[i], &lj[i], lq); trace(i, rt[i], &rj[i], rq) }
            let palmL = [flip(mix(lo, lj[0][0], 0.55)), flip(mix(lo, lj[1][0], 0.55))], palmR = [mix(ro, rj[0][0], 0.55), mix(ro, rj[1][0], 0.55)]
            for i in 0..<5 { for j in 0..<5 {
                let total = fl[i] + fr[j]
                if total < 0.001 { continue }
                var largest = 0.0, dir = V3()
                for s in 1...6 {
                    let a = flip(knuckle(lj[i], s)), ra = (i == 0 ? 12.2 : 9.4) - Double(s - 1) * 0.35
                    for r in 1...6 {
                        let delta = knuckle(rj[j], r) - a, radius = ra + (j == 0 ? 12.2 : 9.4) - Double(r - 1) * 0.35 + 2.5, dsq = simd_length_squared(delta)
                        if dsq > radius * radius { continue }
                        let len = dsq.squareRoot()
                        if radius - len <= largest { continue }
                        largest = radius - len
                        let u = delta / max(len, 1)
                        dir = simd_normalize(normal ? V3(max(0.75, u.x), u.y * 0.45, u.z * 0.25) : V3(u.x * 0.25, (lo.y >= ro.y ? -1 : 1) * 0.92, u.z * 0.25))
                    }
                }
                if largest < 0.05 { continue }
                let strength = min(10, largest * 0.85) / max(0.6, total)
                if fl[i] > 0.001 { let w = strength * fl[i]; ol[i] += V3(dir.x * w, max(-dir.y * w, normal ? 0.18 * w : -dir.y * w), i == 0 ? max(-dir.z * w, 0.22 * w) : -dir.z * w) }
                if fr[j] > 0.001 { let w = strength * fr[j]; or[j] += V3(dir.x * w, max(dir.y * w, normal ? 0.18 * w : dir.y * w), j == 0 ? max(dir.z * w, 0.22 * w) : dir.z * w) }
                changed = true
            } }
            func palms(_ p: V3, _ i: Int, _ all: [V3], _ free: Double, _ sign: Double) -> V3 {
                var sum = V3()
                for palm in all {
                    let delta = p - palm, radius = (i == 0 ? 11.5 : 9.0) + 21.0, dsq = simd_length_squared(delta)
                    if dsq >= radius * radius { continue }
                    let len = dsq.squareRoot(), pen = min(10, (radius - len) * 0.8) * free, u = delta / max(len, 1)
                    let d = simd_normalize(V3(normal ? 0.75 * sign : u.x * 0.3, max(0.55, u.y), max(0.15, u.z)))
                    sum += V3(d.x * sign, d.y, d.z) * pen; changed = true
                }
                return sum
            }
            for i in 0..<5 {
                if fl[i] > 0.001 { for s in 2...6 { ol[i] += palms(flip(knuckle(lj[i], s)), i, palmR, fl[i], -1) } }
                if fr[i] > 0.001 { for s in 2...6 { or[i] += palms(knuckle(rj[i], s), i, palmL, fr[i], 1) } }
            }
            if !changed { break }
            for i in 0..<5 { shove(&lt[i], i, ol[i]); shove(&rt[i], i, or[i]) }
            uncross(&lt, 0, 2); uncross(&rt, 0, 2)
        }
    }

    private func gesture(_ t: Double) -> [Target] {
        let center = t * 50, first = Int(center.rounded(.down)) - 5
        var out = [Target(), Target()], total = 0.0
        for i in first..<(first + 12) {
            let pose: [Target]
            if let c = gestures[i] { pose = c } else {
                let time = Double(i) / 50, (l, r, _) = guides(time)
                var a = draft(time, parts[0], l), b = draft(time, parts[1], r)
                separate(a.origin, &a.tips, &a.joints, a.rot, b.origin, &b.tips, &b.joints, b.rot)
                pose = [Target(origin: a.origin, pads: a.tips.map(\.pos)), Target(origin: b.origin, pads: b.tips.map(\.pos))]
                if gestures.count >= 256 { gestures.removeAll() }
                gestures[i] = pose
            }
            let w = exp(-sq((Double(i) - center) / 1.99)); total += w
            for k in 0..<2 { out[k].origin += pose[k].origin * w; for f in 0..<5 { out[k].pads[f] += pose[k].pads[f] * w } }
        }
        for k in 0..<2 { out[k].origin /= total; for f in 0..<5 { out[k].pads[f] /= total } }
        return out
    }

    // MARK: 某一时刻的最终姿势

    /// 避让是一段一段算的，偶尔会跳。每 10 毫秒取一次结果再抹平；快按下和正按着的手指不参与，保证准。
    private func smooth(_ t: Double) {
        let center = t * 100, first = Int(center.rounded(.down)) - 7
        var out = [Target(), Target()], total = 0.0
        for i in first..<(first + 16) {
            let pose: [Target]
            if let c = finals[i] { pose = c } else {
                solve(Double(i) / 100)
                pose = [left, right].map { h in Target(origin: h.origin, pads: h.tips.map(\.pos)) }
                if finals.count >= 256 { finals.removeAll() }
                finals[i] = pose
            }
            let w = exp(-sq((Double(i) - center) / 3.6)); total += w
            for k in 0..<2 { out[k].origin += pose[k].origin * w; for f in 0..<5 { out[k].pads[f] += pose[k].pads[f] * w } }
        }
        solve(t)
        for (k, h) in [left, right].enumerated() {
            let part = parts[k], roots = digits.map { h.rot.act($0.joints[0]) }
            h.origin = out[k].origin / total
            for f in 0..<5 {
                let notes = part.fingers[f], n = after(notes, t)
                let near = min(n > 0 ? t - notes[n - 1].leave : .infinity, n < notes.count ? notes[n].down - t : .infinity)
                h.tips[f].pos = mix(out[k].pads[f] / total, h.tips[f].pos, 1 - ease(near / Pace.blend))
                if !h.tips[f].touch { h.tips[f].pos.y = max(h.tips[f].pos.y, mix(floor(h.tips[f].pos, f, part.side, h.tips[f].event), h.tips[f].pos.y, 1 - ease(near / Pace.blend))) }
            }
            // 抹平后的手腕也要够得着正按着的键
            reach(&h.origin, roots, h.tips.map { var x = $0; if !x.touch { x.pin = 0 }; return x })
            for f in 0..<5 { h.joints[f][0] = h.origin + roots[f]; trace(f, h.tips[f], &h.joints[f], h.rot) }
        }
    }

    /// 没在弹的手指，指腹不能低过下面的键：正上方是黑键就抬到黑键上面。
    private func floor(_ p: V3, _ i: Int, _ side: Double, _ e: Strike?) -> Double {
        if p.z > 4 { return -1000 }
        let x = p.x * side, base = digits[i].radius + 1.2, deep = ease((-p.z - 44) / 10)
        guard deep > 0, let k = data.keys.min(by: { abs(($0.black ? $0.x : 1e6) - x) < abs(($1.black ? $1.x : 1e6) - x) }) else { return base }
        let over = 1 - ease((abs(x - k.x) - 6.2) / 2.5)
        return base + 12.5 * over * deep
    }

    public func at(_ t: Double) {
        smooth(t)
        let lap = parts.map { $0.rest(t) }
        finish(left, t, parts[0], lap[0]); finish(right, t, parts[1], lap[1])
    }

    private func solve(_ t: Double) {
        let (l, r, _) = guides(t), path = gesture(t)
        var body = 0.0, weight = 0.0
        let phase = t * 6 + 0.56, k0 = Int(phase.rounded(.down))
        for k in (k0 - 5)...(k0 + 6) {
            let p: Double
            if let c = sway[k] { p = c } else {
                let time = Double(k) / 6, x = parts.map { mix($0.phrase(time).guide.position.x, 133, $0.rest(time)) }
                p = limit((x[1] - x[0]) * 0.32, -154, 154); if sway.count >= 256 { sway.removeAll() }; sway[k] = p
            }
            let w = exp(-sq((Double(k) - phase) / 2.07)); body += p * w; weight += w
        }
        lean = body / weight
        pose(left, t, parts[0], l, path[0]); pose(right, t, parts[1], r, path[1])
        separate(left.origin, &left.tips, &left.joints, left.rot, right.origin, &right.tips, &right.joints, right.rot)
    }

    private func pose(_ h: HandPose, _ t: Double, _ part: Part, _ wrist: Guide, _ path: Target) {
        let q = rotation(wrist), roots = digits.map { q.act($0.joints[0]) }
        h.rot = q; h.origin = path.origin
        var tips = (0..<5).map { goal(t, part, $0, wrist, q) }
        for i in 0..<5 where tips[i].pin != 1 {
            let pin = tips[i].pin, free = ease((1 - pin) * 9)
            var p = mix(tips[i].pos, path.pads[i], free)
            // 先抬过旁边的键，再往里走
            if let e = tips[i].event, !e.dark, i > 0 { p.z -= min(0, p.z - e.touchZ) * 0.48 * (1 - ease((p.y - 8) / 19)) * ease(pin * 2.2) }
            p.y = max(p.y, mix(p.y, mix(digits[i].radius + 1, 21.9, ease((-p.z - 42) / 14)), free))
            tips[i].pos = p
        }
        open(&tips, wrist.wide)
        reach(&h.origin, roots, tips)
        for i in 0..<5 { h.joints[i][0] = h.origin + roots[i] }
        avoid(&tips, &h.joints, q, wrist.wide)
        clampFree(&tips, h.origin, roots, wrist.wide)
        for i in 0..<5 { trace(i, tips[i], &h.joints[i], q) }
        h.tips = tips
    }

    /// 指腹离键面的高度取决于最末一节弯多少。
    private func support(_ i: Int, _ b: Bone, _ n: Strike, _ t: Double) -> Double {
        let a = KEY_TRAVEL * n.depression(t), slope = tan(a), edgeZ = sin(a)
        var clearance = 0.0
        for p in data.pads[i] {
            let v = b.q.act(p)
            var h = -v.y - slope * v.z
            if n.dark {
                let edge = max(0, abs(v.x) - 4.94), nose = max(0, n.touchZ + v.z + 62.4 - 27.5 * edgeZ)
                h -= edge * edge * 6 + min(2.12 * nose, 0.56 * nose * nose)
            } else if n.touchZ + v.z > 15 * edgeZ { continue }
            clearance = max(clearance, h)
        }
        return clearance
    }

    private func finish(_ h: HandPose, _ t: Double, _ part: Part, _ rest: Double) {
        let q = h.rot, side = part.side
        h.bones[0] = bone(V3(), h.origin, q)
        for i in 0..<5 {
            let d = digits[i], weight = h.tips[i].event == nil ? 0 : ease((h.tips[i].pin - 0.73) / 0.27), goalY = h.tips[i].pos.y, count = weight > 0 ? 3 : 1
            for pass in 0..<count {
                trace(i, h.tips[i], &h.joints[i], q)
                var r = q
                for j in 0..<3 {
                    let dir = simd_normalize(h.joints[i][j + 1] - h.joints[i][j])
                    r = simd_normalize(fromUnit(r.act(d.dirs[j]), dir) * r)
                    h.bones[1 + i * 3 + j] = bone(d.joints[j], h.joints[i][j], r)
                }
                if pass < count - 1 { h.tips[i].pos.y = goalY + (support(i, h.bones[i * 3 + 3], h.tips[i].event!, t) - d.radius - 0.074) * weight }
            }
            h.pads[i] = h.joints[i][3]
        }
        if rest > 0.38 {
            let amount = (h.origin.y + 86) * smoother((rest - 0.38) / 0.62)
            h.origin.y -= amount
            for i in 0..<5 { for j in 0..<4 { h.joints[i][j].y -= amount }; h.pads[i].y -= amount; h.tips[i].pos.y -= amount }
            for i in 0..<16 { h.bones[i].t.y -= amount }
        }
        let o = h.origin, shoulder = lean * side + 177, ex = shoulder + limit((o.x - shoulder) * 0.56 + 36, -112, 258)
        let ey = 33 + (o.y - 53) * 0.37
        h.elbow = V3(ex, ey, o.z + max(8600, 266 * 266 - sq(o.x - ex) - sq(o.y - ey)).squareRoot())
        h.bones[16] = bone(V3(), o, fromUnit(V3(0, 0, 1), simd_normalize(h.elbow - o)))
    }
}
