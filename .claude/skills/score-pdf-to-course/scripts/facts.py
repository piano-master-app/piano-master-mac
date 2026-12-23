"""从读好的谱里取事实和找疑点。WORK=… facts.py digest 1-34 | bars 36:1,9-12 72:14 | doubts"""
import re, sys
from collections import Counter, defaultdict
from fractions import Fraction as F
from ctx import book
from read_pdf import ACC, STEPS, exercise
from write_xml import numbers

SHARP, SEMI = {1: "#", -1: "b", 0: ""}, dict(C=0, D=2, E=4, F=5, G=7, A=9, B=11)
VALUE = {F(4): "全", F(2): "二分", F(1): "四分", F(1, 2): "八分", F(1, 4): "十六分", F(1, 8): "三十二分"}
up = lambda e: 1 if getattr(e, "ottava", False) else 0
name = lambda h, e: h.step + SHARP[h.alter] + str(h.octave + up(e))
mid = lambda h, e: 12 * (h.octave + up(e) + 1) + SEMI[h.step] + h.alter
finger = lambda h: h.finger.n if getattr(h, "finger", None) else None
place = lambda h: h.octave * 7 + STEPS.index(h.step)


def bar(m, i):
    out = []
    for e in sorted((e for e in m.mine if e.staff == i), key=lambda e: e.x):
        if e.rest: out.append("-"); continue
        out.append(("~" if e.grace else "") + "+".join(name(h, e) + (f"({finger(h)})" if finger(h) else "") for h in sorted(e.heads, key=lambda h: -h.y)) + ("'" if "staccato" in e.artic else ""))
    return " ".join(out)


def digest(k, ms):
    """写讲解用：调号、音域、时值、几个音一起弹、记号、重复的小节、最密和跳得最远的地方。"""
    nums = numbers(ms)[0]; no = {id(m): n for m, n in zip(ms, nums)}; notes = [(m, e) for m in ms for e in sorted(m.mine, key=lambda e: e.x) if e.heads and not e.grace]
    print(f"【{k}】第 {ms[0].sys['pageno']} 页 升降号 {ms[0].fifths} {ms[0].beats[0]}/{ms[0].beats[1]} {nums[-1]} 小节 谱号 {ms[0].clefs[0][0][1]}{ms[0].clefs[1][0][1]} 文字 {[(no[id(m)], w[2]) for m in ms for w in m.words if w[1] in ('tempo', 'word', 'dynamic')]}")
    for i in (0, 1):
        mine = [(m, e) for m, e in notes if e.staff == i]; hs = [(mid(h, e), name(h, e)) for _, e in mine for h in e.heads]
        if not hs: continue
        line = [(m, e) for m, e in mine if e.voice == 1]; far = sorted(((abs(mid(y.heads[0], y) - mid(x.heads[0], x)), no[id(b)]) for (_, x), (b, y) in zip(line, line[1:])), reverse=True)[:3]
        print(f"  {'右左'[i]} {min(hs)[1]}–{max(hs)[1]} 时值 {dict(Counter(('三连' if e.tuplet else '') + VALUE.get(e.dur, str(e.dur)) + '.' * e.dots for _, e in mine).most_common(4))} 同时 {dict(Counter(len(e.heads) for _, e in mine))} 两声部 {sum(m.two.get(i, 0) for m in ms)} 小节 大跳 {far}")
    ev = [e for m in ms for e in m.mine]; seen, again = {}, []
    for m, n in zip(ms, nums):
        s = str([(e.staff, str(e.start), sorted(mid(h, e) for h in e.heads)) for e in sorted(m.mine, key=lambda e: (e.staff, e.x)) if e.heads and not e.grace])
        if s in seen: again.append(f"{n}={seen[s]}")
        else: seen[s] = n
    print("  ", dict(倚音=sum(e.grace for e in ev), 装饰=sum(bool(e.orn) for e in ev), 跳音=sum("staccato" in e.artic for e in ev), 延音线=sum(getattr(h, "tie_start", False) for e in ev for h in e.heads), 休止=sum(e.rest for e in ev), 临时记号=sum(h.acc is not None for e in ev for h in e.heads)), "重复", again,
          "最密", sorted(((round(sum(len(e.heads) for e in m.mine) / float(m.length), 1), n) for m, n in zip(ms, nums)), reverse=True)[:2], "反复", [n for m, n in zip(ms, nums) if m.end_repeat])
    for j in (0, len(ms) // 2): print(f"   {nums[j]} 右 {bar(ms[j], 0)} | 左 {bar(ms[j], 1)}")


def doubts(found):
    """拍数对了也可能读错的地方。每一条都要对着原图看，不要直接改。"""
    for k in found:
        ms = exercise(k, found[k], []); nums = numbers(ms)[0]; tops = []
        for m, n in zip(ms, nums):
            for i in (0, 1):
                at = defaultdict(list)
                for e in m.mine:
                    if e.staff != i or e.grace or not e.heads: continue
                    f = [finger(h) for h in e.heads]
                    if len(e.heads) > 1 and any(f) and not all(f) and (1 in f or 5 in f):
                        h = max(e.heads, key=place) if (5 in f) == (i == 0) else min(e.heads, key=place)
                        if not finger(h): print(f"{k}·{n}{'右左'[i]} 和弦只标一根手指，位置不像：{'+'.join(name(h, e) + (f'({finger(h)})' if finger(h) else '') for h in e.heads)}")
                    at[e.start] += [(place(h), finger(h)) for h in e.heads if finger(h)]
                for t, c in at.items():
                    f = [q[1] for q in sorted(c)]
                    if f != sorted(f, reverse=i == 1) or len(set(f)) < len(f): print(f"{k}·{n}{'右左'[i]} 第 {t} 拍指法高低次序反常 {f}")
            hs = [[mid(h, e) for e in m.mine if e.staff == i and not e.grace for h in e.heads] for i in (0, 1)]
            if all(hs) and sum(hs[1]) / len(hs[1]) > sum(hs[0]) / len(hs[0]): print(f"{k}·{n} 左手整体比右手高：谱号或 8va 可能读错，也可能是双手交叉")
        line = [(n, e, max(e.heads, key=place)) for m, n in zip(ms, nums) for e in sorted(m.mine, key=lambda e: e.x) if e.staff == 0 and e.heads and not e.grace and e.voice == 1]
        for (a, x, p), (b, y, q) in zip(line, line[1:]):
            if up(x) != up(y) and (x.beam and x.beam == y.beam or abs(mid(q, y) - mid(p, x)) > 12): print(f"{k}·{a}→{b} 8va 在这里{'开始' if up(y) else '结束'}，{name(p, x)}→{name(q, y)}{'，同一条梁中间' if x.beam and x.beam == y.beam else ''}")


if __name__ == "__main__":
    _, found = book(); what, args = sys.argv[1], sys.argv[2:]
    if what == "doubts": doubts(found)
    elif what == "digest":
        a, _, b = (args or [f"{min(found)}-{max(found)}"])[0].partition("-")
        for k in range(int(a), int(b or a) + 1): digest(k, exercise(k, found[k], []))
    else:
        for a in args:
            k, _, want = a.partition(":"); want = {n for r in want.split(",") for p in [r.split("-")] for n in range(int(p[0]), int(p[-1]) + 1)}; ms = exercise(int(k), found[int(k)], [])
            for n, m in zip(numbers(ms)[0], ms):
                if n in want: print(f"{k}·{n} 右 {bar(m, 0)} | 左 {bar(m, 1)}")
