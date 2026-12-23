#!/usr/bin/env python3
"""从乐谱软件导出的矢量 PDF 直接读出音符，不做图像识别。

用法：mutool trace 乐谱.pdf 1-76 > 乐谱.xml && read_pdf.py 乐谱.xml 输出目录
适用于用 SMuFL 字体（Bravura 等）排的双行钢琴谱：每个音头、指法、休止符都是带编码的字符，坐标是精确的。
每条练习写成一个 MusicXML，并逐小节检查拍数；对不上的都会列出来。
"""
import pickle, re, sys
from collections import defaultdict
from fractions import Fraction as F
from itertools import combinations, product
from pathlib import Path

HEADS = {0xF4BE: F(1), 0xE0A4: F(1), 0xF4BD: F(2), 0xE0A3: F(2), 0xF4BC: F(4), 0xE0A2: F(4)}
RESTS = {0xE4E3: F(4), 0xE4E4: F(2), 0xE4E5: F(1), 0xE4E6: F(1, 2), 0xE4E7: F(1, 4), 0xE4E8: F(1, 8)}
FLAGS = {0xE240: 1, 0xE241: 1, 0xE242: 2, 0xE243: 2, 0xE244: 3, 0xE245: 3}
CLEFS = {0xE050: "G", 0xF472: "G", 0xE062: "F", 0xF474: "F"}
ACC = {0xE262: 1, 0xE260: -1, 0xE261: 0}
ARTIC = {0xE4A2: "staccato", 0xE4A3: "staccato", 0xE4A0: "accent", 0xE4A1: "accent", 0xE4A4: "tenuto", 0xE4A5: "tenuto", 0xE4AC: "strong-accent"}
DYNAMICS = {0xE520: "p", 0xE522: "f", 0xE52B: "pp", 0xE52C: "mp", 0xE52D: "mf", 0xE52F: "ff", 0xE539: "sfz"}
FINGER = {0xED10 + i: i for i in range(1, 6)}
DOT, REPEAT_DOT, TRIPLET, COMMON, CUT, TRILL, MORDENT = 0xE1E7, 0xE044, 0xE883, 0xE08A, 0xE08B, 0xE566, 0xE56C
OTTAVA = {0xE510, 0xE511}
STEPS = "CDEFGAB"


class Glyph:
    def __init__(s, code, x, y, size): s.code, s.x, s.y, s.size = code, x, y, size


def parse(path):
    """每页：音乐字符、文字、直线、填充多边形。"""
    raw = Path(path).read_text(encoding="utf-8", errors="replace")
    un = lambda c: chr(int(c[3:-1], 16)) if c.startswith("&#x") else {"&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": '"', "&apos;": "'"}.get(c, c)
    for page in re.findall(r"<page[^>]*>.*?</page>", raw, re.S):
        glyphs, texts, lines, fills = [], [], [], []
        for m in re.finditer(r'<fill_text[^>]*transform="([^"]*)"[^>]*>(.*?)</fill_text>', page, re.S):
            a, _, _, d, e, f = map(float, m[1].split())
            for sp in re.finditer(r'<span font="([^"]*)"[^>]*trm="([^"]*)"[^>]*>(.*?)</span>', m[2], re.S):
                size, word, first = float(sp[2].split()[0]) * a, "", None
                for g in re.finditer(r'<g unicode="([^"]*)" glyph="\d+" x="([-\d.]+)" y="([-\d.]+)"', sp[3]):
                    c, x, y = un(g[1]), e + a * float(g[2]), f + d * float(g[3])
                    if sp[1] == "Bravura": glyphs.append(Glyph(ord(c[0]), x, y, size))
                    else: word += c; first = first or (x, y)
                if word.strip(): texts.append((*first, word, sp[1], size))
        for m in re.finditer(r"<(stroke_path|fill_path)([^>]*)>(.*?)</\1>", page, re.S):
            t = list(map(float, re.search(r'transform="([^"]*)"', m[2])[1].split()))
            pts = [(t[0] * float(p[0]) + t[4], t[3] * float(p[1]) + t[5]) for p in re.findall(r'<(?:moveto|lineto) x="([-\d.]+)" y="([-\d.]+)"', m[3])]
            curved = "<curveto" in m[3]
            if m[1] == "stroke_path" and len(pts) == 2: lines.append((*pts[0], *pts[1], float(re.search(r'linewidth="([\d.]+)"', m[2])[1]) * abs(t[0])))
            elif m[1] == "fill_path":
                if curved:
                    c = re.findall(r'<curveto x1="([-\d.]+)" y1="([-\d.]+)" x2="([-\d.]+)" y2="([-\d.]+)" x3="([-\d.]+)" y3="([-\d.]+)"', m[3])
                    if c and pts: fills.append(("slur", pts[0], (t[0] * float(c[0][4]) + t[4], t[3] * float(c[0][5]) + t[5]), t[3] * float(c[0][1]) + t[5], t[0] * float(c[0][0]) + t[4]))
                else: fills.append(("poly", pts))
        yield glyphs, texts, lines, fills, []


class Staff:
    def __init__(s, ys): s.ys = ys; s.top, s.bottom, s.sp = ys[0], ys[-1], (ys[-1] - ys[0]) / 4
    def place(s, y): return round((s.bottom - y) / (s.sp / 2))  # 0 = 最下线，每一级是半个线间


class Event:
    """一个和弦或休止符。"""
    def __init__(s, staff, x, dur, heads=(), rest=False):
        s.staff, s.x, s.dur, s.heads, s.rest = staff, x, dur, list(heads), rest
        s.stem = None; s.up = None; s.dots = 0; s.artic = set(); s.fingers = []; s.start = None; s.tuplet = False; s.grace = False; s.beams = 0; s.graces = []; s.beam = None; s.orn = None; s.voice = 1; s.slash = False
        s.ties = set(); s.slur_start = 0; s.slur_stop = 0
    @property
    def length(s):
        d = s.dur * (2 - F(1, 2 ** s.dots))
        return d * F(2, 3) if s.tuplet else d
    @property
    def y0(s): return min(h.y for h in s.heads)
    @property
    def y1(s): return max(h.y for h in s.heads)


def systems(lines):
    """横线五条一组成谱表，两行谱表成一个系统。"""
    ys = sorted({round(l[1], 2) for l in lines if abs(l[1] - l[3]) < 0.01 and l[2] - l[0] > 90 and l[4] < 0.8})
    span = {round(l[1], 2): (min(l[0], l[2]), max(l[0], l[2])) for l in lines if abs(l[1] - l[3]) < 0.01 and l[2] - l[0] > 90 and l[4] < 0.8}
    staves, k = [], 0
    while k + 4 < len(ys):
        g = ys[k:k + 5]; d = [b - a for a, b in zip(g, g[1:])]
        if max(d) - min(d) < 0.15 and 4 < d[0] < 6: staves.append(Staff(g)); k += 5
        else: k += 1
    return [(staves[i], staves[i + 1], *span[staves[i].ys[0]]) for i in range(0, len(staves) - 1, 2)]


def read_system(sysm, page, number):
    up, low, x0, x1 = sysm; staves = (up, low); sp = up.sp
    glyphs, texts, lines, fills = page[:4]
    lo, hi = up.top - 13 * sp, low.bottom + 12 * sp
    G = [g for g in glyphs if lo < g.y < hi and x0 - 8 < g.x < x1 + 12]
    vert = [(l[0], min(l[1], l[3]), max(l[1], l[3]), l[4]) for l in lines if abs(l[0] - l[2]) < 0.05 and x0 - 3 < l[0] < x1 + 3]
    ledgers = [(min(l[0], l[2]), max(l[0], l[2]), l[1]) for l in lines if abs(l[1] - l[3]) < 0.01 and 2 < abs(l[2] - l[0]) < 30]
    bars = sorted({(round(v[0], 1), v[3] > 2) for v in vert if abs(v[1] - up.top) < 1 and abs(v[2] - low.bottom) < 1})
    stems = [v for v in vert if not (abs(v[1] - up.top) < 1 and abs(v[2] - low.bottom) < 1) and v[3] < 0.8 and v[2] - v[1] > 1.5 * sp * 0.6]
    beams = []
    for f in fills:
        if f[0] == "poly" and len(f[1]) >= 4:
            xs, ys = [p[0] for p in f[1]], [p[1] for p in f[1]]
            if lo < min(ys) and max(ys) < hi and max(xs) - min(xs) > 3:
                a, b = min(xs), max(xs); ya = [y for x, y in f[1] if x - a < 0.3]; yb = [y for x, y in f[1] if b - x < 0.3]
                if ya and yb and abs((max(ya) - min(ya)) - (max(yb) - min(yb))) < 0.4 and 1 < max(ya) - min(ya) < 3.4: beams.append((a, sum((min(ya), max(ya))) / 2, b, sum((min(yb), max(yb))) / 2))

    def near(y, x=None, w=0):
        """音头属于哪行谱表：看加线从哪边连过来，没有加线就看远近。"""
        for i, s in enumerate(staves):
            if s.top - 0.8 * sp < y < s.bottom + 0.8 * sp: return i
        for i, s in enumerate(staves):
            edge, sign = (s.top, -1) if y < s.top else (s.bottom, 1)
            n = int((abs(y - edge) + 0.2 * sp) / sp); need = [edge + sign * k * sp for k in range(1, n + 1)]
            if need and all(any(abs(l[2] - q) < 0.5 and l[0] - 1 < x + w / 2 < l[1] + 1 for l in ledgers) for q in need): return i
        return -1 if w else 0 if y < (up.bottom + low.top) / 2 else 1

    events, used = [], set()
    heads = [Glyph(g.code, g.x, g.y, g.size) for g in G if g.code in HEADS]  # 上下两行谱会看到同一批字符，各用各的副本
    for g in heads: g.small = g.size < 16; g.w = (1.32 if HEADS[g.code] < 4 else 1.8) * g.size / 4; g.staff = near(g.y, g.x, g.w); g.dots = 0; g.shared = False
    heads = [g for g in heads if g.staff >= 0]  # 没有加线连过来的，是上一行或下一行谱的音
    # 符干连着的音头是一个和弦
    groups = defaultdict(list)
    for g in heads:
        if HEADS[g.code] == 4: continue
        # 两个声部可以共用一个音头，上下各有一根符干，所以碰到的符干都算；重叠画两个音头的，各归各的符干
        touch = [k for k, v in enumerate(stems) if min(abs(v[0] - g.x), abs(v[0] - g.x - g.w)) < 1.1 and v[1] - 0.45 * sp < g.y < v[2] + 0.45 * sp]
        if len(touch) > 1:
            # 音排得密时，后一个音的符干会贴到前一个音头上。符干在右边的必须朝上（下端有音头），在左边的必须朝下（上端有音头）
            def real(k):
                v = stems[k]; right = abs(v[0] - g.x - g.w) < abs(v[0] - g.x)
                return any(abs(v[0] - (h.x + h.w if right else h.x)) < 1.1 and abs(h.y - (v[2] if right else v[1])) < 0.6 * sp for h in heads)
            touch = [k for k in touch if real(k)] or touch
        same = [o for o in heads if abs(o.x - g.x) < 1 and abs(o.y - g.y) < 0.5]
        if len(same) == 2 and len(touch) == 2:
            # 符干朝上的在右边
            touch.sort(key=lambda k: stems[k][0]); touch = [touch[same.index(g)]]; g.shared = True
        elif len(same) > 1: print(f"  {number}：{g.x:.0f},{g.y:.0f} 处重叠了 {len(same)} 个音头、{len(touch)} 根符干")
        elif len(touch) == 2: g.shared = True
        if not touch: print(f"  {number}：第 {g.x:.0f},{g.y:.0f} 处的音头没有符干")
        for n, k in enumerate(touch):
            if n: o = Glyph(g.code, g.x, g.y, g.size); o.__dict__.update(g.__dict__); g = o
            groups[k].append(g)
    for k, hs in groups.items():
        v = stems[k]; head = hs[0]; e = Event(max(set(h.staff for h in hs), key=[h.staff for h in hs].count), min(h.x for h in hs), HEADS[head.code], hs)
        ys = [h.y for h in hs]; e.up = (v[2] - max(ys)) < (min(ys) - v[1]); e.stem = (v[0], v[1] if e.up else v[2]); e.grace = head.small
        e.x = v[0] - max(h.w for h in hs) if e.up else v[0]  # 二度和弦的音头会错开，以符干那一侧为准
        end = e.stem[1]
        n = 0
        for b in beams:
            if b[0] - 0.8 <= v[0] <= b[2] + 0.8:
                y = b[1] + (b[3] - b[1]) * ((v[0] - b[0]) / max(0.01, b[2] - b[0]))
                if v[1] - 1.5 < y < v[2] + 1.5: n += 1; e.beam = b if e.beam is None or b[2] - b[0] > e.beam[2] - e.beam[0] else e.beam
        for g in G:
            if g.code in FLAGS and abs(g.x - v[0]) < 1.2 and abs(g.y - end) < 1.2 * sp: n = max(n, FLAGS[g.code])
        if n: e.dur = F(1, 2 ** n)
        elif any(HEADS[h.code] == 1 for h in hs): e.dur = F(1)
        e.beams = n; events.append(e)
    whole = sorted((g for g in heads if HEADS[g.code] == 4), key=lambda g: (g.staff, g.x))
    for g in whole:
        for e in events:
            if e.dur == 4 and e.stem is None and e.staff == g.staff and abs(e.x - g.x) < 10: e.heads.append(g); break
        else: events.append(Event(g.staff, g.x, F(4), [g]))
    for g in G:
        if g.code in RESTS and g.size > 16: events.append(Event(near(g.y, g.x), g.x, RESTS[g.code], [], True)); events[-1].y = g.y
    # 附点
    for g in G:
        if g.code != DOT: continue
        cand = []
        for e in events:
            for h in (e.heads or [None]):
                hx, hy, w = (h.x, h.y, h.w) if h else (e.x, e.y, 1.2 * sp)
                dx = g.x - hx - w
                # 共用音头的附点，归时值长的那个声部；一样长就归符干朝下的
                if h and h.shared and any(o is not e and any(abs(q.x - h.x) < 1 and abs(q.y - h.y) < 0.5 for q in o.heads) and (o.dur, e.up or False) > (e.dur, o.up or False) for o in events): continue
                if -0.5 < dx < 4.6 * sp and abs(g.y - hy) < 0.75 * sp + (0.6 * sp if h is None else 0): cand.append((dx + 3 * abs(g.y - hy), e, h))
        cand = [c for c in cand if c[0] < min(c[0] for c in cand) + 0.01][:1] if cand else []
        if cand:
            _, e, h = cand[0]
            e.dotx = getattr(e, "dotx", []) + [g.x]; xs = sorted(e.dotx); e.dots = 1 + sum(b - a > 1.6 for a, b in zip(xs, xs[1:]))
            g.used = True
    return dict(staves=staves, sp=sp, G=G, events=events, bars=bars, texts=[t for t in texts if lo < t[1] < hi], slurs=[f for f in fills if f[0] == "slur" and lo < f[1][1] < hi], beams=beams, x0=x0, x1=x1, lines=lines, page=page)


def clef_pitch(clef, place): return place + (30 if clef == "G" else 18)  # 从 C0 起的音级数：G 谱号最下线 E4 = 30，F 谱号 G2 = 18


def fifths_of(accs):
    s = [ACC[a.code] for a in accs]
    return len(s) if all(v == 1 for v in s) else -len(s) if all(v == -1 for v in s) else 0


def key_alter(fifths, step): return 1 if fifths > 0 and step in "FCGDAEB"[:fifths] else -1 if fifths < 0 and step in "BEADGCF"[:-fifths] else 0


class Measure:
    def __init__(s): s.events = [[], []]; s.length = F(0); s.beats = None; s.fifths = 0; s.clefs = [[], []]; s.start_repeat = s.end_repeat = False; s.words = []; s.dyn = []; s.problem = None; s.time_change = None; s.number = 0; s.ottava = []; s.volta = None; s.key_change = None


def exercise(number, parts, report):
    """把几个系统接成一条练习。"""
    measures, clefs, fifths, time = [], ["G", "G"], 0, None
    for s in parts:
        sp, staves, G, ev = s["sp"], s["staves"], s["G"], sorted(s["events"], key=lambda e: e.x)
        bars = s["bars"]; xs = [b[0] for b in bars]
        # 相距很近的几条线是同一处小节线（终止线、反复记号）
        groups = []
        for b in bars:
            if groups and b[0] - groups[-1][-1][0] < 2.2 * sp: groups[-1].append(b)
            else: groups.append([b])
        edges = [(g[0][0], g[-1][0], g) for g in groups]
        if edges[0][0] > s["x0"] + 3: edges.insert(0, (s["x0"], s["x0"], []))
        rep = [g.x for g in G if g.code == REPEAT_DOT and any(t.top < g.y < t.bottom for t in staves)]
        first_x = min(e.x for e in ev)
        inside = lambda g, i: staves[i].top - 2.2 * sp < g.y < staves[i].bottom + 2.2 * sp
        for i in range(2):
            for g in G:
                if g.code in CLEFS and g.x < edges[0][1] + 6 * sp and inside(g, i): clefs[i] = CLEFS[g.code]; g.clef_used = True
        sig = [g for g in G if g.code in ACC and g.size > 16 and inside(g, 0)]
        clef_x = max(g.x for g in G if g.code in CLEFS and g.x < edges[0][1] + 6 * sp)
        def signature(from_x, limit_x, gap):
            """谱号或小节线后面紧挨着、按调号顺序排的一串升降号；还原号（取消旧调号）也算进来。"""
            out, x, order = [], from_x, {1: "FCGDAEB", -1: "BEADGCF"}
            for g in sorted((g for g in sig if from_x < g.x < limit_x), key=lambda g: g.x):
                if g.x - x > (1.7 * sp if out else gap): break
                same = [o for o in out if o.code == g.code]; a = ACC[g.code]; n = clef_pitch(clefs[0], staves[0].place(g.y)) % 7
                if a and (len(same) >= 7 or STEPS[n] != order[a][len(same)]): break
                out.append(g); x = g.x
            return out
        head = signature(clef_x, first_x, 5.5 * sp)
        while head and any(0 < h.x - head[-1].x < 2.2 * sp and abs(h.y - head[-1].y) < 0.3 * sp for e in ev for h in e.heads): head.pop()  # 是第一个音自己的升降号
        fifths = fifths_of(head); keyed = {id(g) for g in head}; [setattr(g, "key", True) for g in head]
        for g in G:
            if g.code in ACC and g.x <= (max((h.x for h in head), default=0) + 0.5) and head: (keyed.add(id(g)), setattr(g, "key", True))
        for k in range(len(edges) - 1):
            a, b = edges[k][1], edges[k + 1][0]
            m = Measure(); m.number = len(measures) + 1; mine = [e for e in ev if a - 1 < e.x < b]
            if not mine:
                # 反复结束和反复开始两组线之间常常夹着新谱号
                for i in range(2):
                    for g in G:
                        if g.code in CLEFS and a - 1 < g.x < b + 0.5 and inside(g, i) and k > 0: clefs[i] = CLEFS[g.code]; g.clef_used = True
                continue
            m.start_repeat = any(0 < x - a < 2 * sp for x in rep); m.end_repeat = any(0 < b - x < 2 * sp for x in rep)
            digits = sorted((g for g in G if 0xE080 <= g.code <= 0xE089 and a - 2 < g.x < b and inside(g, 0)), key=lambda g: (g.y, g.x))
            common = [g for g in G if g.code in (COMMON, CUT) and a - 2 < g.x < b and inside(g, 0)]
            if common: time = (4, 4) if common[0].code == COMMON else (2, 2); m.time_change = time
            elif digits:
                mid = (staves[0].top + staves[0].bottom) / 2; val = lambda gs: int("".join(str(g.code - 0xE080) for g in sorted(gs, key=lambda g: g.x)))
                time = (val([g for g in digits if g.y < mid + 0.5 * 0]), val([g for g in digits if g.y >= mid])); m.time_change = time
            if k > 0:
                change = signature(a, min(e.x for e in mine), 3 * sp)
                if any(0 < h.x - g.x < 4 * sp and abs(h.y - g.y) < 0.3 * sp for g in change for e in mine for h in e.heads): change = []  # 是第一个音自己的升降号
                if change and len(change) >= 1 and not any(0 < h.x - g.x < 2.9 * sp for g in change for e in mine for h in e.heads if abs(h.y - g.y) < 1.2 * sp):
                    f = [g for g in change if ACC[g.code] != 0]
                    fifths = fifths_of(f); m.key_change = fifths; [(keyed.add(id(g)), setattr(g, "key", True)) for g in G if g.code in ACC and a < g.x <= change[-1].x + 0.5]
            m.beats, m.fifths = time, fifths
            for i in range(2):
                m.clefs[i].append((a, clefs[i]))
                for g in sorted((g for g in G if g.code in CLEFS and a + 0.5 * sp < g.x < b + 0.5 and inside(g, i) and not (k == 0 and g.x < a + 6 * sp)), key=lambda g: g.x):
                    clefs[i] = CLEFS[g.code]; m.clefs[i].append((g.x, clefs[i])); g.clef_used = True
            m.x = (a, b); m.sys = s; m.accs = [g for g in G if g.code in ACC and a - 1 < g.x < b and id(g) not in keyed]
            m.trip = [g for g in G if g.code == TRIPLET and a < g.x < b]
            m.mine = mine; measures.append(m)
    for m in measures: solve(m, report, number)
    # 记号“3”往往只写在前几组
    if any(m.trip for m in measures):
        for m in measures:
            if not m.problem: continue
            groups = defaultdict(list)
            for e in m.mine:
                if e.beam and not e.grace: groups[e.beam].append(e)
            full = F(4 * m.beats[0], m.beats[1]); can = [b for b, es in groups.items() if sum(e.length / (F(2, 3) if e.tuplet else 1) for e in es) * F(2, 3) in (F(1, 2), 1, 2, F(3, 2), 3, 4, F(1, 4))]
            kinds = sorted({(e.dur, len(groups[b]), e.staff) for b in can for e in groups[b][:1]})
            tries = [[b for b in can if (groups[b][0].dur, len(groups[b]), groups[b][0].staff) in pick] for n in range(len(kinds), 0, -1) for pick in combinations(kinds, n)]
            if len(can) <= 9: tries += [list(c) for n in range(1, len(can) + 1) for c in combinations(can, n)]
            for t in tries:
                solve(m, report, number, t)
                if not m.problem: break
            else: solve(m, report, number)
    partial(measures)
    for m in measures:
        pitches(m)
        for e in m.mine: e.m = m.number
    if report is not None: attach(measures, report, number)
    return measures


def partial(ms):
    """弱起，以及反复记号把一小节分成两半的地方：前后两半加起来正好一小节就没问题。"""
    for k, m in enumerate(ms):
        if not m.problem or "拍数不对" not in m.problem: continue
        full = F(4 * m.beats[0], m.beats[1])
        if m.length >= full: continue
        around = [ms[k - 1]] if k else []; around += [ms[k + 1]] if k + 1 < len(ms) else []
        pickup = ms[0].length if ms[0].length < full else None
        if k == 0 or any(o.length + m.length == full for o in around) or (pickup and m.length + pickup == full):
            m.problem = None; m.partial = True


def solve(m, report, number, assume=False):
    """按横坐标从左到右推算起拍：下一个起拍点就是正在响的音里最早结束的那个。"""
    main = [e for e in m.mine if not e.grace]; total = F(4 * m.beats[0], m.beats[1])
    sp = m.sys["sp"]
    for e in main: e.tuplet = False
    groups = defaultdict(list)
    for e in main:
        if e.beam: groups[e.beam].append(e)
    for g in m.trip:
        # “3”在梁的中间上下方：标的是离它最近的一组
        c = []
        for b, es in groups.items():
            x = (b[0] + b[2]) / 2
            if b[0] - 6 < g.x < b[2] + 6: c.append((abs(g.x + 2 - x) + 0.6 * abs(g.y - (b[1] + b[3]) / 2), b))
        if c: [setattr(e, "tuplet", True) for e in groups[min(c)[1]]]
        else:
            # 没有梁的三连音：横坐标上夹着它的三个音
            near = sorted((e for e in main if abs(e.x - g.x) < 14 * sp), key=lambda e: abs(e.x + 3 - g.x)); same = [e for e in near if e.staff == near[0].staff][:3]
            [setattr(e, "tuplet", True) for e in same]
    if assume is not False:
        for b, es in groups.items(): [setattr(e, "tuplet", b in assume) for e in es]
    def run(near, voices, twin):
        """near：横坐标差多少以内算同时；voices：同一行谱表两个声部的音头会互相让开，可以差多少。"""
        cols = []
        for e in sorted(main, key=lambda e: e.x):
            d = e.x - cols[-1][0] if cols else 99
            clash = cols and any(o.staff == e.staff and not o.rest and not e.rest and (o.up == e.up and o.stem and e.stem) for o in cols[-1][1])
            other = cols and any(o.staff == e.staff for o in cols[-1][1])
            if clash and twin and d < twin * sp and all(o.length >= total for o in cols[-1][1] if o.staff == e.staff): cols[-1][1].append(e); continue  # 长音和短音都朝上，并排写
            if not clash and d < (voices if other else near) * sp: cols[-1][1].append(e)
            else: cols.append((e.x, [e]))
        t, active = F(0), []
        for k, (x, es) in enumerate(cols):
            if k: 
                ends = [q for q in active if q > t]
                if not ends: return None
                t = min(ends)
            for e in es: e.start = t; active.append(t + e.length)
        return max(active)
    # 一行谱表里只有一个休止符，就是整小节休止，画在小节中间，不参与排列
    for i in range(2):
        es = [e for e in main if e.staff == i]
        if len(es) == 1 and es[0].rest and es[0].dur * (2 if es[0].dur < 4 else 1) >= total: es[0].dur, es[0].dots, es[0].start = total, 0, F(0); main = [e for e in main if e is not es[0]]; m.rest_bar = getattr(m, "rest_bar", set()) | {i}
    m.length = total
    def check():
        end = run(*limits)
        if end != total: return f"第 {m.number} 小节拍数不对：{end}，应为 {total}", end or total
        # 每行谱表也要填满
        for i in range(2):
            at = F(0)
            for a, b in sorted((e.start, e.start + e.length) for e in main if e.staff == i):
                if a > at: return f"第 {m.number} 小节{'右' if i == 0 else '左'}手从第 {at} 拍起有空", total
                at = max(at, b)
            for up in (True, False):
                line = sorted((e for e in main if e.staff == i and e.stem and e.up == up), key=lambda e: e.start)
                for a, b in zip(line, line[1:]):
                    if b.start < a.start + a.length and not limits[2]: return f"第 {m.number} 小节{'右' if i == 0 else '左'}手同一声部的音叠在一起", total
            if 0 < at < total: return f"第 {m.number} 小节{'右' if i == 0 else '左'}手少 {total - at} 拍", total
        return None, total
    # 共用音头的声部，单看音头分不清是二分还是四分，几种都试
    open_heads = [e for e in main if e.heads and not e.beams and any(h.shared for h in e.heads)]
    for e in open_heads: e.seen = getattr(e, "seen", (e.dur, e.dots))
    choices = [[e.seen] + [c for c in ((F(1), 0), (F(1), 1), (F(2), 0), (F(2), 1)) if c != e.seen and (c[0] == 1 or e.seen[0] == 2)] for e in open_heads] if len(open_heads) <= 4 else [[e.seen] for e in open_heads]
    first = None; usual = ((0.5, 1.6, 0), (0.9, 1.6, 0), (0.3, 0.3, 0), (0.5, 0.5, 0), (0.9, 2.2, 0), (1.4, 2.2, 0), (0.2, 1.4, 0))
    for picked, spacings in [(p, w) for w in (usual, ((0.5, 1.6, 3.2),)) for p in sorted(product(*choices), key=lambda p: sum(c != e.seen for c, e in zip(p, open_heads)))]:
        for e, c in zip(open_heads, picked): e.dur, e.dots = c
        for limits in spacings:
            m.problem, m.length = check()
            if first is None: first = (picked, limits)
            if not m.problem: return
    for e, c in zip(open_heads, first[0]): e.dur, e.dots = c
    limits = first[1]; m.problem, m.length = check()


def pitches(m):
    sp = m.sys["sp"]; staves = m.sys["staves"]
    for i in range(2):
        state = {}
        for e in sorted((e for e in m.mine if any(h.staff == i for h in e.heads)), key=lambda e: e.x):
            for h in e.heads:
                if h.staff != i: continue
                clef = ([c for x, c in m.clefs[i] if x <= h.x + 0.5] or [m.clefs[i][0][1]])[-1]; n = clef_pitch(clef, staves[i].place(h.y)); h.step, h.octave = STEPS[n % 7], n // 7
                acc = [a for a in m.accs if 0 < h.x - a.x < 8 * sp and abs(a.y - h.y) < 0.35 * sp and not any(o is not h and abs(o.y - h.y) < 0.3 * sp and a.x < o.x < h.x - 1 for o in (q for e2 in m.mine for q in e2.heads))]
                h.acc = None
                if acc: h.acc = ACC[acc[0].code]; state[n] = h.acc; acc[0].done = True
                h.alter = state.get(n, key_alter(m.fifths, h.step))
    for a in ():
        if not getattr(a, "done", False): m.problem = (m.problem or "") + f"；第 {m.number} 小节有个升降号没有归属"


FINGER_W = {1: 3.1, 2: 4.4, 3: 4.2, 4: 4.6, 5: 4.3, 6: 4.4}


def attach(measures, report, number):
    """指法、演奏记号、装饰音、力度、连线。每个符号都要有归属，没有归属的记进 report。"""
    for m in measures: voices(m); graces(m)
    seen = []
    for m in measures:
        if m.sys not in seen: seen.append(m.sys)
    systems_ = [(s, [m for m in measures if m.sys is s]) for s in seen]; [fines.pop(k) for k in list(fines) if k[0] == number]
    slurs = []
    for k, (s, ms) in enumerate(systems_):
        ev = [e for m in ms for e in m.mine]; fingers(s, ev, report, number); signs(s, ev, ms, report, number); slurs += [(k, f) for f in arcs(s, ev)]
    ties_and_slurs(measures, systems_, slurs, report, number)
    # 原谱把 5 误印成 6；后面紧跟的低一级的音也印成 5 的，应当是 4
    marked = [(e, h) for m in measures for e in sorted(m.mine, key=lambda e: e.x) if e.staff == 0 for h in e.heads if getattr(h, "finger", None)]
    for n, (e, h) in enumerate(marked):
        if h.finger.n == 6:
            h.finger.n = 5; o = marked[n + 1][1]; fix = o.finger.n == 5 and len(e.heads) == 1 and h.octave * 7 + STEPS.index(h.step) - o.octave * 7 - STEPS.index(o.step) == 1
            if fix: o.finger.n = 4
            report.append(f"{number} 第 {e.m} 小节：原谱误印的指法 6 改作 5" + ("，下一个音的 5 改作 4" if fix else ""))
    # 两个声部挨着的两个音，指法横着写，左右次序和高低次序可能相反：左手低音用大号手指，右手反过来
    for m in measures:
        for i in range(2):
            by = defaultdict(list)
            for e in m.mine:
                if e.staff == i and e.heads and not e.grace: by[e.start] += [h for h in e.heads if getattr(h, "finger", None)]
            for hs in by.values():
                hs.sort(key=lambda h: h.octave * 7 + STEPS.index(h.step))
                if len(hs) == 2 and hs[0].step != hs[1].step and abs(hs[0].finger.y - hs[1].finger.y) < 1 and (hs[0].finger.n < hs[1].finger.n) != (i == 0):
                    hs[0].finger, hs[1].finger = hs[1].finger, hs[0].finger; report.append(f"{number} 第 {m.number} 小节：横排的两个指法对调")


def nearest(rs, y):
    """一行文字属于哪个系统：系统上方的字多，下方的少，所以偏向下面那个系统。"""
    return min(rs, key=lambda r: 0 if r["staves"][0].top <= y <= r["staves"][1].bottom else r["staves"][0].top - y if y < r["staves"][0].top else 1.6 * (y - r["staves"][1].bottom))


def owners(rs):
    """一页里每个符号归哪个系统：找竖直方向上离得最近、横向对得上的音。"""
    if not rs: return
    page = rs[0]["page"]; notes = [(r, e) for r in rs for e in r["events"] if e.heads]
    def cost(r, x, y, wide):
        c = [reach(e, y) + (abs(center(e) - x) if wide else 0) for q, e in notes if q is r and abs(center(e) - x) < (14 if wide else 5.5)]
        t, b = r["staves"][0].top, r["staves"][1].bottom
        return min(c, default=(30 if wide else 400) + max(t - y, y - b, 0))
    digits = sorted((g for g in page[0] if g.code in FINGER or g.code == 0xED24), key=lambda g: g.y); piles = []
    for g in digits:  # 上下叠着的指法一起归属，免得一叠被上下两行谱拆开
        for st in piles:
            if abs(st[-1].x + FINGER_W[FINGER.get(st[-1].code, 6)] / 2 - g.x - FINGER_W[FINGER.get(g.code, 6)] / 2) < 1.9 and 3 < g.y - st[-1].y < 7.2: st.append(g); break
        else: piles.append([g])
    for st in piles:
        best = min(rs, key=lambda r: min(min(cost(r, g.x + 2.2, g.y, False), cost(r, g.x + 8.5, g.y, False) + 3, cost(r, g.x + 14, g.y, False) + 5) for g in st))
        for g in st: g.owner = best
    for g in page[0]:
        if g.code in FINGER or g.code == 0xED24: pass
        elif g.code in (TRILL, MORDENT): g.owner = min(((e.y0 - g.y + abs(center(e) - g.x - 5), n) for n, (q, e) in enumerate(notes) if e.y0 > g.y and abs(center(e) - g.x - 5) < 6), default=None); g.owner = notes[g.owner[1]][0] if g.owner else nearest(rs, g.y)
        elif g.code in ARTIC: g.owner = min(rs, key=lambda r: cost(r, g.x + (1 if ARTIC.get(g.code) == "staccato" else 3.4), g.y, False))
        else: g.owner = nearest(rs, g.y)
    table = {}
    for f in page[3]:
        if f[0] == "slur":
            (x1, y1), (x2, y2) = f[1:3]; table[f] = min(rs, key=lambda r: cost(r, x1, y1, True) + cost(r, x2, y2, True) + 0.01 * abs(y1 - (r["staves"][0].top + r["staves"][1].bottom) / 2))
    for r in rs: r["arcs"] = table; r["peers"] = rs


def center(e):
    """事件的水平中心：以符干那一侧的音头为准。"""
    w = min((h.w for h in e.heads), default=6.6); return e.x + w / 2


def voices(m):
    """同一行谱表里时间上重叠的音分成两个声部：符干朝上的是上声部。"""
    for i in range(2):
        es = sorted((e for e in m.mine if e.staff == i and not e.grace), key=lambda e: (e.start, e.x)); ends = F(0); overlap = False
        for e in es:
            if e.start < ends: overlap = True
            ends = max(ends, e.start + e.length)
        for e in es: e.voice = 1
        m.two = getattr(m, "two", {}); m.two[i] = overlap
        if not overlap: continue
        hits = lambda e, v: any(o is not e and getattr(o, "set", 0) and o.voice == v and o.start < e.start + e.length and e.start < o.start + o.length for o in es)
        for e in es: e.set = False
        for e in sorted(es, key=lambda e: (not e.stem, -e.length)):
            want = 1 if e.stem and e.up else 2 if e.stem else None
            if want is None:
                y = (e.y0 + e.y1) / 2 if e.heads else e.y; o = [q for q in es if q.stem and q.start < e.start + e.length and e.start < q.start + q.length]
                want = 1 if o and y < min((q.y0 + q.y1) / 2 for q in o) else 2 if o else 1
            e.voice = want if not hits(e, want) else 3 - want
            if hits(e, e.voice): m.problem = f"第 {m.number} 小节声部分不开"
            e.set = True


def graces(m):
    """倚音挂在后面那个音上；小节末尾的（颤音的收尾）挂在小节末。"""
    m.after = []
    for g in sorted((e for e in m.mine if e.grace), key=lambda e: e.x):
        nxt = sorted((e for e in m.mine if not e.grace and e.staff == g.staff and e.x > g.x and e.heads), key=lambda e: (e.x, abs((e.y0 + e.y1) / 2 - (g.y0 + g.y1) / 2)))
        g.target = nxt[0] if nxt else None; (nxt[0].graces if nxt else m.after).append(g)
        x, y = g.stem; g.slash = any(abs(l[1] - l[3]) > 1 and abs(l[0] - l[2]) > 1 and l[4] < 0.55 and min(l[0], l[2]) - 1 < x < max(l[0], l[2]) + 1 and abs((l[1] + l[3]) / 2 - y) < 6 for l in m.sys["lines"])


def reach(e, y):
    """点到这个音（音头加符干）的竖直距离。"""
    ys = [e.y0, e.y1] + ([e.stem[1]] if e.stem else []); return 0 if min(ys) <= y <= max(ys) else min(abs(y - min(ys)), abs(y - max(ys)))


def fingers(s, ev, report, number):
    sp = s["sp"]; top, bottom = s["staves"][0].top, s["staves"][1].bottom
    F_ = [g for g in s["G"] if (g.code in FINGER or g.code == 0xED24) and g.owner is s]
    for g in F_: g.n = FINGER.get(g.code, 6); g.cx = g.x + FINGER_W[g.n] * g.size / 40 * 2 / 2
    for g in F_: g.cy = g.y - 0.7 * sp * (g.size / 20) if False else g.y
    notes = [e for e in ev if e.heads]
    free = lambda hs: sorted((h for h in hs if not getattr(h, "finger", None)), key=lambda h: h.y)
    def pile(gs):
        """上下叠在一起的指法是同一个和弦的。"""
        out = []
        for g in sorted(gs, key=lambda g: g.y):
            for st in out:
                if abs(st[-1].cx - g.cx) < 1.9 and 3 < g.y - st[-1].y < 8.6 * g.size / 20 and st[-1].size == g.size: st.append(g); break
            else: out.append([g])
        return out
    # 音头左边的指法：可能是一叠，从上到下对应同一时刻从高到低的音
    done = set()
    for st in pile(F_):
        best = None; right = max(g.x + FINGER_W[g.n] for g in st)
        for e in notes:
            col = [o for o in notes if o.staff == e.staff and abs(center(o) - center(e)) < 3 and o.grace == e.grace]; hs = {(round(h.x), round(h.y)): h for o in col for h in o.heads}; hs = sorted(hs.values(), key=lambda h: h.y)
            x = min(h.x for h in hs)
            if not -1 < x - right < 5 * sp or len(st) > len(hs) or any(abs(center(o) - g.cx) < 2.6 for g in st for o in notes if o.staff == e.staff): continue
            # 从哪个音开始对：竖直方向最贴近的那几个
            for k in range(len(hs) - len(st) + 1):
                pairs = list(zip(st, hs[k:])); d = sum(abs(g.y - 2 - h.y) for g, h in pairs) / len(st)
                acc = [a.x for a in s["G"] if a.code in ACC and right - 1 < a.x < x and any(abs(a.y - h.y) < 2 for _, h in pairs)]; gap = min(acc + [x]) - right
                if d < 1.2 * sp and -1 < gap < 2.2 * sp and (best is None or d + gap < best[0]): best = (d + gap, pairs, col)
        if best:
            for g, h in best[1]:
                # 两个声部共用的音头只标一次，标在上声部
                same = [q for o in sorted(best[2], key=lambda o: not o.up) for q in o.heads if abs(q.y - h.y) < 0.5]; same[0].finger = g; g.used = True; done.add(id(g))
    # 颤音、波音的指法横着排成一行，都是同一个音的
    left = [g for g in F_ if id(g) not in done]
    rows = []
    for g in sorted(left, key=lambda g: g.x):
        for row in rows:
            if abs(row[-1].y - g.y) < 0.6 and 2.5 < g.x - row[-1].x < 5.6 and row[-1].size == g.size: row.append(g); break
        else: rows.append([g])
    for row in rows:
        # 中心对着一个音、又挨得这么近，才是一组；相邻倚音的指法不算
        mid = (row[0].x + row[-1].x + FINGER_W[row[-1].n]) / 2
        if len(row) < 2 or any(e.grace and abs(center(e) - g.cx) < 2.7 and reach(e, g.y) < 6 * sp for e in notes for g in row) or not any(abs(center(e) - mid) < 2.5 and reach(e, row[0].y) < 9 * sp for e in notes): continue
        # 第一个数字当作主指法留下来参加分配，其余跟着它
        row[0].more = [g for a, g in zip(row, row[1:]) if g.n != a.n]; row[0].cx = mid
        for g in row[1:]: g.used = True; done.add(id(g))
    # 其余的写在音的上方或下方。按排版规则推算该在的高度，越贴近越可能是它的
    stacks = pile([g for g in left if id(g) not in done]); up, low = s["staves"]
    stacks.sort(key=lambda st: 0 if st[-1].y < up.top or st[0].y > low.bottom else 1)
    for st in stacks:
        cand = []
        for e in notes:
            dx = abs(center(e) - st[0].cx)
            if dx > (3.0 if e.grace else 3.6): continue
            stf = s["staves"][e.staff]; tip = [e.stem[1]] if e.stem else []; two = [o for o in notes if o is not e and o.staff == e.staff and abs(center(o) - center(e)) < 2.5]
            for above in (True, False):
                far = (min([stf.top, e.y0 - 2.5] + tip) - 3 - st[-1].y) if above else st[0].y - (max([stf.bottom, e.y1 + 2.5] + tip) + 8)
                near = reach(e, st[-1].y if above else st[0].y) + 6 if (st[-1].y < e.y0 if above else st[0].y > e.y1) else 99
                c = min(far if far > -1.5 else 99, near)
                if c > 11 * sp: continue
                if two and e.stem and above != e.up: c += 3 * sp
                cand.append((c + 2 * dx, e, above))
        cand.sort(key=lambda c: c[0])
        if not cand: s.setdefault("lost", []).extend(st); continue
        fit = [c for c in cand if len(free(c[1].heads)) >= len(st)]; _, e, above = fit[0] if fit and fit[0][0] < cand[0][0] + 8 * sp else cand[0]
        hs = free(e.heads)
        if len(st) > len(hs):
            # 同一时刻另一个声部的音也可能写在同一叠里
            hs = free({round(h.y): h for o in notes if o.staff == e.staff and abs(center(o) - center(e)) < 2.5 and not o.grace for h in o.heads}.values())
        for g in st: g.used = True
        if len(st) > len(hs): report.append(f"{number} 第 {e.m} 小节：{len(st)} 个指法 {[g.n for g in st]} 对 {len(hs)} 个音，位置 {st[0].x:.0f},{st[0].y:.0f}")
        pick = hs if len(hs) <= len(st) else hs[:len(st)] if above else hs[-len(st):]
        if len(st) < len(hs) and len({g.n for g in st} & {1, 5}) == 1:  # 和弦只标了几根：右手 5 指在最高音、1 指在最低音，左手相反，其余的挨着它排
            pick = hs[:len(st)] if any(g.n == 5 for g in st) == (e.staff == 0) else hs[-len(st):]
        for h, g in zip(pick, st): h.finger = g; g.above = above


def signs(s, ev, ms, report, number):
    sp = s["sp"]; notes = [e for e in ev if e.heads]
    for g in s["G"]:
        name = ARTIC.get(g.code) or {TRILL: "trill-mark", MORDENT: "inverted-mordent"}.get(g.code)
        if not name or g.owner is not s: continue
        w = {"staccato": 1.7, "accent": 6.8, "tenuto": 6.8, "strong-accent": 4.7, "trill-mark": 10.5, "inverted-mordent": 10}[name]; cx = g.x + w / 2; best = None
        for e in notes:
            dx = abs(center(e) - cx)
            if dx > (6 if name in ("trill-mark", "inverted-mordent") else 4) or (e.grace and name != "staccato"): continue
            if name in ("trill-mark", "inverted-mordent") and g.y > e.y0: continue
            above = g.y < e.y0; two = any(o is not e and o.staff == e.staff and abs(center(o) - center(e)) < 2.5 and not o.grace for o in notes)
            wrong = 5 * sp if two and e.stem and above != e.up else 0
            c = reach(e, g.y) + 2 * dx + wrong
            if reach(e, g.y) < 9 * sp and (best is None or c < best[0]): best = (c, e)
        if best:
            g.used = True
            if name in ("trill-mark", "inverted-mordent"):
                best[1].orn = name
                a = [q for q in s["G"] if q.code in ACC and q.size < 16 and abs(q.x - g.x) < 8 and 0 < g.y - q.y < 4 * sp]
                if a: best[1].orn_acc = ACC[a[0].code]; a[0].done = True
            else: best[1].artic.add(name)
        else: s.setdefault("lost", []).append(g)
    # 八度记号
    top = s["staves"][0].top
    for g in s["G"]:
        if g.code not in OTTAVA or g.owner is not s: continue
        line = [l for l in s["lines"] if abs(l[1] - l[3]) < 0.02 and abs(l[4] - 0.41) < 0.03 and abs(l[1] - g.y) < 2.6 * sp and max(l[0], l[2]) > g.x and min(l[0], l[2]) < g.x + 40 and l[1] < g.y + 1]
        if not line: report.append(f"{number}：八度记号没有虚线 {g.x:.0f},{g.y:.0f}"); continue
        l = min(line, key=lambda l: abs(l[1] - g.y)); end = max(l[0], l[2]); i = 0 if g.y < s["staves"][0].bottom or g.code == 0xE510 else 1; hook = any(abs(q[0] - q[2]) < 0.05 and abs(q[4] - 0.41) < 0.03 and abs(q[0] - end) < 1 and abs(min(q[1], q[3]) - l[1]) < 1.5 for q in s["lines"]); g.used = True
        if g.y > s["staves"][0].bottom: report.append(f"{number}：八度记号写在两行谱之间，算{'右' if i == 0 else '左'}手，第 {s['pageno']} 页 {g.x:.0f},{g.y:.0f}")
        left = lambda e: min(h.x for h in e.heads); got = [e for e in notes if e.staff == i and g.x + 1 < left(e) < end - 3]
        # 虚线在一条梁中间断开、旋律因此突然掉一个多八度的，是原谱少画了，补到这条梁结束
        tail = max((e for e in got if not e.grace), key=left, default=None); rest = sorted((e for e in notes if tail and e.staff == i and e.beam and e.beam == tail.beam and left(e) > left(tail)), key=left)
        if rest:
            n = lambda e: max(h.octave * 7 + STEPS.index(h.step) for h in e.heads)
            if n(tail) + 7 - n(rest[0]) > 7: got += rest; report.append(f"{number} 第 {rest[0].m} 小节：八度记号的虚线少画了 {len(rest)} 个音，已补上")
        got += [e for e in notes if e.grace and getattr(e, 'target', None) in got and e not in got]  # 倚音跟着它后面的音走
        for e in got: e.ottava = True
        if not hook and end < s["x1"] - 12: report.append(f"{number}：八度记号没有收尾 {end:.0f}")
    # 力度、文字、渐变线：对到时间上
    def when(x, m):
        c = sorted((abs(center(e) - x), e.start) for e in m.mine if not e.grace and not (e.rest and e.length == m.length)); return c[0][1] if c else F(0)
    def place(y): return 0 if y < s["staves"][0].top else 2 if y > s["staves"][1].bottom else 1
    def bar(x): return next((m for m in ms if m.x[0] - 1 <= x < m.x[1] + 1), ms[-1] if x > ms[-1].x[0] else ms[0])
    for g in s["G"]:
        if g.code in DYNAMICS:
            if g.owner is not s: continue
            m = bar(g.x + 3); g.used = True; m.words.append((when(g.x + 4, m), "dynamic", DYNAMICS[g.code], place(g.y)))
    for t in sorted(s["texts"], key=lambda t: (t[3] != "Academico-Bold", t[0])):
        word = t[2].strip().replace("\ufffd", "fi"); y = t[1]
        if re.fullmatch(r"[\d\[\] ]+", word) or not word: continue
        if nearest(s["peers"], y) is not s: continue
        if re.search(r"EXERCISE|LESS|right hand|left hand", word) or re.match(r"(for|in|on|to|with|exceeding) ", word): continue
        if t in s["page"][4]: continue
        s["page"][4].append(t); m = bar(t[0] + 2)
        if re.search(r"Fine|D\.C\.", word):
            # 写在小节末尾上方，对着右边那条小节线；同一条里重复印的只留一个
            end = t[0] + 5.5 * len(word); m = min(ms, key=lambda m: abs(m.x[1] - end))
            if s.setdefault("fine", fines).get((number, word)): continue
            s["fine"][number, word] = True; m.words.append((m.length, "word", word, 0)); continue
        lead = next((w for w in m.words if w[1] == "tempo" and w[4] == round(y)), None)
        if lead: m.words[m.words.index(lead)] = (*lead[:2], lead[2] + " " + word, *lead[3:]); continue
        kind = "tempo" if t[3] == "Academico-Bold" and not re.search("Fine|D.C.", word) else "word"
        m.words.append((when(t[0] + 4, m) if kind == "word" else F(0), kind, word, place(y), round(y)))
    # 渐强渐弱：一头尖的是整条，画成一个多边形；跨行的后半截两头都开口，画成两根细线
    pins, thin = [], []
    for f in s["page"][3]:
        if f[0] != "poly": continue
        xs = [q[0] for q in f[1]]; a, b = min(xs), max(xs); y = f[1][0][1]
        if b - a < 6 or nearest(s["peers"], y) is not s: continue
        ya = [y for x, y in f[1] if x - a < 0.4]; yb = [y for x, y in f[1] if b - x < 0.4]; left, right = max(ya) - min(ya), max(yb) - min(yb)
        if len(set(f[1])) >= 6 and min(left, right) < 1.2 < 2 < max(left, right): pins.append((a, b, left < right, y)); f_used.add(f_key(f))
        elif len(set(f[1])) <= 5 and left < 1 and right < 1: thin.append((a, sum(ya) / len(ya), b, sum(yb) / len(yb), f))
    thin.sort(key=lambda t: t[:4])
    for n, q in enumerate(thin):
        r = next((r for r in thin[n + 1:] if abs(q[0] - r[0]) < 1.2 and abs(q[2] - r[2]) < 1.2 and abs(q[1] + q[3] - r[1] - r[3]) < 24), None)
        if r: pins.append((q[0], q[2], abs(q[1] - r[1]) < abs(q[3] - r[3]), q[1])); f_used.add(f_key(q[4])); f_used.add(f_key(r[4]))
    for x1, x2, louder, y in pins:
        a, b = bar(x1 + 2), bar(x2 - 2); t1 = when(x1 + 3, a); t2 = min((e.start for e in b.mine if not e.grace and center(e) > x2 + 1 and e.start > 0), default=b.length)
        a.words.append((t1, "wedge", "crescendo" if louder else "diminuendo", (b, t2, x2 > s["x1"] - 8, x1 < min(e.x for e in ev) - 1), place(y)))


f_used, fines = set(), {}
def f_key(f): return (round(f[1][0][0], 1), round(f[1][0][1], 1), round(f[1][1][0], 1), len(f[1]))


def arcs(s, ev):
    lo, hi = s["staves"][0].top - 13 * s["sp"], s["staves"][1].bottom + 12 * s["sp"]
    for f in s["page"][3]:
        if f[0] == "slur" and s["arcs"].get(f) is s:
            (x1, y1), (x2, y2), ym, xm = f[1:5]; up = ym < y1 + (y2 - y1) * (xm - x1) / ((x2 - x1) or 1)  # 控制点在两端连线的哪一边
            if x1 > x2: x1, y1, x2, y2 = x2, y2, x1, y1
            yield (x1, y1, x2, y2, up, f)


def ties_and_slurs(measures, systems_, arcs_, report, number):
    order = {id(m): k for k, m in enumerate(measures)}; begin = {}; t = F(0)
    for m in measures: begin[id(m)] = t; t += m.length
    for m in measures:
        for e in m.mine: e.at = begin[id(m)] + (e.start if e.start is not None else 0); e.meas = m
    heads = [(h, e) for m in measures for e in m.mine if not e.grace for h in e.heads]
    after = lambda h, e: next(((q, o) for q, o in heads if o.at == e.at + e.length and q.step == h.step and q.octave == h.octave and q.staff == h.staff), None)
    ties, loose_out, loose_in, slur = [], [], [], []
    for k, a in arcs_:
        s, ms = systems_[k]; sp = s["sp"]; x1, y1, x2, y2, up, f = a; mine = [(h, e) for h, e in heads if e.meas in ms]
        flat = abs(y1 - y2) < 0.6; last = max(center(e) for m in ms for e in m.mine if e.heads); right = x2 > s["x1"] - 7 and x2 > last + 4.2; first = min(center(e) if e.heads else e.x + 3 for m in ms for e in m.mine); left = x1 < first - 2.4 and k > 0
        L = [(h, e) for h, e in mine if -1.5 < x1 - h.x < h.w + 3.5 + (4 if e.dots else 0) and abs(y1 - h.y) < 1.35 * sp]; R = [(h, e) for h, e in mine if -4.5 < h.x + h.w / 2 - x2 < h.w / 2 + 5 and abs(y2 - h.y) < 1.35 * sp]
        got = None
        if flat and not left and not right:
            for h, e in sorted(L, key=lambda t: abs(t[0].y - y1)):
                n = after(h, e)
                if n and any(n[0] is q for q, _ in R): got = (h, n[0]); break
        elif flat and right and L:
            for h, e in sorted(L, key=lambda t: abs(t[0].y - y1)):
                n = after(h, e)
                if n and n[1].meas not in ms: loose_out.append((k, h, n[0], a)); got = 0; break
        elif flat and left and R:
            got = ("in", k, R, a)
        if got is None: slur.append((k, a, left, right))
        elif got and got[0] == "in": loose_in.append(got)
        elif got: ties.append(got)
    # 跨行的延音线：前后两半都找到才算
    for _, k, R, a in loose_in:
        m = next((o for o in loose_out if o[0] == k - 1 and any(o[2] is q for q, _ in R)), None)
        if m: ties.append((m[1], m[2])); loose_out.remove(m)
        else: slur.append((k, a, True, False))
    for k, h, n, a in loose_out: slur.append((k, a, False, True))
    for h, n in ties: h.tie_start = True; n.tie_stop = True
    # 连线：两端找最近的音；跨行的按上下位置接起来
    def end_at(k, x, y, up):
        s, ms = systems_[k]; best = None
        for m in ms:
            for e in m.mine:
                if not e.heads: continue
                dx = min(abs(center(e) - x), abs((e.stem[0] if e.stem else center(e)) - x)); d = reach(e, y)
                if dx > 9 or d > 13 * s["sp"]: continue
                two = m.two.get(e.staff) and not e.grace; wrong = 14 if two and (e.voice == 1) != up else 0
                c = 3 * dx + d + wrong
                if best is None or c < best[0]: best = (c, e)
        return best and best[1]
    done, open_ = [], []
    for k, a, left, right in sorted(slur, key=lambda t: (t[0], not t[2], t[1][0])):
        x1, y1, x2, y2, up, f = a; f_y = lambda y: (y - systems_[k][0]["staves"][0].top)
        e1 = None if left else end_at(k, x1, y1, up); e2 = None if right else end_at(k, x2, y2, up)
        if left:
            c = sorted((o for o in open_ if o[1] == k - 1 and o[3] == up), key=lambda o: abs(o[2] - f_y(y1))) or [o for o in open_ if o[1] == k - 1]
            if c: e1 = c[0][0]; open_.remove(c[0])
        if right:
            if e1: open_.append((e1, k, f_y(y2), up))
            else: s = systems_[k][0]; s.setdefault("lostslur", []).append(a)
            continue
        if e1 and e2 and e1 is not e2: done.append((e1, e2, up))
        else: systems_[k][0].setdefault("lostslur", []).append(a)
    for o in open_: report.append(f"{number}：第 {o[1] + 1} 行末尾的连线没有接上")
    for e1, e2, up in done: e1.slurs = getattr(e1, "slurs", []) + [(e2, up)]
    for _, (s, ms) in enumerate(systems_):
        for a in s.get("lostslur", []): report.append(f"{number}：连线没有归属 ({a[0]:.0f},{a[1]:.0f})–({a[2]:.0f},{a[3]:.0f})")
        for g in s.get("lost", []):
            if not getattr(g, "used", 0): report.append(f"{number}：符号没有归属 {hex(g.code)} {g.x:.0f},{g.y:.0f}")


def read_book(path):
    """整本书：练习编号 → (小节, 说明)。"""
    cache = Path(path).with_suffix(".pickle")
    if cache.exists() and cache.stat().st_mtime > Path(path).stat().st_mtime: pages = pickle.loads(cache.read_bytes())
    else: pages = list(parse(path)); cache.write_bytes(pickle.dumps(pages))
    found, current = {}, None
    for n, p in enumerate(pages, 1):
        for s in systems(p[2]):
            label = [t for t in p[1] if t[3] == "Academico" and re.fullmatch(r"\d{1,3}", t[2].strip()) and t[0] < s[2] - 5 and s[0].top < t[1] < s[1].bottom]
            if label: current = int(label[0][2])
            elif current is None: print(f"第 {n} 页有没编号的系统"); continue
            r = read_system(s, p, current); r["pageno"] = n; found.setdefault(current, []).append(r)
    for p in {id(r["page"]): r["page"] for rs in found.values() for r in rs}.values(): owners([r for rs in found.values() for r in rs if r["page"] is p])
    return pages, found


if __name__ == "__main__":
    import read_pdf  # 缓存里的类要属于模块，不能属于 __main__
    pages, found = read_pdf.read_book(sys.argv[1])
    print("练习", len(found), "缺", [k for k in range(1, 101) if k not in found], "系统", sum(map(len, found.values())))
    bad = total = 0; report = []
    for k in sorted(found):
        ms = exercise(k, found[k], report); wrong = [m.problem for m in ms if m.problem]; total += len(ms); bad += len(wrong)
        if wrong: print(f"{k}（第 {found[k][0]['pageno']} 页，{len(ms)} 小节，{ms[0].beats}）：", "；".join(wrong[:4]), f"…共 {len(wrong)}" if len(wrong) > 4 else "")
    print(f"{total} 小节，{bad} 小节有问题")
    for n, p in enumerate(pages, 1):
        for g in p[0]:
            if g.code == DOT and not getattr(g, "used", 0): print(f"第 {n} 页附点没有归属 {g.x:.0f},{g.y:.0f}")
            if g.code in ACC and not getattr(g, "done", 0) and not getattr(g, "key", 0): print(f"第 {n} 页升降号没有归属 {g.x:.0f},{g.y:.0f} 大小{g.size:.0f}")
        for g in p[0]:
            if (g.code in FINGER or g.code in ARTIC or g.code in DYNAMICS or g.code in OTTAVA or g.code in (TRILL, MORDENT, 0xED24)) and not getattr(g, "used", 0): print(f"第 {n} 页符号没有归属 {hex(g.code)} {g.x:.0f},{g.y:.0f}")
    for n, p in enumerate(pages, 1):
        for g in p[0]:
            if g.code in CLEFS and not getattr(g, "clef_used", 0): print(f"第 {n} 页谱号没有用上 {g.x:.0f},{g.y:.0f} 大小{g.size:.0f}")
    print(len(report), "条说明"); print("\n".join(report[:int(sys.argv[3]) if len(sys.argv) > 3 else 60]))
