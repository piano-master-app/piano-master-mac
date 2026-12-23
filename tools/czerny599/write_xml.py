"""把读出来的一条练习写成 MusicXML。"""
from collections import defaultdict
from fractions import Fraction as F
from xml.sax.saxutils import escape

DIV = 48
TYPES = {F(4): "whole", F(2): "half", F(1): "quarter", F(1, 2): "eighth", F(1, 4): "16th", F(1, 8): "32nd", F(1, 16): "64th"}
ACC_NAME = {1: "sharp", -1: "flat", 0: "natural"}


def d(v):
    v = F(v) * DIV
    assert v.denominator == 1, v
    return int(v)


def numbers(ms):
    """小节号照原谱印的来：反复处拆成两半的小节，有的条目后一半不占号。"""
    off = 1 if getattr(ms[0], "partial", 0) else 0; out = []
    printed = {}
    for m in ms:
        s = m.sys
        if any(o.sys is s for o in ms[:ms.index(m)]): continue
        st = s["staves"][0]
        lab = [t for t in s["texts"] if t[3] == "Academico-Italic" and t[2].strip().isdigit() and st.top - 45 < t[1] < st.top + 2 and t[0] < s["x0"] + 14]
        if lab: printed[id(m)] = int(lab[-1][2])
    n = -off; extra = set()
    for k, m in enumerate(ms):
        n += 1
        # 前面半小节、后面半小节之后，印的号比数的小 1，说明后半没有占号
        out.append(n)
        if getattr(m, "partial", 0) and k and getattr(ms[k - 1], "partial", 0):
            later = [(j, printed[id(o)]) for j, o in enumerate(ms[k + 1:], k + 1) if id(o) in printed]
            if later and later[0][1] == n + (later[0][0] - k) - 1: extra.add(k); n -= 1; out[-1] = n
    bad = [(printed[id(m)], v) for m, v in zip(ms, out) if id(m) in printed and printed[id(m)] != v]
    return out, extra, bad


def write(number, ms, title, composer, tempo, source):
    nums, extra, bad = numbers(ms); order = {id(m): k for k, m in enumerate(ms)}
    out = ['<?xml version="1.0" encoding="UTF-8"?>', '<!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">', '<score-partwise version="4.0">',
           f"<work><work-title>{escape(title)}</work-title></work>", f'<identification><creator type="composer">{escape(composer)}</creator><rights>{escape(source)}</rights><encoding><software>czerny599/read_pdf.py</software></encoding></identification>',
           '<part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>', '<part id="P1">']
    # 连线编号：同一时间不能重号；两个声部在文件里先后写，所以跨声部时隔一小节才能重用
    pos = lambda e: (order[id(e.meas)], e.at, 0 if e.grace else 1, e.x)
    slurs = sorted(((e, o, up) for m in ms for e in m.mine for o, up in getattr(e, "slurs", [])), key=lambda t: pos(t[0])); slots = {}; starts, stops = defaultdict(list), defaultdict(list)
    for a, b, up in slurs:
        n = next(n for n in range(1, 17) if n not in slots or order[id(slots[n].meas)] < order[id(a.meas)] or (slots[n].staff == a.staff == b.staff and slots[n].voice == a.voice == b.voice and pos(slots[n]) <= pos(a)))
        slots[n] = b; starts[id(a)].append((n, up)); stops[id(b)].append(n)
    # 渐变线：换行断开的接成一条
    marks = defaultdict(list); wedges = []
    for m in ms:
        for w in m.words:
            if w[1] == "wedge": wedges.append([order[id(m)], w[0], w[2], order[id(w[3][0])], w[3][1], w[3][2], w[3][3], w[4]])
            else: marks[id(m)].append(w)
    wedges.sort(key=lambda w: (w[0], w[1])); joined = []
    for w in wedges:
        p = joined[-1] if joined else None
        if p and p[5] and w[6] and p[2] == w[2] and ms[p[3]].sys is not ms[w[0]].sys and p[3] + 1 == w[0]: p[3], p[4], p[5] = w[3], w[4], w[5]
        else: joined.append(w)
    for a, t1, kind, b, t2, _, _, where in joined: marks[id(ms[a])].append((t1, "wedge", kind, where)); marks[id(ms[b])].append((t2, "wedge", "stop", where))
    # 八度记号：开始写在第一个音前面，结束写在最后一个音后面
    shift = {}
    for i in range(2):
        run = []
        def flush():
            if run: a, b = run[0], run[-1]; shift[id(a)] = "down"; shift[id(b)] = shift.get(id(b), "") + "stop"; run.clear()
        for e in sorted((e for m in ms for e in m.mine if e.staff == i and e.heads and not (e.grace and not e.target)), key=pos):
            if getattr(e, "ottava", False): run.append(e)
            elif not e.grace: flush()
        flush()
    clefs = [None, None]
    for k, m in enumerate(ms):
        half = k in extra; out.append(f'<measure number="{"X" if half else ""}{nums[k]}"' + (' implicit="yes"' if half or (k == 0 and nums[0] == 0) else "") + ">")
        if m.start_repeat and k: out.append('<barline location="left"><bar-style>heavy-light</bar-style><repeat direction="forward"/></barline>')
        at = [""] * 5
        if k == 0: at[0] = f"<divisions>{DIV}</divisions>"; at[3] = "<staves>2</staves>"
        if k == 0 or m.fifths != ms[k - 1].fifths: at[1] = f"<key><fifths>{m.fifths}</fifths></key>"
        if k == 0 or m.beats != ms[k - 1].beats: at[2] = ("<time" + (' symbol="common"' if m.beats == (4, 4) else "") + f"><beats>{m.beats[0]}</beats><beat-type>{m.beats[1]}</beat-type></time>")
        change = [[], []]
        for i in range(2):
            for j, (x, c) in enumerate(m.clefs[i]):
                later = [e.start for e in m.mine if e.staff == i and e.start is not None and e.x > x - 0.5]; t = F(0) if j == 0 else min(later, default=None)
                if t is None: continue  # 画在小节末尾，从下一小节起算
                change[i].append((t, c))
            t0 = [c for t, c in change[i] if t == 0][-1]
            if t0 != clefs[i]: at[4] += f'<clef number="{i + 1}"><sign>{t0}</sign><line>{2 if t0 == "G" else 4}</line></clef>'; clefs[i] = t0
            change[i] = [(t, c) for t, c in change[i] if t > 0]
        if any(at): out.append("<attributes>" + "".join(at) + "</attributes>")
        now = F(0)
        def go(t):
            nonlocal now
            if t > now: out.append(f"<forward><duration>{d(t - now)}</duration></forward>")
            elif t < now: out.append(f"<backup><duration>{d(now - t)}</duration></backup>")
            now = t
        if k == 0 and tempo and not any(w[1] == "tempo" for w in marks[id(m)]): out.append(f'<sound tempo="{tempo}"/>')
        for w in sorted(marks[id(m)], key=lambda w: (w[0], w[2] != "stop")):
            go(min(w[0], m.length)); t, kind, v, where = w[:4]; place = "above" if where == 0 else "below"; staff = 2 if where == 2 else 1
            if kind == "dynamic": body = f"<dynamics><{v}/></dynamics>"
            elif kind == "wedge": body = f'<wedge type="{v}" number="1"/>'
            elif kind == "tempo": body = f'<words font-weight="bold">{escape(v)}</words>'; place = "above"
            else: body = f'<words{"" if v in ("Fine", "D.C. al Fine") else " font-style=" + chr(34) + "italic" + chr(34)}>{escape(v)}</words>'
            sound = f'<sound tempo="{tempo}"/>' if kind == "tempo" and tempo else '<sound fine="yes"/>' if v == "Fine" else '<sound dacapo="yes"/>' if v == "D.C. al Fine" else ""
            out.append(f'<direction placement="{place}"><direction-type>{body}</direction-type><staff>{staff}</staff>{sound}</direction>')
        for i in range(2):
            vs = sorted({e.voice for e in m.mine if e.staff == i and not e.grace})
            for v in vs:
                go(F(0)); es = sorted((e for e in m.mine if e.staff == i and not e.grace and e.voice == v), key=lambda e: e.start); tags = tuplets(es)
                pending = change[i] if v == vs[0] else []
                for e in es:
                    while pending and pending[0][0] <= e.start:
                        t, c = pending.pop(0); go(t); out.append(f'<attributes><clef number="{i + 1}"><sign>{c}</sign><line>{2 if c == "G" else 4}</line></clef></attributes>'); clefs[i] = c
                    go(e.start)
                    for q in e.graces + [e]:
                        s8 = shift.get(id(q), "")
                        if s8.startswith("down"): out.append(octave("down", i))
                        out.append(note(q, i, v, starts, stops, tags if q is e else {}, m))
                        if s8.endswith("stop"): out.append(octave("stop", i))
                    now += e.length
                while pending: t, c = pending.pop(0); go(t); out.append(f'<attributes><clef number="{i + 1}"><sign>{c}</sign><line>{2 if c == "G" else 4}</line></clef></attributes>'); clefs[i] = c
                for g in m.after:
                    if g.staff == i and v == vs[0]: go(m.length); out.append(note(g, i, v, starts, stops, {}, m))
                if v == 1 and now < m.length and len(vs) == 1:  # 原谱省掉没写的休止符
                    while now < m.length: step = min(F(1, 2), m.length - now); out.append(f"<note><rest/><duration>{d(step)}</duration><voice>{i * 4 + v}</voice><type>{TYPES[step]}</type><staff>{i + 1}</staff></note>"); now += step
        go(m.length)
        last = k == len(ms) - 1
        if m.end_repeat: out.append('<barline location="right"><bar-style>light-heavy</bar-style><repeat direction="backward"/></barline>')
        elif last: out.append(f'<barline location="right"><bar-style>{"light-light" if any(w[2] == "D.C. al Fine" for o in ms for w in o.words) else "light-heavy"}</bar-style></barline>')
        out.append("</measure>")
    out += ["</part>", "</score-partwise>"]
    return "\n".join(out), bad


def side(h, f, e, m):
    """指法写在上方还是下方。两个声部时上声部写上面、下声部写下面，免得叠在一起分不清谁是谁的。"""
    if m.two.get(e.staff) and not e.grace: return "above" if e.voice == 1 else "below"
    return "above" if getattr(f, "above", e.staff == 0) else "below"


def octave(kind, i): return f'<direction placement="above"><direction-type><octave-shift type="{kind}" size="8" number="{i + 1}"/></direction-type><staff>{i + 1}</staff></direction>'


def tuplets(es):
    """每凑满一组三连音就画一个括号范围。"""
    tags, run, total = {}, [], F(0)
    for e in es:
        if not e.tuplet: run, total = [], F(0); continue
        run.append(e); total += e.length; unit = max(min(o.dur for o in run), F(1, 4) if all(o.dur <= F(1, 4) for o in run) else F(1, 2))
        if total == 2 * unit or total == 2 * min(o.dur for o in run) and len(run) == 3:
            tags[id(run[0])] = "start"; tags[id(run[-1])] = "stop"
            run, total = [], F(0)
    return tags


def beam_tags(e, group):
    es = sorted(group, key=lambda o: o.x); k = es.index(e); out = ""
    for level in range(1, e.beams + 1):
        a = k > 0 and es[k - 1].beams >= level; b = k + 1 < len(es) and es[k + 1].beams >= level
        kind = "continue" if a and b else "end" if a else "begin" if b else "backward hook" if k > 0 and (k == len(es) - 1 or es[k - 1].dots) else "forward hook"
        if level == 1 and len(es) == 1: return ""
        out += f'<beam number="{level}">{kind}</beam>'
    return out


def note(e, i, v, starts, stops, tags, m):
    out = []; voice = i * 4 + v
    grace = f'<grace{" slash=" + chr(34) + "yes" + chr(34) if e.slash else ""}/>' if e.grace else ""
    dur = "" if e.grace else f"<duration>{d(e.length)}</duration>"
    if e.rest:
        whole = i in getattr(m, "rest_bar", set()) and e.length == m.length
        return f'<note><rest{" measure=" + chr(34) + "yes" + chr(34) if whole else ""}/>{dur}<voice>{voice}</voice>' + ("" if whole else f"<type>{TYPES[e.dur]}</type>" + "<dot/>" * e.dots) + (time_mod(e) if e.tuplet else "") + f"<staff>{i + 1}</staff></note>"
    heads = []
    for h in sorted(e.heads, key=lambda h: -h.y):
        if not any(h.step == q.step and h.octave == q.octave and h.staff == q.staff for q in heads): heads.append(h)
    group = [o for o in m.mine if o.beam is not None and o.beam == e.beam and o.grace == e.grace] if e.beam else []
    for n, h in enumerate(heads):
        up = 1 if getattr(e, "ottava", False) else 0
        s = "<note>" + grace + ("<chord/>" if n else "") + f"<pitch><step>{h.step}</step>" + (f"<alter>{h.alter}</alter>" if h.alter else "") + f"<octave>{h.octave + up}</octave></pitch>" + dur
        s += '<tie type="stop"/>' * getattr(h, "tie_stop", False) + '<tie type="start"/>' * getattr(h, "tie_start", False) + f"<voice>{voice}</voice><type>{TYPES[e.dur]}</type>" + "<dot/>" * e.dots
        if h.acc is not None: s += f"<accidental>{ACC_NAME[h.acc]}</accidental>"
        if e.tuplet: s += time_mod(e)
        if e.stem: s += f"<stem>{'up' if e.up else 'down'}</stem>"
        s += f"<staff>{h.staff + 1}</staff>"
        if n == 0 and group: s += beam_tags(e, group)
        no = '<tied type="stop"/>' * getattr(h, "tie_stop", False) + '<tied type="start"/>' * getattr(h, "tie_start", False)
        if n == 0:
            no += "".join(f'<slur type="stop" number="{q}"/>' for q in stops[id(e)]) + "".join(f'<slur type="start" number="{q}" placement="{"above" if up_ else "below"}"/>' for q, up_ in starts[id(e)])
            if id(e) in tags: no += f'<tuplet type="{tags[id(e)]}" bracket="no"' + (f' show-number="{"actual" if any_three(e, m) else "none"}"' if tags[id(e)] == "start" else "") + "/>"
            if e.orn: no += f"<ornaments><{e.orn}/>" + (f"<accidental-mark>{ACC_NAME[e.orn_acc]}</accidental-mark>" if hasattr(e, "orn_acc") else "") + "</ornaments>"
        f = getattr(h, "finger", None)
        if f: no += "<technical>" + f'<fingering placement="{side(h, f, e, m)}">{f.n}</fingering>' + "".join(f'<fingering{" substitution=" + chr(34) + "yes" + chr(34) if not e.orn else ""}>{q.n}</fingering>' for q in getattr(f, "more", [])) + "</technical>"
        if n == 0 and e.artic: no += "<articulations>" + "".join(f"<{a}/>" for a in ("accent", "strong-accent", "staccato", "tenuto") if a in e.artic) + "</articulations>"
        out.append(s + (f"<notations>{no}</notations>" if no else "") + "</note>")
    return "".join(out)


def time_mod(e): return "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>"


def any_three(e, m):
    """原谱在这一组上印了“3”没有。"""
    return any(-6 < g.x - e.x < 45 and abs(g.y - (e.y0 + e.y1) / 2) < 45 for g in m.trip)
