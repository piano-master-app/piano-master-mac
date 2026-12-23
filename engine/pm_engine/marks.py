"""PDF 直接读谱的第二步：音符以外的记号，逐个配到音符或小节上。

包括装饰音、连线、指法、演奏记号、力度、渐强渐弱、文字、速度、反复和几房子、踏板。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from fractions import Fraction as F

from pm_engine.vector import SP, Bar, Event, Glyph, System

ARTIC = {0xE4A0: "accent", 0xE4A1: "accent", 0xE4A2: "staccato", 0xE4A3: "staccato", 0xE4A4: "tenuto", 0xE4A5: "tenuto",
         0xE4A6: "staccatissimo", 0xE4A7: "staccatissimo", 0xE4A8: "staccatissimo", 0xE4A9: "staccatissimo", 0xE4AC: "strong-accent", 0xE4AD: "strong-accent",
         0xE4B0: "accent+staccato", 0xE4B1: "accent+staccato", 0xE4B2: "tenuto+staccato", 0xE4B3: "tenuto+staccato", 0xE4B4: "accent+tenuto", 0xE4B5: "accent+tenuto",
         0xE4AE: "strong-accent+staccato", 0xE4AF: "strong-accent+staccato"}
WIDTH = {"accent": 6.8, "tenuto": 6.8, "staccato": 1.7, "staccatissimo": 1.8, "strong-accent": 4.7}
FERMATA = set(range(0xE4C0, 0xE4CC))
ORNAMENT = {0xE566: "trill-mark", 0xE567: "turn", 0xE568: "inverted-turn", 0xE56C: "inverted-mordent", 0xE56D: "mordent"}
ARPEGGIO = {0xEAA9, 0xEAAD, 0xEAAE, 0xE634, 0xE635}
LETTERS = {0xE520: "p", 0xE521: "m", 0xE522: "f", 0xE523: "r", 0xE524: "s", 0xE525: "z", 0xE526: "n", 0xE529: "pppp", 0xE52A: "ppp", 0xE52B: "pp", 0xE52C: "mp", 0xE52D: "mf",
           0xE52F: "ff", 0xE530: "fff", 0xE531: "ffff", 0xE534: "fp", 0xE535: "fz", 0xE536: "sf", 0xE537: "sfp", 0xE538: "sfpp", 0xE539: "sfz", 0xE53B: "sffz", 0xE53C: "rf", 0xE53D: "rfz"}
DYNAMICS = {"pppp", "ppp", "pp", "p", "mp", "mf", "f", "ff", "fff", "ffff", "fp", "fz", "sf", "sfp", "sfpp", "sfz", "sffz", "rf", "rfz"}
BEATS = {0xECA3: ("half", F(2)), 0xECA4: ("half", F(2)), 0xECA5: ("quarter", F(1)), 0xECA6: ("quarter", F(1)), 0xECA7: ("eighth", F(1, 2)), 0xECA8: ("eighth", F(1, 2)),
         0xE1D3: ("half", F(2)), 0xE1D5: ("quarter", F(1)), 0xE1D7: ("eighth", F(1, 2))}
BEAT_DOT = {0xECB7, 0xE1E7}
# 只写了速度词、没写数字时用的每分钟拍数，取常用范围的中间值；和 ScoreKit/Recognition.swift 里的一致
TEMPOS = [("allegro moderato", 112), ("allegro vivace", 144), ("allegro assai", 140), ("allegro non troppo", 116), ("allegretto", 108), ("allegro", 126), ("moderato", 100), ("andantino", 84),
          ("andante", 76), ("adagio", 66), ("larghetto", 60), ("largo", 50), ("lento", 54), ("presto", 176), ("vivace", 152), ("vivo", 150), ("grave", 42),
          ("tempo di valse", 150), ("tempo di marcia", 116), ("tempo di minuetto", 112), ("快板", 126), ("小快板", 108), ("中板", 100), ("行板", 76), ("慢板", 60), ("急板", 176)]
WORDS = re.compile(r"^(dolce|legato|cantabile|legg|stacc|espress|cresc|dim|decresc|rit|rall|a tempo|sempre|simile|sim\.|marc|sosten|tranq|graz|con |scherz|sempl|ten\.|tenuto|poco|molto|più|meno|accel|string|"
                   r"fine$|d\.? ?c\.|d\.? ?s\.|da capo|dal segno|to coda|al coda|coda$|m\. ?[sdg]\.|una corda|tre corde|loco|ped)", re.I)


@dataclass(eq=False, slots=True)
class Mark:
    at: F
    kind: str  # dynamic / wedge / words / tempo / octave / pedal / segno / coda
    value: str
    staff: int = 0
    above: bool = False
    extra: dict = field(default_factory=dict)


def _middle(e: Event) -> float:
    return e.x + (min(h.w for h in e.heads) / 2 if e.heads else 2.8)


def _span(e: Event) -> tuple[float, float]:
    """一个和弦占的上下范围，含符干"""
    ys = [h.y for h in e.heads] or [e.y]
    return min(ys + ([e.stem[1]] if e.stem else [])), max(ys + ([e.stem[2]] if e.stem else []))


def attach(systems: list[System], bars: list[Bar], heading: list[tuple] = ()) -> list[tuple[Event, Event, bool]]:
    """把各种记号配好，写进小节和音符里；返回连线 [(头, 尾, 是否在上方)]"""
    rows: dict[int, list[Bar]] = {id(s): [] for s in systems}
    for b in bars:
        rows[id(b.system)].append(b)
    for b in bars:
        _graces(b)
    arcs = _slurs(systems, rows)
    wedges: list = []
    for s in systems:
        mine = rows[id(s)]
        if not mine:
            continue
        _signs(s, mine)
        _dynamics(s, mine)
        _hairpins(s, mine, wedges)
        _texts(s, mine, heading)
        _pedals(s, mine)
    for page in {s.page for s in systems}:
        _fingers([s for s in systems if s.page == page], rows)
    _endings(systems, rows)
    _wedge_marks(wedges)
    return arcs


def _graces(bar: Bar) -> None:
    main = [e for e in bar.events if not e.grace and e.heads and e.start is not None]
    for g in sorted((e for e in bar.events if e.grace), key=lambda e: e.x):
        after = [e for e in main if e.staff == g.staff and e.x > g.x + 1]
        if after:
            near = min(e.x for e in after)
            same = [e for e in after if e.x < near + 3]
            y = sum(h.y for h in g.heads) / len(g.heads)
            min(same, key=lambda e: min(abs(h.y - y) for h in e.heads)).graces.append(g)
        else:
            bar.after.append(g)
        if g.stem and g.beams == 0:
            x, a, b = g.stem
            g.slash = any(abs(x0 - x1) > 1.5 and abs(y0 - y1) > 1 and min(x0, x1) - 0.5 < x < max(x0, x1) + 0.5 and a - 2 < (y0 + y1) / 2 < b + 2
                          and abs(x1 - x0) < 12 for x0, y0, x1, y1, _ in bar.system.source.lines) or any(q.code in (0xE564, 0xE565) and abs(q.x - x) < 8 and a - 5 < q.y < b + 5 for q in bar.system.glyphs)


# MARK: 连线


def _slurs(systems: list[System], rows: dict) -> list[tuple[Event, Event, bool]]:
    out: list[tuple[Event, Event, bool]] = []
    hanging: list[tuple] = []  # 伸到下一行去的：(开头的音, 在上方, 哪行谱)
    for s in systems:
        events = [e for b in rows[id(s)] for e in b.events if e.heads]
        if not events:
            continue
        first, last = min(_middle(e) for e in events), max(_middle(e) for e in events)

        def near(p: tuple, above: bool, start: Event | None = None, far: float = 0.0) -> Event | None:
            best = None
            for e in events:
                if start is not None and (e is start or _middle(e) < p[0] - 9 or start in events and _middle(e) < _middle(start) + 1):
                    continue
                top, bottom = _span(e)
                x, dy = _middle(e), min(abs(p[1] - h.y) for h in e.heads)
                dx = abs(x - p[0])
                if e.stem:
                    tip = abs(p[1] - (e.stem[1] if e.up else e.stem[2]))
                    if tip < dy:  # 弧线画在符干那一侧
                        dx, dy = min(abs(e.stem[0] - p[0]), dx + 1.5), tip
                if dx > 9 or dy > 30:
                    continue
                cost = dx + 0.45 * dy + (0 if (p[1] < (top + bottom) / 2) == above else 2)
                if e.stem and e.up == above and abs(e.stem[0] - p[0]) < 4.5 and e.stem[1] - 3 < p[1] < e.stem[2] + 3:
                    cost = min(cost, 1 + abs(e.stem[0] - p[0]))  # 贴着符干中间
                # 弧线从音的右边出发、到音的左边为止，不会倒过来
                cost += 0.7 * max(0, p[0] - x - 2 if start is not None else x - p[0] - 2)
                if e.grace and start is not None and p[0] - far > 14:
                    cost += 3
                if best is None or cost < best[0]:
                    best = (cost, e)
            return best[1] if best else None

        rest: list[tuple] = []
        for a, b, mid in s.slurs:
            above = mid < (a[1] + b[1]) / 2
            staff = min((0, 1), key=lambda i: abs((s.staves[i].top + s.staves[i].bottom) / 2 - (a[1] + b[1]) / 2))
            comes = a[0] < first - 7 or a[0] < first - 1.5 and any(h[1:] == (above, staff) for h in hanging)
            goes = b[0] > last + 7 or b[0] > last + 2 and b[0] > s.staves[0].right - 1.5
            start = end = None
            if comes:
                match = [h for h in hanging if h[1] == above] or hanging
                if match:
                    pick = min(match, key=lambda h: abs(h[2] - staff))
                    hanging.remove(pick)
                    start = pick[0]
            else:
                start = near(a, above)
            if start is None:
                continue
            if goes:
                rest.append((start, above, staff))
                continue
            end = near(b, above, start, a[0])
            if start.grace and end is not None and end.grace:  # 装饰音的连线总是连到主音
                end = next((e for e in events if e.graces and e.graces[-1] is end), end)
            if end is not None and end is not start and not any(x is start and y is end for x, y, _ in out):
                out.append((start, end, above))
        hanging = rest
    return out


# MARK: 演奏记号


def _signs(s: System, bars: list[Bar]) -> None:
    events = [e for b in bars for e in b.events if e.heads]
    rests = [e for b in bars for e in b.events if not e.heads]
    waves = []
    for g in s.glyphs:
        if g.code in ARTIC or g.code in FERMATA or g.code in ORNAMENT:
            names = ARTIC.get(g.code, "")
            w = 12.0 if g.code in FERMATA else 7.0 if g.code in ORNAMENT else WIDTH[names.split("+")[0]]
            x = g.x + w / 2
            best = None
            for e in events + (rests if g.code in FERMATA else []):
                top, bottom = _span(e)
                k = 0.7 if e.grace else 1
                dx = min(abs(_middle(e) - x), abs(e.stem[0] - x) + 0.5 if e.stem else 99)
                dy = top - g.y if g.y < top else g.y - bottom if g.y > bottom else 0
                if dx > (7 if g.code in ARTIC else 9) or dy > 32:
                    continue
                # 上一行谱的记号多写在上面，下一行谱的多写在下面，离得差不多时以此为准
                cost = dx + 0.4 * dy * k + (1.5 if (e.staff == 0) != (g.y < (s.staves[0].bottom + s.staves[1].top) / 2) else 0)
                if best is None or cost < best[0]:
                    best = (cost, e)
            if best:
                g.used = True
                if g.code in FERMATA:
                    best[1].fermata = True
                elif g.code in ORNAMENT:
                    best[1].ornament = ORNAMENT[g.code]
                else:
                    best[1].artic |= set(names.split("+"))
        elif g.code in ARPEGGIO:
            waves.append(g)
    for g in waves:
        for e in events:
            top, bottom = min(h.y for h in e.heads), max(h.y for h in e.heads)
            if 0 < min(h.x for h in e.heads) - g.x < 14 and top - 6 < g.y < bottom + 9:
                e.arpeggio = True
        g.used = True


# MARK: 指法


def _fingers(systems: list[System], rows: dict) -> None:
    """一页一起配：写在两行谱中间的数字，看离哪边的音近"""
    digits: list[list] = []  # [中心 x, 中心 y, 几指]
    bars = [b for s in systems for b in rows[id(s)]]
    source = systems[0].source
    for x, y, t, font, size in source.texts:
        if len(t) != 1 or t not in "12345" or re.search("Ital|Obli|Bold|Black", font):
            continue
        cx, cy = x + 0.25 * size, y - 0.33 * size
        # 小节号写在谱表左上角，或者正对着小节线
        below = min((s for s in systems if s.staves[0].top - 2 > cy), key=lambda s: s.staves[0].top, default=None)
        if below and rows[id(below)] and below.staves[0].top - cy < 32:
            mine = [e for b in rows[id(below)] for e in b.events if e.heads]
            first = min((h.x for e in mine for h in e.heads), default=0)
            if cx < first - 8 or any(abs(x - b.left) < 3 for b in rows[id(below)]) and not any(abs(_middle(e) - cx) < 5 for e in mine):
                continue
        digits.append([cx, cy, int(t)])
    for g in source.glyphs:
        if 0xED11 <= g.code <= 0xED15:
            digits.append([g.x + 2.2, g.y - 2.6, g.code - 0xED10])
    if not digits:
        return
    # 同时弹的音归成一列，和弦的指法是一叠数字
    columns: list[dict] = []
    for b in bars:
        seen: dict[tuple, dict] = {}
        for e in b.events:
            if not e.heads:
                continue
            for st in {h.staff for h in e.heads}:
                key = (st, e.start) if not e.grace else (st, id(e))
                c = seen.get(key)
                if c is None:
                    c = seen[key] = {"staff": st, "system": b.system, "heads": [], "top": 1e9, "bottom": -1e9, "events": []}
                    columns.append(c)
                heads = [h for h in e.heads if h.staff == st]
                c["heads"] += heads
                c["events"].append(e)
                ys = [h.y for h in heads] + ([e.stem[1], e.stem[2]] if e.stem and len({h.staff for h in e.heads}) == 1 else [])
                c["top"], c["bottom"] = min(c["top"], *ys), max(c["bottom"], *ys)
    for c in columns:
        # 两个声部同写一个音时只算一个
        c["heads"] = sorted({(round(h.y, 1), h.step, h.octave): h for h in reversed(c["heads"])}.values(), key=lambda h: h.y)
        c["xs"] = [min(h.x for h in c["heads"]), sum(h.x + h.w / 2 for h in c["heads"]) / len(c["heads"])]
        c["mids"] = {round(h.x + h.w / 2, 1) for h in c["heads"]}
        c["got"] = []
    digits.sort(key=lambda d: (d[0], d[1]))
    stacks: list[list[list]] = []
    for d in sorted(digits, key=lambda d: d[1]):
        for k in stacks:
            if abs(k[-1][0] - d[0]) < 2.6 and 3 < d[1] - k[-1][1] < 10.5:
                k.append(d)
                break
        else:
            stacks.append([d])

    def cost(k: list[list], c: dict) -> float | None:
        x = sum(d[0] for d in k) / len(k)
        top, bottom = k[0][1], k[-1][1]
        dx = min(abs(x - m) for m in c["mids"])
        heads = [h.y for h in c["heads"]]
        side = c["xs"][0] - x
        if 1.5 < side < 13 and heads[0] - 5 < top and bottom < heads[-1] + 5:  # 写在音头左边
            return 1.5 + 0.35 * side + 0.5 * min(abs(k[0][1] - y) for y in heads)
        gap = heads[0] - bottom if bottom < heads[0] else top - heads[-1] if top > heads[-1] else 0
        if dx > 6.5:
            right = x - max(c["mids"])
            if 0 < right < 10.5 and gap < 10:  # 位置不够时会写在音头的右下角、右上角
                return 5 + 0.4 * right + 0.2 * gap
            return None
        near = c["top"] - bottom if bottom < c["top"] else top - c["bottom"] if top > c["bottom"] else 0
        if near > 50:
            return None
        mid = (top + bottom) / 2
        if gap > 12 and any(t.top + 3 < mid < t.bottom - 3 and t is not c["system"].staves[c["staff"]] for t in source.staves):
            return None
        # 离得差不多时：贴着哪行谱就是哪行的；三个数字一叠，多半是三个音的和弦
        row = c["system"].staves[c["staff"]]
        edge = max(0, row.top - bottom, top - row.bottom)
        return 1.1 * dx + 0.22 * near + 0.05 * gap + 0.06 * edge + 2.5 * max(0, len(k) - len(c["heads"]))

    for k in stacks:
        best = min(((v, i) for i, c in enumerate(columns) if (v := cost(k, c)) is not None), default=None)
        if best:
            columns[best[1]]["got"] += k
            continue
        for d in k:  # 整叠配不上，拆开各配各的
            best = min(((v, i) for i, c in enumerate(columns) if (v := cost([d], c)) is not None), default=None)
            if best:
                columns[best[1]]["got"].append(d)
    for c in columns:
        got, heads = sorted(c["got"], key=lambda d: d[1]), c["heads"]
        if not got:
            continue
        if len(got) >= len(heads):
            pairs = list(zip(heads, got))
        else:
            # 数字比音少：写在上面的从最高音往下配，写在下面的从最低音往上配，写在旁边的配最近的
            up = [d for d in got if d[1] < heads[0].y - 3.5]
            down = [d for d in got if d[1] > heads[-1].y + 3.5]
            free = [d for d in got if d not in up and d not in down]
            pairs = list(zip(heads, up)) + list(zip(reversed(heads), reversed(down)))
            left = [h for h in heads if all(h is not p[0] for p in pairs)]
            for d in free:
                if left:
                    h = min(left, key=lambda h: abs(h.y - d[1]))
                    left.remove(h)
                    pairs.append((h, d))
        for h, d in pairs:
            h.finger = d[2]


# MARK: 力度和文字


def _bar_at(bars: list[Bar], x: float) -> Bar:
    for b in bars:
        if x < b.right:
            return b
    return bars[-1]


def _time(bars: list[Bar], x: float, staff: int | None = None, reach: float = 9.0) -> tuple[Bar, F]:
    """横坐标对应的时间：落在哪个音附近就从那个音开始"""
    b = _bar_at(bars, x)
    es = sorted((e for e in b.events if e.start is not None and not e.grace and not e.full), key=lambda e: e.x)
    if not es:
        return b, F(0)
    near = [e for e in es if staff is None or e.staff == staff] or es
    e = min(near, key=lambda e: abs(_middle(e) - x))
    if abs(_middle(e) - x) <= reach:
        return b, e.start
    later = [e for e in es if e.x > x]
    return b, min((e.start for e in later), default=max(e.start for e in es))


def _where(s: System, y: float) -> tuple[int, bool]:
    """记号写在哪行谱的上面还是下面"""
    up, low = s.staves
    if y < (up.top + up.bottom) / 2:
        return 0, True
    if y < low.top:
        return 0, False
    return 1, y < (low.top + low.bottom) / 2


def _dynamics(s: System, bars: list[Bar]) -> None:
    row = sorted((g for g in s.glyphs if g.code in LETTERS), key=lambda g: (round(g.y), g.x))
    k = 0
    while k < len(row):
        j = k + 1
        while j < len(row) and abs(row[j].y - row[k].y) < 1 and 0 < row[j].x - row[j - 1].x < 2.8 * SP:
            j += 1
        name = "".join(LETTERS[g.code] for g in row[k:j])
        if name in DYNAMICS:
            x = (row[k].x + row[j - 1].x + 6) / 2
            staff, above = _where(s, row[k].y - 2)
            b, at = _time(bars, x, None, 11)
            b.marks.append(Mark(at, "dynamic", name, staff, above))
        k = j


def _hairpins(s: System, bars: list[Bar], wedges: list) -> None:
    lines = [(x0, y0, x1, y1) if x0 < x1 else (x1, y1, x0, y0) for x0, y0, x1, y1, _ in s.source.lines if abs(x1 - x0) > 5 and 0.02 < abs(y1 - y0) < 9]
    for bend in s.source.bends:
        if len(bend) == 3 and abs(bend[0][0] - bend[2][0]) < 0.8 and abs(bend[1][0] - bend[0][0]) > 5:
            for p in (bend[0], bend[2]):
                a, b = sorted((p, bend[1]))
                lines.append((*a, *b))
    lines = [l for l in lines if s.staves[0].top - 45 < l[1] < s.staves[1].bottom + 45]
    done: set[int] = set()
    mine = []
    for i, p in enumerate(lines):
        for j in range(i + 1, len(lines)):
            q = lines[j]
            if i in done or j in done or abs(p[0] - q[0]) > 0.8 or abs(p[2] - q[2]) > 0.8:
                continue
            a, b = abs(p[1] - q[1]), abs(p[3] - q[3])
            if abs(a - b) < 1 or max(a, b) > 12 or max(a, b) < 1.5 or (p[1] - q[1]) * (p[3] - q[3]) < -0.05:
                continue
            done |= {i, j}
            mine.append([p[0], p[2], "crescendo" if a < b else "diminuendo", min(a, b) > 0.9, (p[1] + p[3] + q[1] + q[3]) / 4])
    ends = max((_middle(e) for b in bars for e in b.events), default=0)
    for x0, x1, kind, broken, y in sorted(mine):
        staff, above = _where(s, y)
        b0, t0 = _time(bars, x0 + 3, None, 9)
        b1 = _bar_at(bars, x1 - 1)
        after = [e.start for e in b1.events if e.start is not None and not e.grace and not e.full and e.heads and _middle(e) > x1 - 2]
        t1 = min(after, default=b1.length)
        if x1 > ends + 2:
            b1, t1 = bars[-1], bars[-1].length
        # 换行断开的接成一条
        prev = next((w for w in reversed(wedges) if w[2] == kind and w[5] == (staff, above) and w[6] is not s), None)
        if kind == "crescendo" and broken and prev and prev[4] is not None and x0 < bars[0].left + 40:
            prev[3], prev[4], prev[6] = b1, t1, s
        elif kind == "diminuendo" and prev and prev[7] and x0 < bars[0].left + 40:
            prev[3], prev[4], prev[6], prev[7] = b1, t1, s, broken
        else:
            wedges.append([b0, t0, kind, b1, t1, (staff, above), s, broken and x1 > ends - 3])


def _wedge_marks(wedges: list) -> None:
    for b0, t0, kind, b1, t1, (staff, above), _, _ in wedges:
        if b0 is b1 and t1 <= t0:
            t1 = b1.length
        b0.marks.append(Mark(t0, "wedge", kind, staff, above))
        b1.marks.append(Mark(t1, "wedge", "stop", staff, above))


def guess_tempo(words: str) -> int | None:
    low = words.lower()
    return next((v for k, v in TEMPOS if (low.startswith(k) if k.isascii() else k in low)), None)


def _texts(s: System, bars: list[Bar], heading: list[tuple]) -> None:
    up = s.staves[0]
    texts = [t for t in s.texts if not any(t is h for h in heading)]
    signs = [(g.x, g.y, g, "", 12.0) for g in s.source.glyphs if (g.code in BEATS or g.code in BEAT_DOT) and up.top - 75 < g.y < up.top - 2]
    signs = [q for q in signs if q[2].code in BEATS or any(p[2].code in BEATS and abs(p[1] - q[1]) < 5 and 0 < q[0] - p[0] < 9 for p in signs)]
    bold = [t for t in texts if re.search("Bold|Black|Heavy|Semi", t[3]) and not WORDS.match(t[2]) and up.top - 75 < t[1] < up.top - 2 and t[0] > up.left - 6 and not re.fullmatch(r"\d[\d.,\s]*", t[2])]
    # 速度：同一行上的粗体字和节拍器记号连成一条
    used: set[int] = set()
    items = sorted([(t[0], t[1], t[2], t[4]) for t in bold] + [(q[0], q[1], q[2], q[4]) for q in signs], key=lambda t: t[0])
    plain = [t for t in texts if t not in bold and up.top - 75 < t[1] < up.top - 2 and re.match(r"^\(?\s*=\s*\d", t[2])]
    items = sorted(items + [(t[0], t[1], t[2], t[4]) for t in plain], key=lambda t: t[0])
    for i, t in enumerate(items):
        if i in used:
            continue
        run, end = [t], t[0]
        used.add(i)
        for j in range(i + 1, len(items)):
            q = items[j]
            wide = len(run[-1][2]) * run[-1][3] * 0.62 if isinstance(run[-1][2], str) else 12
            if j not in used and abs(q[1] - t[1]) < 5 and q[0] - end < wide + 14:
                run.append(q)
                used.add(j)
                end = q[0]
        text = " ".join(q[2] for q in run if isinstance(q[2], str))
        unit = next((BEATS[q[2].code] for q in run if isinstance(q[2], Glyph) and q[2].code in BEATS), None)
        dotted = any(isinstance(q[2], Glyph) and q[2].code in BEAT_DOT for q in run)
        number = re.search(r"=\s*(?:ca?\.?\s*)?(\d{2,3})(?:\s*[-–]\s*(\d{2,3}))?", text)
        words = re.sub(r"\(?\s*=\s*(ca?\.?\s*)?\d*(\s*[-–]\s*\d+)?\s*\)?", " ", text).replace("( ", "").strip(" (")
        if len(words) == 1 or re.fullmatch(r"(Intro|Verse|Chorus|Bridge|Outro|Coda).*", words, re.I):
            words = ""  # 排练记号
        if not words and not number:
            continue
        beats = None
        if number:
            beats = (int(number[1]) + int(number[2] or number[1])) / 2
        b, at = _time(bars, t[0] + 4, None, 14)
        if b is bars[0] and t[0] < min((e.x for e in b.events), default=0):
            at = F(0)
        quarter = float(beats * (unit[1] if unit else 1) * (F(3, 2) if dotted else 1)) if beats else guess_tempo(words)
        b.marks.append(Mark(at, "tempo", words, 0, True, {"unit": unit[0] if unit and beats else None, "dot": dotted, "beats": round(beats) if beats else None, "bpm": round(quarter) if quarter else None}))
    # 表情文字
    for t in texts:
        x, y, text, font, size = t
        if t in bold or t in plain or x < up.left - 3 or len(text) < 2 or not re.search(r"[^\W\d_]", text):
            continue
        if not (re.search("Ital|Obli", font) or WORDS.match(text)) or not s.staves[0].top - 40 < y < s.staves[1].bottom + 40:
            continue
        staff, above = _where(s, y - 0.3 * size)
        end = re.match(r"^(d\.? ?c\.|d\.? ?s\.|fine|da capo|dal segno)", text, re.I)
        if end:  # 写在小节末尾，管的是这一小节结束的地方
            b = _bar_at(bars, x + 0.25 * size * len(text))
            b.marks.append(Mark(b.length, "words", text, 0, True))
            continue
        b, at = _time(bars, x + 3, None, 9)
        b.marks.append(Mark(at, "words", text, staff, above))
    for g in s.glyphs:
        if g.code in (0xE047, 0xE048) and g.y < up.top:
            b, at = _time(bars, g.x + 5, None, 12)
            b.marks.append(Mark(at, "segno" if g.code == 0xE047 else "coda", "", 0, True))


def _pedals(s: System, bars: list[Bar]) -> None:
    """Ped. 和星号，或者一条带钩的横线"""
    low = s.staves[1]
    floor = min((t.top for t in s.source.staves if t.top > low.bottom + 1), default=1e9)
    inside = lambda y: s.staves[0].bottom + 2 < y < floor - 2
    downs = [(g.x, g.y) for g in s.source.glyphs if g.code == 0xE650 and inside(g.y)]
    stars = [(g.x, g.y) for g in s.source.glyphs if g.code == 0xE655 and inside(g.y)]
    flat = [(min(x0, x1), max(x0, x1), y0) for x0, y0, x1, y1, _ in s.source.lines if abs(y0 - y1) < 0.05]
    flat += [(min(a[0], b[0]), max(a[0], b[0]), a[1]) for bend in s.source.bends for a, b in zip(bend, bend[1:]) if abs(a[1] - b[1]) < 0.05]
    flat = [l for l in flat if low.bottom + 2 < l[2] < floor - 2 and l[1] - l[0] > 2]
    walls = [(x0, min(y0, y1), max(y0, y1)) for x0, y0, x1, y1, _ in s.source.lines if abs(x0 - x1) < 0.3 and 1.5 < abs(y1 - y0) < 14]
    walls += [(a[0], min(a[1], b[1]), max(a[1], b[1])) for bend in s.source.bends for a, b in zip(bend, bend[1:]) if abs(a[0] - b[0]) < 0.3 and 1.5 < abs(a[1] - b[1]) < 14]
    hook = lambda x, y: any(abs(w[0] - x) < 0.8 and w[2] < y + 0.8 and w[2] > y - 0.8 for w in walls)  # 向上的钩
    spans = []
    for x, y in downs:
        line = [l for l in flat if x + 5 < l[0] < x + 27 and abs(l[2] - y) < 8]
        spans.append([x + 5, y, max(l[1] for l in line) if line else None])
    for l in flat:  # 没写 Ped.，只画了两头带钩的横线
        if hook(l[0], l[2]) and (hook(l[1], l[2]) or l[1] > low.right - 6) and l[1] - l[0] > 12:
            spans.append([l[0] + 2, l[2], l[1]])
    spans.sort()
    for k, (x, y, end) in enumerate(spans):
        stop = next((q[0] for q in spans[k + 1 :] if abs(q[1] - y) < 14), None)
        if end is None:
            end = min((q[0] + 9 for q in stars if q[0] > x and abs(q[1] - y) < 14 and (stop is None or q[0] < stop)), default=None)
        b0, t0 = _time(bars, x, None, 14)
        b0.marks.append(Mark(t0, "pedal", "start", 1, False))
        if end is not None:
            b1 = _bar_at(bars, end - 4)
            after = [e.start for e in b1.events if e.start is not None and not e.grace and not e.full and _middle(e) > end - 1]
            t1 = min(after, default=b1.length)
        elif stop is not None:
            b1, t1 = _time(bars, stop, None, 14)
        else:
            b1, t1 = bars[-1], bars[-1].length
        if b0 is b1 and t1 <= t0:
            t1 = b1.length
        b1.marks.append(Mark(t1, "pedal", "stop", 1, False))


# MARK: 几房子


def _endings(systems: list[System], rows: dict) -> None:
    open_: list | None = None
    for s in systems:
        bars = rows[id(s)]
        if not bars:
            continue
        up = s.staves[0]
        hooks = []  # (左, 右, y, 右端有没有钩)
        walls = [(x0, min(y0, y1), max(y0, y1)) for x0, y0, x1, y1, _ in s.source.lines if abs(x0 - x1) < 0.3 and 2 < abs(y1 - y0) < 16]
        walls += [(a[0], min(a[1], b[1]), max(a[1], b[1])) for bend in s.source.bends for a, b in zip(bend, bend[1:]) if abs(a[0] - b[0]) < 0.3 and 2 < abs(a[1] - b[1]) < 16]
        flat = [(min(x0, x1), max(x0, x1), y0) for x0, y0, x1, y1, _ in s.source.lines if abs(y0 - y1) < 0.05 and abs(x1 - x0) > 15]
        flat += [(min(a[0], b[0]), max(a[0], b[0]), a[1]) for bend in s.source.bends for a, b in zip(bend, bend[1:]) if abs(a[1] - b[1]) < 0.05 and abs(a[0] - b[0]) > 15]
        for x0, x1, y in flat:
            if up.top - 60 < y < up.top - 4:
                hooks.append((x0, x1, y, any(abs(w[0] - x1) < 0.8 and w[1] - 0.8 < y < w[1] + 2 for w in walls), any(abs(w[0] - x0) < 0.8 and w[1] - 0.8 < y < w[1] + 2 for w in walls)))
        labels = [(x, y, t, size) for x, y, t, font, size in s.texts if re.fullmatch(r"\d\.?(\s*[-,.]\s*\d\.?)*\.?", t) and ("." in t or re.search("Bold|Black", font)) and up.top - 60 < y < up.top - 2]
        for x, y, t, size in sorted(labels):
            line = [h for h in hooks if h[0] - 1 < x < h[0] + 14 and h[2] - 2 < y < h[2] + 16]
            if not line:
                continue
            x0, x1, _, closed, _ = min(line, key=lambda h: abs(h[0] - x))
            inside = [b for b in bars if b.right > x0 + 6 and b.left < x1 - 6]
            if not inside:
                continue
            numbers = ",".join(re.findall(r"\d", t))
            for k, b in enumerate(inside):
                b.ending = (numbers, k == 0, k == len(inside) - 1, closed)
            open_ = [inside[-1], numbers] if x1 > up.right - 8 and not closed and not inside[-1].repeat_end else None
        if open_ and open_[0].system is not s:
            # 上一行没画完的，这一行接着画：左端没有钩
            line = [h for h in hooks if h[0] < bars[0].left + 45 and not h[4]]
            if line:
                x1, closed = line[0][1], line[0][3]
                inside = [b for b in bars if b.left < x1 - 6 and b.ending is None]
                if inside:
                    n, first, _, _ = open_[0].ending
                    open_[0].ending = (n, first, False, False)
                    for k, b in enumerate(inside):
                        b.ending = (open_[1], False, k == len(inside) - 1, closed)
            open_ = None
