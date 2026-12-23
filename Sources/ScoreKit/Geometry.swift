import CoreGraphics
import Foundation

/// 照片上框出曲谱的四个角，顺序为左上、右上、右下、左下；坐标是占照片宽高的比例，左上角为原点。
public struct Quad: Codable, Equatable {
    public var points: [CGPoint]

    public static let full = Quad([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)])

    public init(_ points: [CGPoint]) {
        precondition(points.count == 4)
        self.points = points
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([[Double]].self)
        guard raw.count == 4, raw.allSatisfy({ $0.count == 2 }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "四个角的坐标不完整"))
        }
        points = raw.map { CGPoint(x: $0[0], y: $0[1]) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(points.map { [($0.x * 10_000).rounded() / 10_000, ($0.y * 10_000).rounded() / 10_000] })
    }

    /// 四个角依次相连是凸的，才能拉正。拖动时用它拦住不合理的形状。
    public var isUsable: Bool {
        var sign = 0.0
        for i in 0..<4 {
            let a = points[i], b = points[(i + 1) % 4], c = points[(i + 2) % 4]
            let cross = Double((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x))
            if abs(cross) < 1e-4 || (sign != 0 && cross * sign < 0) { return false }
            sign = cross
        }
        return sign > 0
    }

    /// 拉正后的大小：取对边中较长的一条，不损失分辨率。
    public func flatSize(in size: CGSize) -> CGSize {
        let p = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        return CGSize(width: max(length(p[0], p[1]), length(p[3], p[2])).rounded(), height: max(length(p[0], p[3]), length(p[1], p[2])).rounded())
    }

    /// 拉正后图上的比例坐标 → 照片上的比例坐标。
    public func toPhoto(_ p: CGPoint) -> CGPoint { matrix.apply(p) }
    /// 照片上的比例坐标 → 拉正后图上的比例坐标。
    public func toFlat(_ p: CGPoint) -> CGPoint { matrix.inverse.apply(p) }

    /// 单位正方形 → 四边形的透视变换。
    private var matrix: Homography {
        let (a, b, c, d) = (points[0], points[1], points[2], points[3])
        let sx = Double(a.x - b.x + c.x - d.x), sy = Double(a.y - b.y + c.y - d.y)
        let dx1 = Double(b.x - c.x), dx2 = Double(d.x - c.x), dy1 = Double(b.y - c.y), dy2 = Double(d.y - c.y)
        let det = dx1 * dy2 - dx2 * dy1
        let g = det == 0 ? 0 : (sx * dy2 - dx2 * sy) / det, h = det == 0 ? 0 : (dx1 * sy - sx * dy1) / det
        return Homography(m: [
            Double(b.x - a.x) + g * Double(b.x), Double(d.x - a.x) + h * Double(d.x), Double(a.x),
            Double(b.y - a.y) + g * Double(b.y), Double(d.y - a.y) + h * Double(d.y), Double(a.y),
            g, h, 1,
        ])
    }
}

private struct Homography {
    var m: [Double]

    func apply(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y), w = m[6] * x + m[7] * y + m[8]
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / w, y: (m[3] * x + m[4] * y + m[5]) / w)
    }

    /// 伴随矩阵；齐次坐标下差一个倍数没有影响。
    var inverse: Homography {
        Homography(m: [
            m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
            m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
            m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3],
        ])
    }
}
