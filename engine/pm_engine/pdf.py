"""从制谱软件导出的 PDF 直接得到曲谱：vector.py 读音符和节奏，marks.py 配记号，这里分声部、写成 MusicXML，按页交给桌面端。

每页的结果和图像识别（recognize.py）的格式相同，桌面端核对、修改的流程两边通用。
"""

from __future__ import annotations

import math
import re
from collections import defaultdict
from collections.abc import Callable
from fractions import Fraction as F
from xml.sax.saxutils import escape

from pm_engine import marks, vector
from pm_engine.vector import Bar, Event, NotExact, System

TYPES = {F(8): "breve", F(4): "whole", F(2): "half", F(1): "quarter", F(1, 2): "eighth", F(1, 4): "16th", F(1, 8): "32nd", F(1, 16): "64th", F(1, 32): "128th"}
SIGNS = {1: "sharp", -1: "flat", 0: "natural", 2: "double-sharp", -2: "flat-flat"}
DOUBT = 0.6  # 推算节奏时说不通的程度到了这里，就请人看一眼


def read(path: str, progress: Callable[[str, float], None] = lambda stage, value: None) -> dict:
    """返回 {"title", "composer", "pages": [每页的结果；没有谱的页是 None]}；不能直接读时抛 NotExact"""
    progress("notes", 0.05)
    pages = vector.load(path)
    systems = [s for i, p in enumerate(pages) for s in vector._systems(p, i)]
    if not systems:
        raise NotExact("没有读到五线谱")
    vector.ties(systems)
    progress("notes", 0.4)
    state, bars, ottavas = vector.State(), [], {}
    for k, s in enumerate(systems):
        numbers, ottavas[id(s)] = vector._numbers(s), vector._ottavas(s)
        for b in vector.bars_of([s], state):
            vector._pitches(b, ottavas[id(s)])
            vector._solve(b, [n for n in numbers if b.left < n[0] < b.right])
            _settle(b)
            bars.append(b)
        progress("notes", 0.4 + 0.4 * (k + 1) / len(systems))
    _opening(bars[0])
    if not any(e.heads for b in bars for e in b.events):
        raise NotExact("没有读到音符")
    for b in vector.untie(bars):
        vector._pitches(b, ottavas[id(b.system)])
    progress("marks", 0.85)
    title, composer, heading = _heading(pages[systems[0].page], systems[0])
    slurs = marks.attach(systems, bars, heading)
    _ottava_marks(systems, bars, ottavas)
    for b in bars:
        _homes(b)
        for i in (0, 1):
            _voices([e for e in b.events if e.home == i and not e.grace])
    out = _Writer(bars, slurs, title, composer).pages(len(pages))
    progress("done", 1.0)
    return {"title": title, "composer": composer, "pages": out}


def _opening(bar: Bar) -> None:
    """弱起：第一小节一只手只有几个音，另一只手画着整小节休止，小节长度以有音的那只手为准"""
    end = max((e.start + e.len for e in bar.events if e.heads and not e.grace), default=F(0))
    rests = [e for e in bar.events if e.full]
    if rests and 0 < end < bar.full and not any(not e.heads and not e.full and e.start + e.len > end for e in bar.events):
        bar.length, bar.pickup = end, True
        for e in rests:
            e.dur = end


def _settle(bar: Bar) -> None:
    """节奏完全说不通的小节：按从左到右的先后排开，至少音和顺序是对的"""
    line = [e for e in bar.events if not e.grace]
    for e in line:
        if e.start is None:
            e.start = F(0)
    moving = [e for e in line if not e.full]
    if bar.cost < 90 or not moving:
        bar.length = max(bar.length, max((e.start + e.len for e in moving), default=F(0)))
        return
    for e in moving:
        e.ratio, e.tuplet, e.count = F(1), None, None
    now, k = F(0), 0
    moving.sort(key=lambda e: e.x)
    while k < len(moving):
        j = k
        while j < len(moving) and moving[j].x - moving[k].x < 2:
            moving[j].start = now
            j += 1
        now += min(e.len for e in moving[k:j])
        k = j
    bar.length = max(bar.full, max(e.start + e.len for e in moving))


# MARK: 声部


def _homes(bar: Bar) -> None:
    beams: dict[int, list[Event]] = defaultdict(list)
    for e in bar.events:
        e.home = e.staff
        if e.group is not None:
            beams[e.group].append(e)
    for es in beams.values():
        upper = sum(e.staff == 0 for e in es)
        first = min(es, key=lambda e: e.x).staff
        for e in es:
            e.home = 0 if upper * 2 > len(es) else 1 if upper * 2 < len(es) else first
    # 夹在这样的符杠中间、同一组连音里的休止符也跟着走
    for e in bar.events:
        if not e.heads and e.tuplet is not None:
            e.home = next((o.home for o in bar.events if o.tuplet == e.tuplet and o.group is not None), e.staff)


def _voices(events: list[Event]) -> None:
    """一行谱里同时进行的几条旋律分开。符杠连着的、同一组连音的一定在同一个声部；符干朝上的放第一声部，朝下的放第二声部"""
    if not events:
        return
    timed = sorted(events, key=lambda e: (e.start, e.x))
    apart = all(b.start >= a.start + a.len for a, b in zip(timed, timed[1:]))
    if apart:
        for e in events:
            e.voice = 1
        return
    parent = {id(e): id(e) for e in events}

    def root(k: int) -> int:
        while parent[k] != k:
            k = parent[k]
        return k

    for key in ("group", "tuplet"):
        first: dict = {}
        for e in timed:
            v = getattr(e, key)
            if v is not None:
                if v in first:
                    parent[root(id(e))] = root(id(first[v]))
                else:
                    first[v] = e
    units: dict[int, list[Event]] = defaultdict(list)
    for e in timed:
        units[root(id(e))].append(e)
    voices: list[list[Event]] = [[] for _ in range(12)]
    clash = lambda es, v: any(a.start < b.start + b.len and b.start < a.start + a.len for a in es for b in voices[v])
    # 先放有音的，再把休止符填进空当
    order = sorted(units.values(), key=lambda es: (not any(e.heads for e in es), es[0].start, sum(e.up is False for e in es) > len(es) / 2))
    for es in order:
        notes = [e for e in es if e.heads]
        down = sum(e.up is False for e in notes) > len(notes) / 2 if notes else None
        best = None
        for v in range(12):
            if clash(es, v):
                continue
            cost = 2.0 * v
            if notes and voices[v] and es[0].start not in {e.start + e.len for e in voices[v]}:
                cost += 2.5  # 接在刚好结束的声部后面最自然
            if notes and any(e.up is not None for e in notes):
                cost += 0 if down == (v % 2 == 1) else 3
            elif notes:  # 全音符没有符干：比同时响的音低就归下面的声部
                rest = [h.y for e in timed if e not in es and e.start < es[-1].start + es[-1].len and es[0].start < e.start + e.len for h in e.heads]
                low = bool(rest) and sum(h.y for e in notes for h in e.heads) / sum(len(e.heads) for e in notes) > sum(rest) / len(rest)
                cost += 0 if low == (v % 2 == 1) else 4
            elif voices[v]:  # 休止符：前后接得上的声部优先；写得高的归上面的声部
                ends = {e.start + e.len for e in voices[v]} | {F(0)}
                cost += (0 if es[0].start in ends else 2) + (0 if any(e.start == es[-1].start + es[-1].len for e in voices[v]) else 1)
                others = [h.y for e in voices[v] for h in e.heads]
                rivals = [h.y for w, q in enumerate(voices) if w != v for e in q for h in e.heads]
                if others and rivals and (es[0].y < sum(rivals) / len(rivals)) != (sum(others) / len(others) < sum(rivals) / len(rivals)):
                    cost += 1.5
            else:
                cost += 2
            if best is None or cost < best[0]:
                best = (cost, v)
        v = best[1] if best else 11
        voices[v] += es
    for a in range(12):  # 前后能接上的并成一个声部
        for b in range(a + 1, 12):
            if voices[a] and voices[b] and not clash(voices[b], a):
                voices[a] += voices[b]
                voices[b] = []
    n = 0
    for es in voices:
        if es:
            n += 1
            for e in es:
                e.voice = n


def _filled(bar: Bar) -> bool:
    """每行谱里，每个声部都首尾相接，至少有一个声部正好填满整小节。这样的小节节奏一定说得通"""
    for i in (0, 1):
        whole = False
        lines = [[e for e in bar.events if not e.grace and e.home == i and e.voice == v] for v in {e.voice for e in bar.events if not e.grace and e.home == i}]
        for es in lines:
            es.sort(key=lambda e: e.start)
            if any(a.start + a.len > b.start or (b.start - a.start - a.len).denominator > 2 for a, b in zip(es, es[1:])):
                return False
            whole |= es[0].start == 0 and es[-1].start + es[-1].len == bar.length and all(a.start + a.len == b.start for a, b in zip(es, es[1:]))
        if lines and not whole and not any(e.home != e.staff == i for e in bar.events):  # 这行的后半可能跟着跨行的符杠写到另一行的声部里去了
            return False
    return True


def _ottava_marks(systems: list[System], bars: list[Bar], ranges: dict) -> None:
    runs: list[list] = []
    for s in systems:
        mine = [b for b in bars if b.system is s]
        for left, right, staff, shift in sorted(ranges[id(s)]):
            inside = [(b, e) for b in mine for e in b.events if not e.grace and e.heads and e.staff == staff and left < e.x + 3 < right]
            if not inside or not shift:
                continue
            inside.sort(key=lambda t: t[1].x)
            line = [e for b in bars for e in sorted(b.events, key=lambda e: e.x) if e.heads and not e.grace and e.staff == staff]
            prev = next((r for r in reversed(runs) if r[2:4] == [staff, shift]), None)
            if prev and prev[4] is not s and line.index(inside[0][1]) == line.index(prev[1][1]) + 1:  # 换行接着画的
                prev[1], prev[4] = inside[-1], s
            else:
                runs.append([inside[0], inside[-1], staff, shift, s])
    for (b0, a), (b1, z), staff, shift, _ in runs:
        size = {1: 8, 2: 15}.get(abs(shift), 22)
        b0.marks.append(marks.Mark(a.start, "octave", "down" if shift > 0 else "up", staff, shift > 0, {"size": size}))
        b1.marks.append(marks.Mark(z.start + z.len, "octave", "stop", staff, shift > 0, {"size": size}))


def _heading(page, first: System) -> tuple[str, str, list[tuple]]:
    """曲名、作者，和标题部分的全部文字。第一行谱上面字最大的是曲名，靠右的是作者"""
    top = first.staves[0].top
    above = [t for t in page.texts if t[1] < top - 8 and re.search(r"[^\W\d_]", t[2])]
    if not above:
        return "", "", []
    size = max(t[4] for t in above)
    if size < 13.5 * page.scale * 0.95:  # 没有大字，就没有曲名
        return "", "", []
    lines = [t for t in page.texts if t[1] < top - 8 and t[4] > size - 0.3]
    lines.sort(key=lambda t: (round(t[1]), t[0]))
    title = " ".join(t[2] for t in lines).strip()
    # 靠右、比正文大的一行是作者；谱表正上方的粗体是速度，不算
    rest = [t for t in above if t not in lines and not (re.search("Bold", t[3]) and t[0] < first.staves[0].left + 120)]
    names = [t for t in rest if t[0] > page.width * 0.55]
    composer = min(names, key=lambda t: (-round(t[4], 1), t[1]))[2] if names else ""
    composer = re.sub(r"^(composed by|music by|music:|composer:|作曲[:：]?)\s*", "", composer, flags=re.I)
    bottom = max(t[1] for t in lines)
    return title[:200], composer[:200], lines + [t for t in rest if t in names or t[1] < bottom + 26 * page.scale]


# MARK: 写成 MusicXML


class _Writer:
    def __init__(self, bars: list[Bar], slurs: list, title: str, composer: str):
        self.bars, self.title, self.composer = bars, title, composer
        whole = 1
        for b in bars:
            for v in [b.length, *(m.at for m in b.marks), *(v for e in b.events if not e.grace for v in (e.start, e.len))]:
                whole = math.lcm(whole, v.denominator)
        self.div = whole
        self.ids: dict[int, str] = {}  # 音头、休止符 → 编号
        self._index: dict[str, int] = {}  # 编号 → 在那一页里排第几
        self.listed: dict[int, list] = defaultdict(list)  # 每页的音
        self.doubts: dict[int, list] = defaultdict(list)
        self.starts: dict[int, list] = defaultdict(list)
        self.stops: dict[int, list] = defaultdict(list)
        self._number_slurs(slurs)

    def _number_slurs(self, slurs: list) -> None:
        """同一时间不能有两条连线用同一个号"""
        order: dict[int, tuple] = {}
        for k, b in enumerate(self.bars):
            for e in b.events:
                order[id(e)] = (k, e.start if e.start is not None else F(-1), e.x)
            for e in b.events:
                for q in e.graces:
                    order[id(q)] = (k, e.start, q.x)
            for q in b.after:
                order[id(q)] = (k, b.length, q.x)
        busy: dict[int, tuple] = {}
        for a, z, above in sorted(slurs, key=lambda t: order[id(t[0])]):
            # 两个声部在文件里先后写，隔一小节才能重用
            n = next(n for n in range(1, 99) if n not in busy or busy[n][0] < order[id(a)][0])
            busy[n] = order[id(z)]
            self.starts[id(a)].append((n, above))
            self.stops[id(z)].append(n)

    def pages(self, count: int) -> list[dict | None]:
        out: list[dict | None] = []
        for p in range(count):
            mine = [(k, b) for k, b in enumerate(self.bars) if b.system.page == p]
            if not mine:
                out.append(None)
                continue
            body = "".join(self._bar(k, b, k == mine[0][0]) for k, b in mine)
            head = f"<work><work-title>{escape(self.title)}</work-title></work>" if self.title else ""
            who = f'<creator type="composer">{escape(self.composer)}</creator>' if self.composer else ""
            xml = ('<?xml version="1.0" encoding="UTF-8"?><score-partwise version="4.0">' + head + f"<identification>{who}<encoding><software>Piano Master</software></encoding></identification>"
                   + '<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1">' + body + "</part></score-partwise>")
            page = mine[0][1].system.source
            staffs = []
            for k, s in enumerate(_unique(b.system for _, b in mine)):
                for i, t in enumerate(s.staves):
                    staffs.append({"system": k, "upper": i == 0, "left": round(t.left / page.width, 4), "right": round(t.right / page.width, 4), "top": round(t.top / page.height, 4), "bottom": round(t.bottom / page.height, 4)})
            out.append({"xml": xml, "notes": self.listed[p], "doubts": self.doubts[p], "staffs": staffs})
        return out

    def _d(self, v: F) -> int:
        return int(v * self.div)

    def _bar(self, k: int, b: Bar, opening: bool) -> str:
        prev = self.bars[k - 1] if k else None
        out = [f'<measure number="{k + (0 if self.bars[0].length < self.bars[0].full else 1)}"' + (' implicit="yes"' if k == 0 and b.length < b.full else "") + ">"]
        left = '<bar-style>heavy-light</bar-style>' if b.repeat_start and k else ""
        if b.ending and b.ending[1]:
            left += f'<ending number="{b.ending[0]}" type="start"/>'
        if b.repeat_start and k:
            left += '<repeat direction="forward"/>'
        if left:
            out.append(f'<barline location="left">{left}</barline>')
        at = f"<divisions>{self.div}</divisions>" if opening else ""
        if opening or prev.fifths != b.fifths:
            at += f"<key><fifths>{b.fifths}</fifths></key>"
        if opening or prev.time != b.time:
            at += f"<time><beats>{b.time[0]}</beats><beat-type>{b.time[1]}</beat-type></time>"
        if opening:
            at += "<staves>2</staves>"
        changes: list[list] = [[], []]
        for i in (0, 1):
            before = prev.clefs[i][-1][1] if prev else None
            if opening or b.clefs[i][0][1] != before:
                at += self._clef(i, b.clefs[i][0][1])
            for x, clef in b.clefs[i][1:]:
                later = [e.start for e in b.events if e.staff == i and not e.grace and not e.full and e.x > x - 0.5]
                changes[i].append((min(later, default=b.length), clef))
        if at:
            out.append(f"<attributes>{at}</attributes>")
        self.now = F(0)
        for m in sorted(b.marks, key=lambda m: (m.at, m.value != "stop")):
            if m.kind != "octave":
                out.append(self._go(min(m.at, b.length)) + self._mark(m))
        for i in (0, 1):
            voices = sorted({e.voice for e in b.events if e.home == i and not e.grace}) or [1]
            if not b.events:
                out.append(self._go(F(0)) + f'<note><rest measure="yes"/><duration>{self._d(b.length)}</duration><voice>{i * 4 + 1}</voice><staff>{i + 1}</staff></note>')
                self.now = b.length
            octaves = [m for m in b.marks if m.kind == "octave" and m.staff == i]
            for v in voices:
                es = sorted((e for e in b.events if e.home == i and not e.grace and e.voice == v), key=lambda e: (e.start, e.x))
                main = v == voices[0]
                pending = sorted([(t, 1, self._clef(i, c), True) for t, c in changes[i]] + [(m.at, 0 if m.value == "stop" else 2, self._mark(m), False) for m in octaves], key=lambda q: q[:2]) if main else []
                tags = _tuplets(es)

                def flush(until: F | None) -> None:
                    while pending and (until is None or pending[0][0] <= until):
                        t, _, text, clef = pending.pop(0)
                        out.append(self._go(t) + (f"<attributes>{text}</attributes>" if clef else text))

                for e in es:
                    flush(e.start)
                    out.append(self._go(e.start))
                    for q in e.graces:
                        out.append(self._note(q, b, i, v, {}))
                    out.append(self._note(e, b, i, v, tags))
                    self.now += e.len
                flush(None)
                if main:
                    for q in b.after:
                        if q.staff == i:
                            out.append(self._go(b.length) + self._note(q, b, i, v, {}))
        out.append(self._go(b.length))
        right = ""
        if b.repeat_end:
            right = "<bar-style>light-heavy</bar-style>"
        elif b.final or (k == len(self.bars) - 1):
            right = "<bar-style>light-heavy</bar-style>"
        elif b.double:
            right = "<bar-style>light-light</bar-style>"
        if b.ending and b.ending[2]:
            right += f'<ending number="{b.ending[0]}" type="{"stop" if b.ending[3] or b.repeat_end else "discontinue"}"/>'
        if b.repeat_end:
            right += '<repeat direction="backward"/>'
        if right:
            out.append(f'<barline location="right">{right}</barline>')
        if b.cost >= DOUBT and not _filled(b):
            first = min((e for e in b.events if e.heads and not e.grace), key=lambda e: (e.start, e.staff), default=None)
            if first:
                self.doubts[b.system.page].append({"kind": "rhythm", "note": self._index[self.ids[id(first.heads[0])]]})
        out.append("</measure>")
        return "".join(out)

    def _go(self, t: F) -> str:
        now, self.now = self.now, t
        if t > now:
            return f"<forward><duration>{self._d(t - now)}</duration></forward>"
        if t < now:
            return f"<backup><duration>{self._d(now - t)}</duration></backup>"
        return ""

    @staticmethod
    def _clef(i: int, clef: tuple) -> str:
        return (f'<clef number="{i + 1}"><sign>{clef[0]}</sign><line>{2 if clef[0] == "G" else 4}</line>' + (f"<clef-octave-change>{clef[1]}</clef-octave-change>" if clef[1] else "") + "</clef>")

    @staticmethod
    def _mark(m: marks.Mark) -> str:
        sound = ""
        if m.kind == "dynamic":
            body = f"<dynamics><{m.value}/></dynamics>"
        elif m.kind == "wedge":
            body = f'<wedge type="{m.value}" number="{m.staff + 1}"/>'
        elif m.kind == "octave":
            body = f'<octave-shift type="{m.value}" size="{m.extra["size"]}" number="{m.staff + 1}"/>'
        elif m.kind == "pedal":
            body = f'<pedal type="{m.value}" line="no" sign="yes"/>'
        elif m.kind in ("segno", "coda"):
            body = f"<{m.kind}/>"
            sound = f'<sound {m.kind}="1"/>'
        elif m.kind == "tempo":
            body = f'<words font-weight="bold">{escape(m.value)}</words>' if m.value else ""
            if m.extra["beats"] and m.extra["unit"]:
                body += ("</direction-type><direction-type>" if body else "") + f'<metronome><beat-unit>{m.extra["unit"]}</beat-unit>{"<beat-unit-dot/>" if m.extra["dot"] else ""}<per-minute>{m.extra["beats"]}</per-minute></metronome>'
            elif not body:
                body = f'<words font-weight="bold">= {m.extra["beats"]}</words>'
            if m.extra["bpm"]:
                sound = f'<sound tempo="{m.extra["bpm"]}"/>'
        else:
            low = m.value.lower().replace(" ", "")
            body = f'<words font-style="italic">{escape(m.value)}</words>'
            sound = '<sound fine="yes"/>' if low == "fine" else '<sound dacapo="yes"/>' if low.startswith(("d.c", "dacapo")) else '<sound dalsegno="1"/>' if low.startswith(("d.s", "dalsegno")) else '<sound tocoda="1"/>' if low.startswith("tocoda") else ""
        return f'<direction placement="{"above" if m.above else "below"}"><direction-type>{body}</direction-type><staff>{m.staff + 1}</staff>{sound}</direction>'

    def _note(self, e: Event, b: Bar, i: int, v: int, tags: dict) -> str:
        voice = i * 4 + v if v <= 4 else 8 + i * 8 + v
        length = "" if e.grace else f"<duration>{self._d(e.len)}</duration>"
        ratio = ""
        if e.tuplet is not None and not e.grace:
            ratio = f"<time-modification><actual-notes>{e.count[0]}</actual-notes><normal-notes>{e.count[1]}</normal-notes></time-modification>"
        kind = f"<type>{TYPES.get(e.dur, 'quarter')}</type>" + "<dot/>" * e.dots
        page = b.system.page
        source = b.system.source
        extra = ""
        if id(e) in tags:
            for t in tags[id(e)]:
                extra += f'<tuplet type="{t}" bracket="{"no" if e.group is not None else "yes"}"' + (' show-number="none"' if t == "start" and e.tuplet >= 100 else "") + "/>"
        if e.fermata:
            extra += "<fermata/>"
        if not e.heads:
            name = f"n{len(self.ids)}"
            self.ids[id(e)] = name
            self._put(page, {"id": name, "at": [_part(e.x + 3, source.width), _part(e.y, source.height)]})
            text = '<rest measure="yes"/>' if e.full else "<rest/>"
            return f'<note id="{name}">{text}{length}<voice>{voice}</voice>{"" if e.full else kind + ratio}<staff>{e.staff + 1}</staff>' + (f"<notations>{extra}</notations>" if extra else "") + "</note>"
        heads = []
        for h in sorted(e.heads, key=lambda h: (-h.octave * 7 - "CDEFGAB".index(h.step), h.accidental is None)):
            if not any((h.step, h.octave, h.alter) == (q.step, q.octave, q.alter) for q in heads):
                heads.append(h)
        beams = self._beams(e, b)
        out = []
        for n, h in enumerate(heads):
            name = f"n{len(self.ids)}"
            self.ids[id(h)] = name
            entry: dict = {"id": name, "at": [_part(h.x + h.w / 2, source.width), _part(h.y, source.height)]}
            self._put(page, entry)
            text = f'<note id="{name}">' + (f'<grace{" slash=" + chr(34) + "yes" + chr(34) if e.slash else ""}/>' if e.grace else "") + ("<chord/>" if n else "")
            text += f"<pitch><step>{h.step}</step>" + (f"<alter>{h.alter}</alter>" if h.alter else "") + f"<octave>{h.octave}</octave></pitch>" + length
            text += '<tie type="stop"/>' * h.tie_stop + '<tie type="start"/>' * h.tie_start + f"<voice>{voice}</voice>{kind}"
            if h.accidental is not None:
                text += f"<accidental>{SIGNS[h.accidental]}</accidental>"
            text += ratio
            if e.stem:
                text += f"<stem>{'up' if e.up else 'down'}</stem>"
            text += f"<staff>{h.staff + 1}</staff>" + (beams if n == 0 else "")
            more = '<tied type="stop"/>' * h.tie_stop + '<tied type="start"/>' * h.tie_start
            if n == 0:
                more += "".join(f'<slur type="stop" number="{q}"/>' for q in self.stops[id(e)]) + "".join(f'<slur type="start" number="{q}" placement="{"above" if up else "below"}"/>' for q, up in self.starts[id(e)])
                more += extra
                if e.ornament:
                    more += f"<ornaments><{e.ornament}/></ornaments>"
            if h.finger:
                more += f"<technical><fingering>{h.finger}</fingering></technical>"
            if n == 0 and e.artic:
                more += "<articulations>" + "".join(f"<{a}/>" for a in ("accent", "strong-accent", "staccato", "tenuto", "staccatissimo") if a in e.artic) + "</articulations>"
            if e.arpeggio:
                more += "<arpeggiate/>"
            out.append(text + (f"<notations>{more}</notations>" if more else "") + "</note>")
        return "".join(out)

    def _put(self, page: int, entry: dict) -> None:
        self._index[entry["id"]] = len(self.listed[page])
        self.listed[page].append(entry)

    @staticmethod
    def _beams(e: Event, b: Bar) -> str:
        if e.group is None:
            return ""
        es = sorted((o for o in b.events if o.group == e.group and o.grace == e.grace and (o.grace or (o.home, o.voice) == (e.home, e.voice))), key=lambda o: o.x)
        if len(es) < 2:
            return ""
        k = es.index(e)
        out = ""
        for level in range(1, e.beams + 1):
            before = k > 0 and es[k - 1].beams >= level
            after = k + 1 < len(es) and es[k + 1].beams >= level
            kind = "continue" if before and after else "end" if before else "begin" if after else "backward hook" if k > 0 and (k == len(es) - 1 or es[k - 1].dots or es[k + 1].dots == 0) else "forward hook"
            out += f'<beam number="{level}">{kind}</beam>'
        return out


def _part(v: float, whole: float) -> float:
    return round(min(max(v / whole, 0), 1), 4)


def _unique(items) -> list:
    out: list = []
    for x in items:
        if not any(x is y for y in out):
            out.append(x)
    return out


def _tuplets(es: list[Event]) -> dict[int, list[str]]:
    """每组连音的头和尾"""
    groups: dict[int, list[Event]] = defaultdict(list)
    for e in es:
        if e.tuplet is not None:
            groups[e.tuplet].append(e)
    tags: dict[int, list[str]] = defaultdict(list)
    for g in groups.values():
        tags[id(g[0])].append("start")
        tags[id(g[-1])].append("stop")
    return tags
