"""从制谱软件导出的 PDF 直接读谱，不做图像识别。

这类 PDF 里，音头、休止符、谱号都是带编码的字符（SMuFL 编码，MuseScore、Dorico 等都用），符干、符杠、小节线是矢量线条，
位置精确，所以音高不会认错；要推算的只有节奏和声部。扫描件、不用 SMuFL 字体的软件、不是钢琴双行谱的，抛 NotExact，由调用方改用图像识别。

坐标：左上角为原点，统一缩放成线间距 5。
"""

from __future__ import annotations

import ctypes
import math
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from fractions import Fraction as F

SP = 5.0  # 线间距
HEADS = {0xE0A0: F(8), 0xE0A2: F(4), 0xF4BC: F(4), 0xE0A3: F(2), 0xF4BD: F(2), 0xE0A4: F(1), 0xF4BE: F(1),
         0xE1AD: F(4), 0xE1AE: F(2), 0xE1AF: F(1)}  # 最后三个是里面写着音名的音头
RESTS = {0xE4E2: F(8), 0xE4E3: F(4), 0xE4F4: F(4), 0xE4E4: F(2), 0xE4F5: F(2), 0xE4E5: F(1), 0xE4E6: F(1, 2), 0xE4E7: F(1, 4), 0xE4E8: F(1, 8), 0xE4E9: F(1, 16)}
FLAGS = {0xE240 + i: i // 2 + 1 for i in range(8)}
CLEFS = {0xE050: ("G", 0), 0xE051: ("G", -2), 0xE052: ("G", -1), 0xE053: ("G", 1), 0xE054: ("G", 2), 0xF472: ("G", 0), 0xE07A: ("G", 0),
         0xE062: ("F", 0), 0xE063: ("F", -2), 0xE064: ("F", -1), 0xE065: ("F", 1), 0xE066: ("F", 2), 0xF474: ("F", 0), 0xE07C: ("F", 0)}
ACCIDENTALS = {0xE260: -1, 0xE261: 0, 0xE262: 1, 0xE263: 2, 0xE264: -2}
DOTS, REPEAT_DOTS = {0xE1E7}, {0xE044, 0xE043}
STEPS = "CDEFGAB"


class NotExact(Exception):
    """这份 PDF 不能直接读，或者读出来没有把握。"""


@dataclass(slots=True)
class Glyph:
    code: int
    x: float
    y: float
    size: float
    font: str = ""
    used: bool = False


@dataclass(slots=True)
class Page:
    width: float
    height: float
    glyphs: list[Glyph] = field(default_factory=list)
    texts: list[tuple] = field(default_factory=list)  # (x, y, 文字, 字体, 字号)
    lines: list[tuple] = field(default_factory=list)  # (x0, y0, x1, y1, 粗细)
    bends: list[list] = field(default_factory=list)  # 折线：连音的方括号等
    polys: list[list] = field(default_factory=list)  # 填充的多边形：符杠等
    curves: list[tuple] = field(default_factory=list)  # 连线：(起点, 终点, 弯曲方向的 y)
    scale: float = 1.0
    staves: list = field(default_factory=list)


# MARK: 从 PDF 取内容


def load(path: str) -> list[Page]:
    import pypdfium2 as pdfium

    with pdfium.PdfDocument(path) as pdf:
        return [_page(pdf[i]) for i in range(len(pdf))]


def _page(page) -> Page:
    import pypdfium2.raw as c

    if page.get_rotation():
        raise NotExact("页面有旋转")
    left, bottom, right, top = page.get_cropbox()
    out = Page(right - left, top - bottom)
    at = lambda x, y: (x - left, top - y)

    # pdfium 会把离得很近的同一个字符当成重复去掉，和弦里挨着的音头正好会丢。先把每个文字对象沿横向挪开，读完再减回去
    spread, moved = 20000.0, 0

    def scatter(count, get, base):
        nonlocal moved
        for i in range(count):
            obj = get(i)
            kind = c.FPDFPageObj_GetType(obj)
            if kind == c.FPDF_PAGEOBJ_TEXT:
                moved += 1
                det = base[0] * base[3] - base[1] * base[2]
                if abs(det) > 1e-9:
                    d = moved * spread
                    c.FPDFPageObj_Transform(obj, 1, 0, 0, 1, d * base[3] / det, -d * base[1] / det)
            elif kind == c.FPDF_PAGEOBJ_FORM:
                own = c.FS_MATRIX()
                c.FPDFPageObj_GetMatrix(obj, own)
                scatter(c.FPDFFormObj_CountObjects(obj), lambda k, o=obj: c.FPDFFormObj_GetObject(o, k), _mul((own.a, own.b, own.c, own.d, own.e, own.f), base))

    scatter(c.FPDFPage_CountObjects(page), lambda k: c.FPDFPage_GetObject(page, k), (1, 0, 0, 1, 0, 0))
    text = page.get_textpage()
    x, y, m, flags = ctypes.c_double(), ctypes.c_double(), c.FS_MATRIX(), ctypes.c_int()
    name = ctypes.create_string_buffer(128)
    box = c.FS_RECTF()
    word: list = []

    def flush():
        if word and "".join(w[2] for w in word).strip():
            out.texts.append((word[0][0], word[0][1], "".join(w[2] for w in word).strip(), word[0][3], word[0][4]))
        word.clear()

    for i in range(c.FPDFText_CountChars(text)):
        code = c.FPDFText_GetUnicode(text, i)
        if c.FPDFText_IsGenerated(text, i) == 1 or code in (0, 10, 13):  # 对象挪开后，中间会冒出生成的空格和换行
            continue
        c.FPDFText_GetCharOrigin(text, i, x, y)
        c.FPDFText_GetMatrix(text, i, m)
        size = c.FPDFText_GetFontSize(text, i) * math.hypot(m.b, m.d)
        n = c.FPDFText_GetFontInfo(text, i, name, 128, flags)
        font = name.raw[: max(0, min(n, 128) - 1)].decode("utf-8", "replace")
        owner = round((x.value - left - out.width / 2) / spread)
        px, py = at(x.value - owner * spread, y.value)
        if 0xE000 <= code <= 0xF8FF:
            flush()
            out.glyphs.append(Glyph(code, px, py, size, font))
        else:
            c.FPDFText_GetLooseCharBox(text, i, box)
            wide = max(0.0, box.right - box.left)
            if word:
                gap = px - word[-1][5]
                digits = chr(code).isdigit() and word[-1][2].isdigit()
                if abs(word[-1][1] - py) > 0.5 or px < word[-1][0] - 1 or gap > (0.25 if digits else 1.3) * size or word[-1][3] != font:
                    flush()
                elif gap > 0.14 * size and word[-1][2] != " ":
                    word.append((px, py, " ", font, size, px))
            word.append((px, py, chr(code), font, size, px + wide))
    flush()

    def walk(count, get, base):
        for i in range(count):
            obj = get(i)
            kind = c.FPDFPageObj_GetType(obj)
            c.FPDFPageObj_GetMatrix(obj, m)
            own = (m.a, m.b, m.c, m.d, m.e, m.f)
            mat = _mul(own, base)
            if kind == c.FPDF_PAGEOBJ_FORM:
                walk(c.FPDFFormObj_CountObjects(obj), lambda k, o=obj: c.FPDFFormObj_GetObject(o, k), mat)
            elif kind == c.FPDF_PAGEOBJ_PATH:
                _path(c, obj, mat, at, out)

    walk(c.FPDFPage_CountObjects(page), lambda k: c.FPDFPage_GetObject(page, k), (1, 0, 0, 1, 0, 0))
    return out


def _mul(a, b):
    return (a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
            a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5])


def _path(c, obj, mat, at, out: Page) -> None:
    fill, stroke, width = ctypes.c_int(), ctypes.c_int(), ctypes.c_float()
    c.FPDFPath_GetDrawMode(obj, fill, stroke)
    px, py = ctypes.c_float(), ctypes.c_float()
    subs: list[list] = []
    curved = False
    for i in range(c.FPDFPath_CountSegments(obj)):
        seg = c.FPDFPath_GetPathSegment(obj, i)
        kind = c.FPDFPathSegment_GetType(seg)
        c.FPDFPathSegment_GetPoint(seg, px, py)
        p = at(px.value * mat[0] + py.value * mat[2] + mat[4], px.value * mat[1] + py.value * mat[3] + mat[5])
        if kind == c.FPDF_SEGMENT_MOVETO or not subs:
            subs.append([p])
        else:
            curved |= kind == c.FPDF_SEGMENT_BEZIERTO
            subs[-1].append(p)
            if c.FPDFPathSegment_GetClose(seg) and subs[-1][0] != p and kind == c.FPDF_SEGMENT_LINETO:
                subs[-1].append(subs[-1][0])
    if curved:
        # 连线是两条贝塞尔曲线围成的月牙：起点、两个控制点、终点，再原路回来
        s = subs[0]
        if len(subs) == 1 and len(s) in (7, 8) and abs(s[6][0] - s[0][0]) < 2 and s[3][0] > s[0][0]:
            out.curves.append((s[0], s[3], (s[1][1] + s[2][1]) / 2))
        elif len(subs) == 1 and len(s) == 4 and not fill.value:
            out.curves.append((s[0], s[3], (s[1][1] + s[2][1]) / 2))
        return
    if stroke.value and not fill.value:
        c.FPDFPageObj_GetStrokeWidth(obj, width)
        w = width.value * math.hypot(mat[0], mat[1])
        for s in subs:
            if len(s) == 2:
                out.lines.append((*s[0], *s[1], w))
            elif len(s) > 2:
                out.bends.append(s)
    elif fill.value:
        for s in subs:
            xs, ys = [p[0] for p in s], [p[1] for p in s]
            w, h = max(xs) - min(xs), max(ys) - min(ys)
            straight = len({round(v, 2) for v in xs}) <= 2 and len({round(v, 2) for v in ys}) <= 2
            if straight and w < h and w < 5:  # 有的软件把线画成细长的矩形
                out.lines.append(((max(xs) + min(xs)) / 2, min(ys), (max(xs) + min(xs)) / 2, max(ys), w))
            elif straight and h < 0.9 and w > 3:
                out.lines.append((min(xs), (max(ys) + min(ys)) / 2, max(xs), (max(ys) + min(ys)) / 2, h))
            elif len(s) >= 4:
                out.polys.append(s)


# MARK: 谱表和系统


@dataclass(slots=True)
class Staff:
    top: float
    bottom: float
    left: float
    right: float

    def place(self, y: float) -> int:
        """最下面的线是 0，每升一级加 1"""
        return round((self.bottom - y) / (SP / 2))


@dataclass(slots=True)
class Head:
    x: float
    y: float
    w: float
    dur: F
    staff: int
    glyph: Glyph
    small: bool = False
    shared: bool = False
    dots: int = 0
    step: str = "C"
    octave: int = 4
    alter: int = 0
    accidental: int | None = None
    finger: int | None = None
    tie_start: bool = False
    tie_stop: bool = False
    tied: object = None  # 延音线那一头的音


@dataclass(eq=False, slots=True)
class Event:
    """一个和弦，或一个休止符"""

    staff: int
    x: float
    dur: F
    heads: list[Head] = field(default_factory=list)
    y: float = 0.0
    stem: tuple | None = None  # (x, 上端, 下端)
    up: bool | None = None
    beams: int = 0
    group: int | None = None  # 同一条符杠上的音
    dots: int = 0
    ratio: F = F(1)
    tuplet: int | None = None
    count: tuple | None = None
    grace: bool = False
    slash: bool = False
    full: bool = False  # 整小节休止
    start: F | None = None
    voice: int = 0
    home: int = 0  # 声部属于哪行谱；符杠跨两行谱时，写在另一行上的音也跟着符杠走
    artic: set = field(default_factory=set)
    ornament: str | None = None
    fermata: bool = False
    arpeggio: bool = False
    graces: list = field(default_factory=list)  # 前面的装饰音

    @property
    def rest(self) -> bool:
        return not self.heads

    @property
    def len(self) -> F:
        return self.dur * (2 - F(1, 2**self.dots)) * self.ratio


@dataclass(slots=True)
class System:
    page: int
    staves: list[Staff]
    bars: list[tuple]  # (左, 右, [竖线…])
    events: list[Event]
    glyphs: list[Glyph]
    texts: list[tuple]
    source: Page
    slurs: list[tuple] = field(default_factory=list)  # 不是延音线的弧线
    tied: list[tuple] = field(default_factory=list)  # 当成延音线的：(弧线, 前一个音头, 后一个音头)
    crossing: list[tuple] = field(default_factory=list)  # 从上一行连过来的：(弧线, 音头, [(上一行的音头, 弧线, 上一行)])


def _merge(spans: list[tuple[float, float]], gap: float) -> list[list[float]]:
    out: list[list[float]] = []
    for a, b in sorted(spans):
        if out and a <= out[-1][1] + gap:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return out


def _staves(page: Page) -> list[Staff]:
    rows: dict[float, list] = defaultdict(list)
    for x0, y0, x1, y1, _ in page.lines:
        if abs(y0 - y1) < 0.05 and abs(x1 - x0) > 1:
            rows[round(y0, 1)].append((min(x0, x1), max(x0, x1)))
    keys = sorted(rows)
    near: list[tuple[float, float, float]] = []  # (y, 左, 右)
    for k in keys:
        spans = rows[k] + rows.get(round(k + 0.1, 1), [])
        for a, b in _merge(spans, 1.0):
            if b - a > 60 and not any(abs(k - y) < 0.35 and a < r and b > l for y, l, r in near):
                near.append((k, a, b))
    out = []
    used: set[int] = set()
    for i, (y, a, b) in enumerate(near):
        if i in used:
            continue
        row = [(j, q) for j, q in enumerate(near) if j not in used and q[0] >= y and abs(q[1] - a) < 3 and abs(q[2] - b) < 3][:5]
        if len(row) < 5:
            continue
        ys = [q[0] for _, q in row]
        gaps = [v - u for u, v in zip(ys, ys[1:])]
        if max(gaps) - min(gaps) < 0.12 * max(gaps) + 0.11 and 1.5 < gaps[0] < 16:
            used |= {j for j, _ in row}
            out.append(Staff(ys[0], ys[-1], a, b))
    return sorted(out, key=lambda s: s.top)


def _rescale(page: Page, staves: list[Staff]) -> list[Staff]:
    k = SP / (sorted(s.bottom - s.top for s in staves)[len(staves) // 2] / 4)
    page.scale = k
    page.width *= k
    page.height *= k
    for g in page.glyphs:
        g.x *= k
        g.y *= k
        g.size *= k
    page.texts = [(x * k, y * k, t, f, s * k) for x, y, t, f, s in page.texts]
    page.lines = [tuple(v * k for v in l) for l in page.lines]
    page.bends = [[(x * k, y * k) for x, y in b] for b in page.bends]
    page.polys = [[(x * k, y * k) for x, y in b] for b in page.polys]
    page.curves = [((a[0] * k, a[1] * k), (b[0] * k, b[1] * k), c * k) for a, b, c in page.curves]
    return [Staff(s.top * k, s.bottom * k, s.left * k, s.right * k) for s in staves]


def _systems(page: Page, number: int) -> list[System]:
    staves = _staves(page)
    if not staves:
        return []
    staves = page.staves = _rescale(page, staves)
    if any(abs((s.bottom - s.top) / 4 - SP) > 0.6 for s in staves):
        raise NotExact("谱表大小不一")
    columns: dict[float, list] = defaultdict(list)
    for x0, y0, x1, y1, w in page.lines:
        if abs(x0 - x1) < 0.05 and abs(y1 - y0) > 1:
            columns[round(x0 * 2) / 2].append((min(y0, y1), max(y0, y1), x0, w))
    tall = []
    for ls in columns.values():
        for a, b in _merge([(q[0], q[1]) for q in ls], 0.8):
            part = [q for q in ls if q[0] >= a - 0.1 and q[1] <= b + 0.1]
            tall.append((part[0][2], a, b, max(q[3] for q in part), {round(v, 1) for q in part for v in q[:2]}))
    groups: list[list[Staff]] = [[staves[0]]]
    for u, v in zip(staves, staves[1:]):
        if any(a < u.top + 1.5 and b > v.bottom - 1.5 and u.left - 3 < x < u.right + 3 for x, a, b, _, _ in tall) or \
                any(a < u.bottom - 1 and b > v.top + 1 and u.left - 3 < x < u.right + 3 and w > 0 for x, a, b, w, _ in tall if abs(a - u.top) < 1.5):
            groups[-1].append(v)
        else:
            groups.append([v])
    out = []
    for i, g in enumerate(groups):
        if len(g) != 2:
            raise NotExact("不是双行的钢琴谱")
        top = (groups[i - 1][-1].bottom + g[0].top) / 2 if i else -1e9
        end = (g[-1].bottom + groups[i + 1][0].top) / 2 if i + 1 < len(groups) else 1e9
        out.append(_read(page, number, g, tall, max(top, g[0].top - 75), min(end, g[-1].bottom + 75), i, groups))
    for u, v in zip(out, out[1:]):
        _share(page, u, v)
    return out


def _share(page: Page, u: System, v: System) -> None:
    """两行谱之间的记号归哪一行：看离谁的音近，不能只按中线分，音可能伸得很远"""
    top, bottom = u.staves[1].bottom + 1, v.staves[0].top - 1
    fixed = set(HEADS) | set(RESTS) | set(CLEFS)

    def gap(s: System, x: float, y: float) -> float:
        best = abs(y - (top if s is u else bottom))
        for e in s.events:
            if e.staff == (1 if s is u else 0) and abs(e.x + 3 - x) < 11:
                ys = [h.y for h in e.heads] + ([e.stem[1], e.stem[2]] if e.stem else [])
                if ys:
                    best = min(best, max(0.0, y - max(ys)) if s is u else max(0.0, min(ys) - y))
        return best

    for name, items in (("glyphs", page.glyphs), ("texts", page.texts)):
        for it in items:
            x, y = (it.x, it.y) if name == "glyphs" else (it[0], it[1])
            if not top < y < bottom or name == "glyphs" and it.code in fixed or name == "texts" and re.search("Bold|Black", it[3]):
                continue
            a, b = getattr(u, name), getattr(v, name)
            inner, outer = (a, b) if gap(u, x + 2, y) <= gap(v, x + 2, y) else (b, a)
            outer[:] = [q for q in outer if q is not it]
            if all(q is not it for q in inner):
                inner.append(it)


def _read(page: Page, number: int, staves: list[Staff], tall: list, lo: float, hi: float, index: int, groups: list) -> System:
    up, low = staves
    # 相邻两行谱之间的符号可能互相伸进对方的地盘，先各取宽一点，靠加线和符干归属
    wide_lo, wide_hi = lo - 25, hi + 25
    inside = lambda y: wide_lo < y < wide_hi
    glyphs = [g for g in page.glyphs if inside(g.y) and up.left - 12 < g.x < up.right + 15]
    size = Counter(round(g.size, 1) for g in glyphs if g.code in HEADS).most_common(1)
    size = size[0][0] if size else 20.0
    # 小节线从上面那行谱的顶画到下面那行的底。符干可能和它在同一条竖线上，所以看有没有线段正好在这两处起止
    ends = lambda marks, y: any(abs(v - y) < 0.9 for v in marks)
    bars = [(x, w) for x, a, b, w, marks in tall if a < up.top + 1.2 and b > low.bottom - 1.2 and ends(marks, up.top) and ends(marks, low.bottom)]
    # 有的小节线在两行谱之间断开，各画各的
    walls: dict[float, list] = defaultdict(list)
    for x0, y0, x1, y1, w in page.lines:
        if abs(x0 - x1) < 0.05:
            walls[round(x0, 1)].append((min(y0, y1), max(y0, y1), w))
    known = {round(x, 1) for x, _ in bars}
    for x, ls in walls.items():
        if x not in known and any(abs(a - up.top) < 0.9 and abs(b - up.bottom) < 0.9 for a, b, _ in ls) and any(abs(a - low.top) < 0.9 and abs(b - low.bottom) < 0.9 for a, b, _ in ls):
            bars.append((x, max(w for _, _, w in ls)))
    bar_x = {round(x, 1) for x, _ in bars}
    stems = [(x0, min(y0, y1), max(y0, y1)) for x0, y0, x1, y1, w in page.lines
             if abs(x0 - x1) < 0.05 and abs(y1 - y0) > 5 and w < 1.6 and round(x0, 1) not in bar_x and inside((y0 + y1) / 2)]
    ledgers = [(min(x0, x1), max(x0, x1), y0) for x0, y0, x1, y1, _ in page.lines if abs(y0 - y1) < 0.05 and 3 < abs(x1 - x0) < 40 and inside(y0)]

    def owner(x: float, y: float, w: float) -> int | None:
        """音头属于哪行谱：看加线从哪边连过来"""
        for i, s in enumerate(staves):
            if s.top - 0.8 * SP < y < s.bottom + 0.8 * SP:
                return i
        for i, s in enumerate(staves):
            edge, sign = (s.top, -1) if y < s.top else (s.bottom, 1)
            n = int((abs(y - edge) + 0.2 * SP) / SP)
            if n and all(any(abs(l[2] - edge - sign * k * SP) < 0.6 and l[0] - 1 < x + w / 2 < l[1] + 1 for l in ledgers) for k in range(1, n + 1)):
                return i
        return None

    heads: list[Head] = []
    for g in glyphs:
        if g.code in HEADS:
            k = g.size / size
            w = (5.9 if HEADS[g.code] < 4 else 8.4) * k
            st = owner(g.x, g.y, w)
            if st is None:
                continue
            others = [q for j, grp in enumerate(groups) if j != index for q in grp]
            if any(q.top - 1 < g.y < q.bottom + 1 for q in others):
                continue
            heads.append(Head(g.x, g.y, w, HEADS[g.code], st, g, small=k < 0.8))

    # 符干连着的音头是一个和弦
    chords: dict[int, list[Head]] = defaultdict(list)
    for h in heads:
        if h.dur >= 4:
            continue
        touch = [k for k, v in enumerate(stems) if min(abs(v[0] - h.x), abs(v[0] - h.x - h.w)) < 1.25 and v[1] - 2.6 < h.y < v[2] + 2.6]
        if len(touch) > 1:
            # 音排得密时，后一个音的符干会贴到前一个音头上。符干在右边的必须朝上（下端有音头），在左边的必须朝下（上端有音头）
            def real(k: int) -> bool:
                v = stems[k]
                right = abs(v[0] - h.x - h.w) < abs(v[0] - h.x)
                return any(abs(v[0] - (o.x + o.w if right else o.x)) < 1.25 and abs(o.y - (v[2] if right else v[1])) < 3.2 for o in heads)

            touch = [k for k in touch if real(k)] or touch
        same = [o for o in heads if abs(o.x - h.x) < 1 and abs(o.y - h.y) < 0.5 and o.dur < 4]
        if len(same) >= 2 and len(touch) >= 2:
            touch.sort(key=lambda k: -stems[k][0])
            touch = [touch[min(same.index(h), len(touch) - 1)]]
            h.shared = True
        elif len(touch) >= 2:
            h.shared = True
        for n, k in enumerate(touch):
            if n:
                h = Head(h.x, h.y, h.w, h.dur, h.staff, h.glyph, h.small, True)
            chords[k].append(h)
        if not touch:
            chords[-1 - len(chords)].append(h)

    beams = []
    for poly in page.polys:
        xs = [q[0] for q in poly]
        a, b = min(xs), max(xs)
        if b - a < 2.5 or not inside(poly[0][1]):
            continue
        ya, yb = [q[1] for q in poly if q[0] - a < 0.4], [q[1] for q in poly if b - q[0] < 0.4]
        if len(ya) >= 2 and len(yb) >= 2 and abs((max(ya) - min(ya)) - (max(yb) - min(yb))) < 0.5 and 0.9 < max(ya) - min(ya) < 3.8:
            beams.append((a, (max(ya) + min(ya)) / 2, b, (max(yb) + min(yb)) / 2))

    events: list[Event] = []
    for k, hs in chords.items():
        e = Event(Counter(h.staff for h in hs).most_common(1)[0][0], min(h.x for h in hs), hs[0].dur, hs)
        e.y = sum(h.y for h in hs) / len(hs)
        e.grace = all(h.small for h in hs)
        ys = [h.y for h in hs]
        if k >= 0:
            v = stems[k]
            e.up = v[2] - max(ys) < min(ys) - v[1]
            e.stem = v
            e.x = v[0] - max(h.w for h in hs) if e.up else v[0]  # 二度和弦的音头会错开，以符干那一侧为准
            end = v[1] if e.up else v[2]
            for b in beams:
                if b[0] - 0.9 <= v[0] <= b[2] + 0.9:
                    y = b[1] + (b[3] - b[1]) * ((v[0] - b[0]) / max(0.01, b[2] - b[0]))
                    if v[1] - 1.8 < y < v[2] + 1.8:
                        e.beams += 1
            n = e.beams
            for g in glyphs:
                if g.code in FLAGS and abs(g.x - v[0]) < 1.6 and abs(g.y - end) < 1.4 * SP:
                    n = max(n, FLAGS[g.code])
                    g.used = True
            if n and e.dur == 1:
                e.dur = F(1, 2**n)
        events.append(e)
    # 同一条符杠上的音归成一组
    parent = list(range(len(events)))

    def root(i: int) -> int:
        while parent[i] != i:
            i = parent[i]
        return i

    for b in beams:
        on = [i for i, e in enumerate(events) if e.stem and b[0] - 0.9 <= e.stem[0] <= b[2] + 0.9
              and e.stem[1] - 1.8 < b[1] + (b[3] - b[1]) * ((e.stem[0] - b[0]) / max(0.01, b[2] - b[0])) < e.stem[2] + 1.8]
        for i in on[1:]:
            parent[root(i)] = root(on[0])
    for i, e in enumerate(events):
        if e.beams:
            e.group = root(i)

    for h in sorted((h for h in heads if h.dur >= 4), key=lambda h: (h.staff, h.x)):
        for e in events:
            if e.dur >= 4 and e.stem is None and e.heads and e.staff == h.staff and abs(e.x - h.x) < 9.5 and all(o.y != h.y for o in e.heads):
                e.heads.append(h)
                break
        else:
            events.append(Event(h.staff, h.x, h.dur, [h], h.y))
    for g in glyphs:
        if g.code in RESTS and g.size > 0.8 * size:
            if g.y < lo or g.y > hi:
                continue
            events.append(Event(0 if g.y < (up.bottom + low.top) / 2 else 1, g.x, RESTS[g.code], [], g.y))
            g.used = True

    # 只留真正属于这个系统的：音头有加线连着的已经排除过，这里去掉离得太远的
    _dots(glyphs, events)
    texts = [t for t in page.texts if lo < t[1] < hi]
    merged: list[tuple] = []
    for x, w in sorted(set(bars)):
        if merged and x - merged[-1][1] < 2.6 * SP:
            merged[-1] = (merged[-1][0], x, merged[-1][2] + [(x, w)])
        else:
            merged.append((x, x, [(x, w)]))
    return System(number, staves, merged, events, [g for g in glyphs if lo - 5 < g.y < hi + 5], texts, page)


def _dots(glyphs: list[Glyph], events: list[Event]) -> None:
    marks: dict[int, list] = defaultdict(list)
    for g in glyphs:
        if g.code not in DOTS:
            continue
        best = None
        for e in events:
            for h in e.heads or [None]:
                hx, hy, w = (h.x, h.y, h.w) if h else (e.x, e.y, 1.2 * SP)
                dx, dy = g.x - hx - w, abs(g.y - hy)
                if -0.8 < dx < 5 * SP and dy < 0.75 * SP + (0.6 * SP if h is None else 0):
                    # 两个声部共用一个音头时，附点归时值长的那个；一样长归符干朝下的
                    tie = 0.0
                    if h and h.shared:
                        tie = -0.01 * float(e.dur) - (0.001 if not e.up else 0)
                    cost = dx + 2.5 * dy + tie
                    if best is None or cost < best[0]:
                        best = (cost, e, h)
        if best:
            g.used = True
            marks[id(best[2] or best[1])].append((g.x, best[1]))
    for ms in marks.values():
        xs = sorted(x for x, _ in ms)
        n = 1 + sum(b - a > 1.2 for a, b in zip(xs, xs[1:]))
        ms[0][1].dots = max(ms[0][1].dots, n)


# MARK: 小节、调号、音高


@dataclass(eq=False, slots=True)
class Bar:
    left: float
    right: float
    system: System
    events: list[Event]
    time: tuple[int, int]
    fifths: int
    clefs: list[list[tuple]]  # 每行谱：[(x, 谱号, 移几个八度)]
    new_time: bool = False
    new_key: bool = False
    repeat_start: bool = False
    repeat_end: bool = False
    final: bool = False
    double: bool = False
    accidentals: list[Glyph] = field(default_factory=list)
    length: F = F(0)
    cost: float = 0.0  # 推算节奏时有多少说不通的地方
    pickup: bool = False
    marks: list = field(default_factory=list)  # 力度、表情文字等，见 marks.py
    after: list = field(default_factory=list)  # 小节末尾、后面没有主音的装饰音
    ending: tuple | None = None  # (第几遍, 是不是开头, 是不是结尾, 右边封不封口)

    @property
    def full(self) -> F:
        return F(4 * self.time[0], self.time[1])


@dataclass(slots=True)
class State:
    """跨系统、跨页延续的谱号、调号、拍号"""

    clefs: list[tuple] = field(default_factory=lambda: [("G", 0), ("F", 0)])
    fifths: int = 0
    time: tuple[int, int] = (4, 4)


def _clef_place(clef: tuple, place: int) -> int:
    """谱表上的位置 → 从 C0 起数的音级"""
    return place + (30 if clef[0] == "G" else 18) + 7 * clef[1]


def _signature(glyphs: list[Glyph], staff: Staff, clef: tuple, x0: float, x1: float, gap: float) -> tuple[int, list[Glyph]] | None:
    """紧跟在谱号或小节线后面、按固定顺序排的一串升降号；还原号表示取消旧调号"""
    row = sorted((g for g in glyphs if g.code in ACCIDENTALS and x0 < g.x < x1 and staff.top - 1.6 * SP < g.y < staff.bottom + 1.6 * SP), key=lambda g: g.x)
    out: list[Glyph] = []
    at = x0
    order = {1: "FCGDAEB", -1: "BEADGCF"}
    kind = None
    n = 0
    for g in row:
        if g.x - at > (2.2 * SP if out else gap):
            break
        a = ACCIDENTALS[g.code]
        step = STEPS[_clef_place(clef, staff.place(g.y)) % 7]
        if a in (1, -1):
            if kind not in (None, a) or n >= 7 or step != order[a][n]:
                break
            kind, n = a, n + 1
        elif a != 0 or kind is not None:
            break
        out.append(g)
        at = g.x
    return ((kind or 0) * n, out) if out else None


def _own(found: list, events: list[Event], before: int) -> list:
    """分清调号和第一个音自己的升降号。

    - 上下两行谱写着一样的一串（不止一个），肯定是调号
    - 紧贴着音头、又和它一样高的，是那个音自己的
    - 只有还原号的，要正好把原来的调号全部取消才算
    """
    heads = [h for e in events for h in e.heads]
    twin = found[0] and found[1] and found[0][0] == found[1][0] and len(found[0][1]) == len(found[1][1]) > 1
    out = []
    for f in found:
        while f and f[1] and not twin and any(0 < h.x - f[1][-1].x < 1.75 * SP * (1.6 if len(f[1]) > 1 else 1) and abs(h.y - f[1][-1].y) < 1.2 for h in heads):
            rest = f[1][:-1]
            f = (sum(ACCIDENTALS[g.code] for g in rest), rest) if rest else None
        if f and f[0] == 0 and len(f[1]) != abs(before):
            f = None
        out.append(f)
    # 只有一行谱上有的单个记号不可靠
    if (out[0] is None) != (out[1] is None) and len((out[0] or out[1])[1]) == 1:
        return [None, None]
    return out


def bars_of(systems: list[System], state: State) -> list[Bar]:
    out: list[Bar] = []
    for s in systems:
        up = s.staves[0]
        edges = [(b[0], b[1], b[2]) for b in s.bars]
        if not edges or edges[0][0] > up.left + 6:
            edges.insert(0, (up.left, up.left, []))
        if edges[-1][1] < up.right - 12:
            edges.append((up.right, up.right, []))
        mine = lambda i, g: s.staves[i].top - 2.6 * SP < g.y < s.staves[i].bottom + 2.6 * SP
        keyed: set[int] = set()
        first = min((min(h.x for h in e.heads) if e.heads else e.x for e in s.events), default=up.right)
        # 行首：谱号、调号
        head_end = edges[0][1]
        opening = list(state.clefs)
        for i in range(2):
            row = sorted((g for g in s.glyphs if g.code in CLEFS and g.x < first and mine(i, g)), key=lambda g: g.x)
            for k, g in enumerate(row):  # 行首的谱号后面可能马上又换一个小的
                state.clefs[i] = CLEFS[g.code]
                g.used = True
                if not k:
                    opening[i] = state.clefs[i]
                    head_end = max(head_end, g.x)
        found = [_signature(s.glyphs, s.staves[i], opening[i], head_end, first, 6.5 * SP) for i in range(2)]
        found = _own(found, s.events, state.fifths)
        fifths = found[0][0] if found[0] else found[1][0] if found[1] else 0
        changed = out == [] or fifths != state.fifths
        state.fifths = fifths
        for f in found:
            keyed |= {id(g) for g in (f[1] if f else [])}
        repeat = [g.x for g in s.glyphs if g.code in REPEAT_DOTS and any(t.top < g.y < t.bottom for t in s.staves)]
        for k in range(len(edges) - 1):
            a, b = edges[k][1], edges[k + 1][0]
            events = [e for e in s.events if a - 1.5 < (e.stem[0] if e.stem and e.grace else e.x) < b]
            if not [e for e in events if not e.grace]:
                # 反复结束和反复开始两组线之间，常常夹着新的调号、谱号
                if k:
                    f, low = _own([_signature(s.glyphs, s.staves[i], state.clefs[i], a, b, 5 * SP) for i in range(2)], [], state.fifths)
                    if f:
                        keyed |= {id(g) for g in f[1] + (low[1] if low else [])}
                        changed |= f[0] != state.fifths
                        state.fifths = f[0]
                for i in range(2):
                    for g in s.glyphs:
                        if k and g.code in CLEFS and a - 1 < g.x < b + 1 and mine(i, g):
                            state.clefs[i] = CLEFS[g.code]
                            g.used = True
                if b - (a if k else max(a, head_end + 3 * SP + max((g.x for f in found if f for g in f[1]), default=head_end) - head_end)) > 7 * SP:  # 什么都没写的空小节
                    bar = Bar(a, b, s, [], state.time, state.fifths, [[(a, state.clefs[0])], [(a, state.clefs[1])]])
                    bar.length = bar.full
                    out.append(bar)
                continue
            start = min(min(h.x for h in e.heads) if e.heads else e.x for e in events)
            bar = Bar(a, b, s, sorted(events, key=lambda e: e.x), state.time, state.fifths, [[], []])
            bar.repeat_start = any(-1 < x - a < 2.2 * SP for x in repeat)
            bar.repeat_end = any(-1 < b - x < 2.2 * SP for x in repeat)
            lines = edges[k + 1][2]
            bar.final = len(lines) > 1 and max(w for _, w in lines) > 1.6 and not bar.repeat_end
            bar.double = len(lines) > 1 and not bar.final and not bar.repeat_end
            # 拍号
            for i in range(2):
                digits = [g for g in s.glyphs if (0xE080 <= g.code <= 0xE089 or 0xF506 <= g.code <= 0xF50F) and a - 2 < g.x < min(b, start) and s.staves[i].top - 2 < g.y < s.staves[i].bottom + 2]
                common = [g for g in s.glyphs if g.code in (0xE08A, 0xE08B) and a - 2 < g.x < min(b, start) and s.staves[i].top - 2 < g.y < s.staves[i].bottom + 2]
                value = None
                if common:
                    value = (4, 4) if common[0].code == 0xE08A else (2, 2)
                elif digits:
                    mid = (min(g.y for g in digits) + max(g.y for g in digits)) / 2
                    num = lambda gs: int("".join(str(g.code - (0xE080 if g.code < 0xF000 else 0xF506)) for g in sorted(gs, key=lambda g: g.x)) or 0)
                    value = (num([g for g in digits if g.y < mid]), num([g for g in digits if g.y >= mid]))
                    if not value[0] or value[1] not in (1, 2, 4, 8, 16, 32):
                        value = None
                if value:
                    bar.new_time = bar.new_time or value != state.time or not out
                    state.time = bar.time = value
                    break
            if k:
                f, low = _own([_signature(s.glyphs, s.staves[i], state.clefs[i], a, start, 5 * SP) for i in range(2)], events, state.fifths)
                if f:
                    keyed |= {id(g) for g in f[1] + (low[1] if low else [])}
                    if f[0] != state.fifths:
                        changed = True
                        state.fifths = f[0]
            bar.fifths, bar.new_key, changed = state.fifths, changed, False
            for i in range(2):
                bar.clefs[i].append((a, state.clefs[i]))
                for g in sorted((g for g in s.glyphs if g.code in CLEFS and max(a, start - 1 if k == 0 else a) < g.x < b + 1 and mine(i, g) and not (k == 0 and g.x < start)), key=lambda g: g.x):
                    state.clefs[i] = CLEFS[g.code]
                    bar.clefs[i].append((g.x, state.clefs[i]))
                    g.used = True
            # 新调号写在小节线前面的（行末提醒、反复开始之前），后面已经没有音了，从下一小节起算
            last = max(max(h.x + h.w for h in e.heads) if e.heads else e.x + 4 for e in events)
            f, low = _own([_signature(s.glyphs, s.staves[i], state.clefs[i], last, b, b - last) for i in range(2)], [], state.fifths)
            if f and low and f[0] == low[0]:
                keyed |= {id(g) for g in f[1] + low[1]}
                state.fifths = f[0]
            bar.accidentals = [g for g in s.glyphs if g.code in ACCIDENTALS and a - 3 < g.x < b and id(g) not in keyed]
            out.append(bar)
    return out


OTTAVA = {0xE510: 0, 0xE511: 1, 0xE512: -1, 0xE513: -1, 0xE51C: -1, 0xE514: 0, 0xE515: 2, 0xE516: -2, 0xE51D: -2}  # 0：看画在谱上面还是下面


def _ottavas(system: System) -> list[tuple]:
    """八度记号管到的范围：[(左, 右, 哪行谱, 移几个八度)]"""
    out = []
    flat = [(min(x0, x1), max(x0, x1), y0) for x0, y0, x1, y1, _ in system.source.lines if abs(y0 - y1) < 0.05]
    flat += [(min(a[0], b[0]), max(a[0], b[0]), a[1]) for bend in system.source.bends for a, b in zip(bend, bend[1:]) if abs(a[1] - b[1]) < 0.05]
    walls = [(x0, min(y0, y1), max(y0, y1)) for x0, y0, x1, y1, _ in system.source.lines if abs(x0 - x1) < 0.05 and 1 < abs(y1 - y0) < 14]
    walls += [(a[0], min(a[1], b[1]), max(a[1], b[1])) for bend in system.source.bends for a, b in zip(bend, bend[1:]) if abs(a[0] - b[0]) < 0.05 and 1 < abs(a[1] - b[1]) < 14]
    for g in system.source.glyphs:
        if g.code not in OTTAVA:
            continue
        end, line = g.x + 8, None
        while True:  # 虚线可能是一小段一小段画的
            more = [f for f in flat if (abs(f[2] - line) < 0.4 if line is not None else g.y - 11 < f[2] < g.y + 4) and end - 3 < f[0] < end + 14 and f[1] > end]
            if not more:
                break
            far = max(more, key=lambda f: f[1])
            end, line = far[1], far[2]
        # 画在谱上面还是下面：记号本身说明了就听它的，否则看虚线末端的小钩朝哪边
        above = OTTAVA[g.code] >= 0
        if not OTTAVA[g.code] and line is not None:
            hook = [w for w in walls if abs(w[0] - end) < 1.5 and w[1] - 1 < line < w[2] + 1]
            if hook:
                above = (hook[0][1] + hook[0][2]) / 2 > line
        near = [(t.top - g.y, t) for t in system.source.staves if t.top > g.y - 4] if above else [(g.y - t.bottom, t) for t in system.source.staves if t.bottom < g.y + 4]
        if not near:
            continue
        target = min(near, key=lambda q: q[0])[1]
        for i, t in enumerate(system.staves):
            if t is target:
                g.used = True
                out.append((g.x - 3, end + 2, i, OTTAVA[g.code] or (1 if above else -1) * (2 if g.code == 0xE514 else 1)))
    return out


def _arcs(systems: list[System]) -> dict[int, list[tuple]]:
    """每条弧线归哪一行谱：看两头离哪一行的音近"""
    out: dict[int, list[tuple]] = {id(s): [] for s in systems}
    for page in {s.page: s.source for s in systems}.items():
        mine = [s for s in systems if s.page == page[0]]
        for arc in page[1].curves:
            best = None
            for s in mine:
                if not s.staves[0].top - 80 < arc[0][1] < s.staves[1].bottom + 80:
                    continue
                far = 0.0
                for x, y in arc[:2]:
                    d = min(abs(y - v) for t in s.staves for v in (t.top, t.bottom)) + 12
                    for e in s.events:
                        if e.heads and abs(e.x + 3 - x) < 11:
                            ys = [h.y for h in e.heads] + ([e.stem[1], e.stem[2]] if e.stem else [])
                            d = min(d, max(0.0, min(ys) - y, y - max(ys)))
                    far += d
                if best is None or far < best[0]:
                    best = (far, s)
            if best:
                out[id(best[1])].append(arc)
    return out


def ties(systems: list[System]) -> None:
    """延音线：两头各连着一个同样高的音头。跨行的画成两截"""
    arcs = _arcs(systems)
    hanging: list[tuple] = []  # 上一行末尾伸出去的：(音头, 弧线, 上一行)
    for s in systems:
        heads = [h for e in s.events if not e.grace for h in e.heads]
        first = min((h.x for h in heads), default=0)
        last = max((h.x for h in heads), default=0)
        pending = []
        for a, b, mid in sorted(arcs[id(s)]):
            taken = True
            off = 2.7 if mid > (a[1] + b[1]) / 2 else -2.7  # 往下弯的画在音头下面一点，往上弯的在上面一点
            left = [h for h in heads if -0.35 * h.w < a[0] - h.x - h.w * 0.6 < 9 and abs(a[1] - h.y) < 6.5 and not h.tie_start]
            right = [h for h in heads if -0.35 * h.w < h.x + h.w * 0.4 - b[0] < 9 and abs(b[1] - h.y) < 6.5 and not h.tie_stop]
            pairs = [(abs(a[1] - p.y - off) + abs(b[1] - q.y - off) + abs(a[0] - p.x - p.w) * 0.3 + abs(q.x - b[0]) * 0.3, p, q) for p in left for q in right
                     if abs(p.y - q.y) < 0.6 and p.staff == q.staff and q.x > p.x + p.w
                     and not any(abs(o.y - p.y) < 0.6 and p.x + 1 < o.x < q.x - 1 and o.staff == p.staff for o in heads)]
            if pairs:
                _, p, q = min(pairs, key=lambda t: t[0])
                p.tie_start = q.tie_stop = True
                q.tied = p
                s.tied.append(((a, b, mid), p, q))
            elif left and b[0] > last + 3 and b[0] > s.staves[0].right - 14:
                p = min(left, key=lambda h: abs(a[1] - h.y - off) + 0.3 * abs(a[0] - h.x - h.w))
                pending.append((p, (a, b, mid), s))
            elif right and a[0] < first and hanging:
                for q in sorted(right, key=lambda h: abs(b[1] - h.y - off)):
                    match = [t for t in hanging if t[0].staff == q.staff and not t[0].tie_start]
                    if match and q.tied is None:
                        q.tied = [t[0] for t in match]  # 音高要等上一行读完才知道，先记下候选
                        s.crossing.append(((a, b, mid), q, match))
                        break
                else:
                    taken = False
            else:
                taken = False
            if not taken:
                s.slurs.append((a, b, mid))
        for t in hanging:  # 下一行没有接上的
            if not any(t is c for x in s.crossing for c in x[2]):
                t[2].slurs.append(t[1])
        hanging = pending
    for t in hanging:
        t[2].slurs.append(t[1])


def untie(bars: list[Bar]) -> list[Bar]:
    """节奏算出来以后复查延音线：两个音时间上不是紧接着的，其实是连线（头尾碰巧一样高）。返回要重新定音高的小节"""
    where: dict[int, tuple] = {}
    now = F(0)
    for b in bars:
        for e in b.events:
            if e.start is not None:
                for h in e.heads:
                    where[id(h)] = (b, now + e.start, now + e.start + e.len)
        now += b.length
    changed = []
    for s in {id(b.system): b.system for b in bars}.values():
        for arc, p, q in s.tied:
            if id(p) not in where or id(q) not in where:
                continue
            (a, _, end), (b, start, _) = where[id(p)], where[id(q)]
            if start != end and max(a.cost, b.cost) < 1:
                p.tie_start = q.tie_stop = False
                q.tied = None
                s.slurs.append(arc)
                changed.append(b)
        used: list = []
        for arc, q, before in s.crossing:
            p = q.tied if isinstance(q.tied, Head) else None
            if p is not None and id(p) in where and id(q) in where:
                (a, _, end), (b, start, _) = where[id(p)], where[id(q)]
                if start != end and max(a.cost, b.cost) < 1:
                    p.tie_start = q.tie_stop = False
                    q.tied = p = None
                    changed.append(b)
            if p is None:
                q.tied = None
                s.slurs.append(arc)
            else:
                used.append(p)
        for t in _once(t for c in s.crossing for t in c[2]):
            if not any(t[0] is p for p in used):
                t[2].slurs.append(t[1])
    return changed


def _once(items) -> list:
    out: list = []
    for x in items:
        if not any(x is y for y in out):
            out.append(x)
    return out


def _inherit(h: Head) -> bool:
    """延音线连过来的音沿用前一个音的升降"""
    if isinstance(h.tied, list):
        same = [p for p in h.tied if p.step == h.step and p.octave == h.octave and not p.tie_start]
        if not same:
            h.tied = None
            return False
        h.tied = same[0]
        same[0].tie_start = h.tie_stop = True
    return h.tied is not None and h.tied.step == h.step


def _pitches(bar: Bar, ottavas: list[tuple] = ()) -> None:
    for i in range(2):
        staff = bar.system.staves[i]
        state: dict[int, int] = {}
        mine = [h for e in bar.events for h in e.heads if h.staff == i]
        for h in sorted(mine, key=lambda h: (h.x, -h.y)):
            clef = ([c for x, c in bar.clefs[i] if x <= h.x + 0.5] or [bar.clefs[i][0][1]])[-1]
            n = _clef_place(clef, staff.place(h.y))
            h.step = STEPS[n % 7]
            h.octave = n // 7 + sum(o[3] for o in ottavas if o[2] == i and o[0] < h.x + h.w / 2 < o[1])
            best = None
            for g in bar.accidentals:
                if 0 < h.x - g.x < 9 * SP and abs(g.y - h.y) < 1.6 and not any(o is not h and abs(o.y - h.y) < 1.2 and g.x < o.x < h.x - 1 for o in mine):
                    if best is None or g.x > best.x:
                        best = g
            if best:
                h.accidental = state[n] = ACCIDENTALS[best.code]
                best.used = True
            order = "FCGDAEB"[: bar.fifths] if bar.fifths > 0 else "BEADGCF"[: -bar.fifths] if bar.fifths < 0 else ""
            h.alter = state.get(n, (1 if bar.fifths > 0 else -1) if h.step in order else 0)
            if h.tied is not None and _inherit(h) and not best:
                h.alter = h.tied.alter  # 只管这一个音，后面同样高的音不跟着变


# MARK: 连音

RATIOS = {2: F(3, 2), 3: F(2, 3), 4: F(3, 4), 5: F(4, 5), 6: F(2, 3), 7: F(4, 7), 9: F(8, 9), 10: F(4, 5), 11: F(8, 11), 12: F(2, 3), 13: F(8, 13)}
UNITS = {F(2) ** -k for k in range(-2, 7)}


def _numbers(system: System) -> list[tuple]:
    """连音的数字：[(中心 x, 中心 y, (几个, 占几个的时间), 左界, 右界)]，没有方括号时左右界是 None"""
    # 方括号的两截线，外端都有一个小钩；可能是斜的。没有钩的可能是加线
    flat = []  # (左端 x, 左端 y, 右端 x, 右端 y)
    slant = lambda a, b: abs(b[0] - a[0]) > 0.8 and abs(a[1] - b[1]) < 0.9 * abs(a[0] - b[0]) + 0.1
    for bend in system.source.bends:
        if any(abs(a[0] - b[0]) < 0.3 and 1 < abs(a[1] - b[1]) < 9 for a, b in zip(bend, bend[1:])):
            flat += [(*min(a, b), *max(a, b)) for a, b in zip(bend, bend[1:]) if slant(a, b)]
    walls = [(x0, min(y0, y1), max(y0, y1)) for x0, y0, x1, y1, _ in system.source.lines if abs(x0 - x1) < 0.3 and 1 < abs(y1 - y0) < 9]
    for x0, y0, x1, y1, _ in system.source.lines:
        if 1 < abs(x1 - x0) < 150 and slant((x0, y0), (x1, y1)) and any((abs(w[0] - x0) < 0.7 and w[1] - 0.7 < y0 < w[2] + 0.7) or (abs(w[0] - x1) < 0.7 and w[1] - 0.7 < y1 < w[2] + 0.7) for w in walls):
            flat.append((*min((x0, y0), (x1, y1)), *max((x0, y0), (x1, y1))))
    raw = []
    for x, y, t, font, size in system.texts:
        if re.fullmatch(r"\d{1,2}(:\d{1,2})?", t):
            italic = bool(re.search("Ital|Obli|-It|MIt|It$", font))
            raw.append((x + 0.25 * size * len(t), y - 0.33 * size, t, italic, size))
    row: list[Glyph] = sorted((g for g in system.glyphs if 0xE880 <= g.code <= 0xE88A), key=lambda g: (round(g.y), g.x))
    k = 0
    while k < len(row):
        j = k + 1
        while j < len(row) and abs(row[j].y - row[k].y) < 0.5 and row[j].x - row[j - 1].x < 1.6 * SP:
            j += 1
        t = "".join(":" if g.code == 0xE88A else str(g.code - 0xE880) for g in row[k:j])
        raw.append(((row[k].x + row[j - 1].x) / 2 + 2, row[k].y - 2.5, t, True, 12.0))
        k = j
    out = []
    for x, y, t, italic, size in raw:
        n, _, m = t.partition(":")
        if not 2 <= int(n) <= 15:
            continue
        half = 0.3 * size * len(t)
        left = [f for f in flat if x - half - 9 < f[2] < x + 1 and abs(f[3] - y) < 5.5]
        right = [f for f in flat if x - 1 < f[0] < x + half + 9 and abs(f[1] - y) < 5.5]
        if left and right:
            out.append((x, y, (int(n), int(m) if m else 0), min(f[0] for f in left), max(f[2] for f in right)))
        elif italic:
            out.append((x, y, (int(n), int(m) if m else 0), None, None))
    return out


def _tuplets(bar: Bar, numbers: list[tuple]) -> None:
    """给每个连音数字找到它管的那几个音。

    数字不一定管整条符杠（常见的是只管后两个音），方括号也可能只画一截，所以在每个声部里找一段连续的音：
    时值加起来刚好凑成这个连音，位置又最贴近数字或方括号。
    """
    events = [e for e in bar.events if not e.grace and not e.full]
    lines: list[list[Event]] = []
    for st in (0, 1):
        rests = [e for e in events if e.staff == st and not e.heads]
        for up in (True, False):
            notes = [e for e in events if e.staff == st and e.heads and e.up is up]
            if notes:
                lines.append(notes)
                if rests:
                    lines.append(sorted(notes + rests, key=lambda e: e.x))
        both = [e for e in events if e.staff == st]
        lines.append(sorted(both, key=lambda e: e.x))
    groups: dict[int, list[Event]] = defaultdict(list)
    for e in events:
        if e.group is not None:
            groups[e.group].append(e)
    for es in groups.values():  # 一条符杠上的音，加上紧挨着的休止符；中间可能隔着别的声部的长音
        near = [e for e in events if not e.heads and es[0].x - 32 < e.x < es[-1].x + 32]
        lines.append(es)
        for st in {e.staff for e in es}:
            rests = [e for e in near if e.staff == st]
            if rests:
                lines.append(sorted(es + rests, key=lambda e: e.x))
    start = lambda e: min(h.x for h in e.heads) if e.heads else e.x
    stop = lambda e: max(h.x + h.w for h in e.heads) if e.heads else e.x + 5
    compound = bar.time[1] >= 8 and bar.time[0] % 3 == 0
    options = []
    for k, (x, y, (n, m), left, right) in enumerate(numbers):
        ratio = F(m, n) if m else RATIOS.get(n)
        if ratio is None or (n in (2, 4) and not m and not compound):  # 二连音、四连音只在 6/8 这类拍子里才有
            continue
        for line in lines:
            for a in range(len(line)):
                total = F(0)
                for b in range(a, min(a + 2 * n + 2, len(line))):
                    total += line[b].len
                    es = line[a : b + 1]
                    if total / n not in UNITS or len(es) < 2 or total > 8:
                        continue
                    one = es[0].group is not None and len({e.group for e in es if e.heads}) == 1
                    tips = [(e.stem[1] if e.up else e.stem[2]) if e.stem else e.y for e in es]
                    body = [v for e in es for v in ((e.stem[1], e.stem[2]) if e.stem else (e.y,))]
                    dy = min(min(abs(v - y) for v in tips), max(0.0, min(body) - y, y - max(body)) + 3)
                    if left is None:
                        if not one and len(es) != n:
                            continue
                        off = abs((start(es[0]) + stop(es[-1])) / 2 - x)
                        if es[0].stem and es[-1].stem:  # 有的软件按符干居中
                            off = min(off, abs((es[0].stem[0] + es[-1].stem[0]) / 2 - x))
                        if off > 9:
                            continue
                        cost = 1.4 * off + 0.5 * dy + (0 if one else 4)
                    else:
                        if any(left + 1 < start(e) + 3 < right - 1 and e not in es for e in line) or start(es[0]) > left + 9 or stop(es[-1]) < right - 26 or start(es[-1]) > right:
                            continue
                        cost = 0.25 * abs(start(es[0]) - left) + (0.4 if stop(es[-1]) > right else 0.15) * abs(stop(es[-1]) - right) + 0.5 * dy + (0 if one else 1)
                        cost += 2 * sum(start(e) < left - 5 for e in es)  # 方括号外面的音不该算进来，除非实在凑不齐
                    if min(e.dur for e in es) * n != total and len(es) != n:
                        cost += 1.5  # 不是一个个一样长的音
                    if all(e.dur != total / n for e in es):
                        cost += 6  # 几连音里总该有一个正好是那种时值的音
                    options.append((cost, k, es, ratio, n))
    # 一个音只归一个连音，一个数字只用一次。挑总体最贴合的分法：有一个数字没着落，要罚一大笔
    choices: dict[int, dict] = defaultdict(dict)
    for cost, k, es, ratio, n in options:
        key = frozenset(id(e) for e in es)
        if cost < (22 if numbers[k][3] is None else 32) and (key not in choices[k] or cost < choices[k][key][0]):
            choices[k][key] = (cost, es, ratio, n)
    states: list[tuple] = [(0.0, frozenset(), ())]
    for k in sorted(choices, key=lambda k: numbers[k][0]):
        grown = [(c + 40, taken, picked) for c, taken, picked in states]
        for key, option in sorted(choices[k].items(), key=lambda o: o[1][0])[:14]:
            grown += [(c + option[0], taken | key, (*picked, option)) for c, taken, picked in states if not taken & key]
        grown.sort(key=lambda t: t[0])
        states = grown[:80]
    for serial, (_, es, ratio, n) in enumerate(states[0][2], 1):
        for e in es:
            e.ratio, e.tuplet, e.count = ratio, serial, (n, ratio.numerator * n // ratio.denominator)


# MARK: 推算起拍


CLASH, SHORT = 0.15, 0.3


def _schedule(events: list[Event], full: F, free: bool) -> tuple[float, list[F], F]:
    """从左到右给每个音定起拍时间。

    同时开始的音对齐在同一列；下一列开始的时刻，一定是正在响的某个音结束的时刻。哪些音算同一列、
    哪个声部中途空着，都可能有歧义，所以同时保留几十种走法，取说不通的地方最少的一种。
    """
    es = sorted(events, key=lambda e: (e.x, e.staff))
    # 走法：(代价, 当前时刻, 当前列的 x, 正在响的 [(结束, 谱行, 符干方向)], 各音的起拍)
    beam: list[tuple] = [(0.0, F(0), None, (), ())]
    tail: dict[int, F] = {}
    sums: dict[tuple, F] = defaultdict(F)
    for e in reversed(es):
        sums[(e.staff, e.up)] += e.len
        tail[id(e)] = sums[(e.staff, e.up)]
    for i, e in enumerate(es):
        nxt: dict[tuple, tuple] = {}
        # 同一行谱两个声部的音头挨着或重合时，会左右错开画，横坐标差一个音头也算同时
        beside = [k for k in range(max(0, i - 5), i) if es[k].staff == e.staff and es[k].up != e.up and es[k].heads and e.heads
                  and min(abs(a.y - b.y) for a in es[k].heads for b in e.heads) < 0.6 * SP]

        # 反过来，两个声部的音隔得开、又没有交叉，同时弹的就该上下对齐；没对齐说明不是同时
        clear = []
        for k in range(max(0, i - 5), i):
            o = es[k]
            if o.staff == e.staff and o.up != e.up and None not in (o.up, e.up) and o.heads and e.heads and k not in beside and e.x - o.x > 4:
                high, low = (o, e) if o.up else (e, o)
                if max(h.y for h in high.heads) < min(h.y for h in low.heads):
                    clear.append(k)

        def push(cost: float, t: F, x: float, active: tuple, starts: tuple) -> None:
            key = (t, active)
            if key not in nxt or cost < nxt[key][0]:
                nxt[key] = (cost, t, x, active, starts)

        side = (e.staff, e.up) if e.heads else (e.staff, None)
        for cost, t, x, active, starts in beam:
            def start_at(when: F, base: float, col: float) -> None:
                end = when + e.len
                extra = 0.0
                live = [a for a in active if a[0] > when]
                clash = [a for a in live if a[1:] == side and side[1] is not None]
                if clash:
                    extra += CLASH  # 同一行谱、符干同方向，前一个还没完又起了一个
                if sum(a[1] == e.staff for a in live) >= 3:
                    extra += 1.0
                if end > full:
                    extra += 0 if free else 3.0
                push(base + extra, when, col, tuple(sorted([a for a in active if a[0] > when or a[0] == when] + [(end, *side)], key=str)), starts + (when,))

            if x is None:
                start_at(F(0), cost, e.x)
                continue
            d = e.x - x
            shifted = any(starts[k] == t for k in beside)
            same = any(s == t for s in starts[-6:]) and (d < 11 or shifted and d < 17)  # 前一个音带附点、后一个音带升降号时，会错开得更远
            if same:
                # 休止符、全音符的字形和普通音头左边对不齐，差一点点也算同一列
                # 隔得远、这个声部后面的音又填不满小节的，多半是前面藏了一个没画出来的休止符，不算同时
                loose = 2.1 if not e.heads or e.dur >= 4 or not es[i - 1].heads or es[i - 1].dur >= 4 else 0.9
                start_at(t, cost + (0 if d < loose else 0.95 if shifted and d >= 7.5 and tail[id(e)] < full - t else 0.02 if shifted else 0.12 + 0.03 * d if d < 7.5 else 0.6) + (0.9 if d >= loose and any(starts[k] == t for k in clear) else 0), x)
            if d >= 0.9 or not same:
                ends = sorted({a[0] for a in active if a[0] > t})
                for k, when in enumerate(ends[:4]):
                    if when >= full and not free:
                        break
                    start_at(when, cost + 1.0 * k + (0.1 if d < 7.5 else 0), e.x)
                back = full - tail[id(e)]
                if back > t and back not in ends:
                    start_at(back, cost + 0.8, e.x)
                if not ends:
                    start_at(t, cost + 5, e.x)
        if not nxt:
            return 99.0, [F(0)] * len(es), full
        beam = sorted(nxt.values(), key=lambda q: q[0])[:60]
    best = None
    for cost, t, _, active, starts in beam:
        by = {0: F(0), 1: F(0)}
        for e, st in zip(es, starts):
            by[e.staff] = max(by[e.staff], st + e.len)
        total = max(by.values())
        if not free:
            cost += SHORT * sum(v != full for v in by.values() if v) + (0 if total == full else 1.5)
        else:
            cost += 0.3 * (total != full) + 0.8 * sum(v != total for v in by.values() if v)
        if best is None or cost < best[0]:
            best = (cost, starts, total)
    order = {id(e): s for e, s in zip(es, best[1])}
    return best[0], [order[id(e)] for e in events], best[2]


def _solve(bar: Bar, numbers: list[tuple], free: bool = False) -> None:
    events = [e for e in bar.events if not e.grace]
    for e in events:
        if not e.heads and e.dur == 4:
            alone = all(o is e or o.staff != e.staff for o in events)
            e.full = alone or bar.full != 4
            if e.full:
                e.dur, e.dots = bar.full, 0
    # 整小节休止画在小节中间，不参与排队
    line = [e for e in events if not e.full]
    _tuplets(bar, numbers)
    for e in events:
        if e.full:
            e.start = F(0)
    if not line:
        bar.length = bar.full
        return

    def attempt() -> float:
        cost, starts, total = _schedule(line, bar.full, free)
        for e, st in zip(line, starts):
            e.start = st
        bar.length = total if free else bar.full
        return cost

    bar.cost = attempt()
    if bar.cost < 0.5:
        return
    if not free:
        cost, starts, total = _schedule(line, bar.full, True)
        if cost < 0.6 and total < bar.full:
            bar.cost, bar.length, bar.pickup = cost, total, True
            for e, st in zip(line, starts):
                e.start = st
            return
    if bar.cost < 1:
        return
    # 连音的数字常常只在前几组写，后面省略。算不通时，试着把一段音当成没标数字的连音，每次挑改善最大的一种
    groups: dict[int, list[Event]] = defaultdict(list)
    for e in line:
        if e.group is not None:
            groups[e.group].append(e)
    keep = lambda: [(e.ratio, e.tuplet, e.count, e.start) for e in line]

    def restore(saved: list) -> None:
        for e, v in zip(line, saved):
            e.ratio, e.tuplet, e.count, e.start = v

    for turn in range(6):
        if bar.cost < 0.6:
            break
        kinds: dict[tuple, list[list[Event]]] = defaultdict(list)
        for es in groups.values():
            for a in range(len(es)):
                for b in range(a + 1, min(a + 6, len(es))):
                    part = es[a : b + 1]
                    total = sum((e.len for e in part), F(0))
                    if any(e.tuplet is not None for e in part) or total / 3 not in UNITS or total > 3:
                        continue
                    kinds[(tuple(e.dur for e in part), len(part) == len(es))].append(part)
        trials = [[p] for ps in kinds.values() for p in ps] + [ps for (_, whole), ps in kinds.items() if whole and len(ps) > 1]
        best = None
        first = (bar.cost, keep(), bar.length)
        for trial in trials[:60]:
            for k, part in enumerate(trial):
                n = 6 if len(part) == 6 else 3
                for e in part:
                    e.ratio, e.tuplet, e.count = F(2, 3), 100 + 20 * turn + k, (n, n * 2 // 3)
            cost = attempt() + 0.25
            if cost < (best[0] if best else first[0] - 0.4):
                best = (cost, keep(), bar.length)
            restore(first[1])
            bar.length = first[2]
        if not best:
            break
        bar.cost, saved, bar.length = best
        restore(saved)
    if bar.cost < 1 or free:
        return
    # 拍号没有画出来，或者是弱起、被反复记号分开的小节：长度不按拍号，看音自己够不够说得通
    free = True
    cost, starts, total = _schedule(line, bar.full, True)
    if cost < 0.5 and total != bar.full:
        bar.cost, bar.length, bar.pickup = cost + 0.4, total, True
        for e, st in zip(line, starts):
            e.start = st
