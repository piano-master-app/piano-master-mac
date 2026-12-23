#!/usr/bin/env python3
"""把手和琴键的模型烘焙成两端直接上传显卡的文件：bake.py hand.dat 输出目录

hand.dat 来自 OpenPiano 的 public/stage/hand.dat（手模型 CC0，见 docs/hand-motion.md），是 gzip 压缩的：
顶点数、索引数、位置、法线、骨头编号、权重、皮肤标记（指甲、血管、关节、手背）、索引。
输出：
  hand.bin  顶点数 u32、索引数 u32、顶点（每个 48 字节：位置 3f、法线 3f、骨头 4u8、权重 4f、标记 4u8）、索引 u16；末尾接一截袖子
  keys.bin  顶点数 u32、顶点（每个 40 字节：位置 3f、法线 3f、颜色 3f、键序号 f，-1 为不动的琴身）
"""
import gzip, json, math, struct, sys
from pathlib import Path


def hand(raw: bytes) -> bytes:
    n, m = struct.unpack_from("<II", raw)
    index = list(struct.unpack_from(f"<{m}H", raw, 8 + 48 * n))
    out = bytearray()
    for k in range(n):
        out += raw[8 + 12 * k:20 + 12 * k] + raw[8 + 12 * n + 12 * k:20 + 12 * n + 12 * k]
        out += raw[8 + 24 * n + 4 * k:12 + 24 * n + 4 * k] + raw[8 + 28 * n + 16 * k:24 + 28 * n + 16 * k] + raw[8 + 44 * n + 4 * k:12 + 44 * n + 4 * k]
    # 袖子：跟着前臂走的一截布筒。标记写成 255, 0, 0, 255，着色时据此认出来
    around, rings = 40, [(66, 36), (65, 41), (67, 43), (72, 43.6), (86, 44), (90, 43), (94, 44.5), (140, 47), (200, 52), (270, 58)]
    for k, (z, r) in enumerate(rings):
        a, b = rings[max(k - 1, 0)], rings[min(k + 1, len(rings) - 1)]
        slope = (b[1] - a[1]) / max(1, b[0] - a[0])
        for j in range(around):
            t = j / around * 2 * math.pi
            v = (math.cos(t), math.sin(t) * 1.1, -slope); l = math.sqrt(sum(x * x for x in v))
            out += struct.pack("<6f4B4f4B", math.cos(t) * r, math.sin(t) * r * 0.86, z, *(x / l for x in v), 16, 16, 16, 16, 1, 0, 0, 0, 255, 0, 0, 255)
            if k + 1 < len(rings):
                p, q = n + k * around + j, n + k * around + (j + 1) % around
                index += [p, q, p + around, q, q + around, p + around]
    total = len(out) // 48
    assert total < 65536
    return struct.pack("<II", total, len(index)) + bytes(out) + struct.pack(f"<{len(index)}H", *index)


def keys(shape: dict) -> bytes:
    out = []

    def tri(a, b, c, color, key):
        u, v = [b[i] - a[i] for i in range(3)], [c[i] - a[i] for i in range(3)]
        n = (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]); l = math.sqrt(sum(x * x for x in n)) or 1
        for p in (a, b, c): out.append((*p, *(x / l for x in n), *color, key))

    def quad(a, b, c, d, color, key): tri(a, b, c, color, key); tri(a, c, d, color, key)

    def prism(line, top, bottom, bevel, color, side, key):
        """俯视轮廓（从上看逆时针）拉成柱体，上沿削一圈小斜边。"""
        n, inner = len(line), []
        for i in range(n):
            a, b, c = line[i - 1], line[i], line[(i + 1) % n]
            def unit(p, q): d = (q[0] - p[0], q[1] - p[1]); l = math.hypot(*d); return d[0] / l, d[1] / l
            u, v = unit(a, b), unit(b, c); nu, nv = (u[1], -u[0]), (v[1], -v[0]); k = bevel / max(1 + nu[0] * nv[0] + nu[1] * nv[1], 0.3)
            inner.append((b[0] + (nu[0] + nv[0]) * k, b[1] + (nu[1] + nv[1]) * k))
        up = lambda p, y: (p[0], y, p[1])
        for i in range(n):
            j = (i + 1) % n
            quad(up(inner[i], top), up(line[i], top - bevel), up(line[j], top - bevel), up(inner[j], top), color, key)
            quad(up(line[i], top - bevel), up(line[i], bottom), up(line[j], bottom), up(line[j], top - bevel), side, key)
        zs = sorted({round(p[1], 4) for p in inner})
        for z0, z1 in zip(zs, zs[1:]):
            if z1 - z0 < 0.01: continue
            mid, xs = (z0 + z1) / 2, []
            for i in range(n):
                a, b = inner[i], inner[(i + 1) % n]
                if (a[1] - mid) * (b[1] - mid) < 0: xs.append(a[0] + (b[0] - a[0]) * (mid - a[1]) / (b[1] - a[1]))
            xs.sort()
            quad((xs[0], top, z0), (xs[0], top, z1), (xs[1], top, z1), (xs[1], top, z0), color, key)

    ivory, edge, ebony = (0.93, 0.92, 0.89), (0.80, 0.78, 0.73), (0.045, 0.045, 0.05)
    for i, (black, _, l, r, a, b) in enumerate(shape["keys"]):
        if black:
            y, w = 12.5, 1.25
            base = [(l, -6, -50), (r, -6, -50), (r, -6, -150), (l, -6, -150)]
            mid = [(l + w * 0.8, y - 1.3, -57), (r - w * 0.8, y - 1.3, -57), (r - w * 0.8, y - 1.3, -150), (l + w * 0.8, y - 1.3, -150)]
            top = [(l + w * 1.7, y, -59.5), (r - w * 1.7, y, -59.5), (r - w * 1.7, y, -150), (l + w * 1.7, y, -150)]
            for p, q in ((base, mid), (mid, top)):
                for j in range(4): k = (j + 1) % 4; quad(p[j], p[k], q[k], q[j], ebony, i)
            quad(*top, ebony, i)
        else:
            line = [(l, 0)] + ([(l, -49.5), (a, -49.5)] if a > l + 0.01 else []) + [(a, -150), (b, -150)] + ([(b, -49.5), (r, -49.5)] if b < r - 0.01 else []) + [(r, 0)]
            prism(line[::-1], 0, -21, 0.7, ivory, edge, i)

    def box(a, b, color):
        p = [tuple(b[k] if i >> k & 1 else a[k] for k in range(3)) for i in range(8)]
        for f in ((0, 2, 3, 1), (4, 5, 7, 6), (0, 4, 6, 2), (1, 3, 7, 5), (2, 6, 7, 3), (0, 1, 5, 4)): quad(*(p[i] for i in f), color, -1)

    wood = (0.055, 0.05, 0.05)
    box((-640, -60, -190), (640, 95, -151.5), wood)                  # 后挡板
    box((-620, 0.5, -151.5), (620, 5, -148.5), (0.42, 0.04, 0.06))   # 红绒条
    box((-640, -60, 3), (640, -9, 26), wood)                         # 前挡条
    box((-640, -60, -190), (-612, 18, 26), wood); box((613, -60, -190), (640, 18, 26), wood)
    box((-900, -62, -190), (900, -60, 900), (0.20, 0.19, 0.19))      # 琴下的地面
    return struct.pack("<I", len(out)) + b"".join(struct.pack("<10f", *v) for v in out)


if __name__ == "__main__":
    source, target = Path(sys.argv[1]), Path(sys.argv[2])
    (target / "hand.bin").write_bytes(hand(gzip.decompress(source.read_bytes())))
    (target / "keys.bin").write_bytes(keys(json.loads((target / "shape.json").read_text())))
    print({f.name: f.stat().st_size for f in sorted(target.iterdir())})
