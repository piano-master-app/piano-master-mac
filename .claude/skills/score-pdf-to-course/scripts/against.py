"""识谱引擎和读谱工具的结果逐小节比音高。WORK=… against.py　只差整八度的单独列，多半是引擎漏看 8va"""
import json, xml.etree.ElementTree as ET
from difflib import SequenceMatcher
from ctx import WORK, book
from read_pdf import exercise
from facts import mid

NAMES = "C C# D D# E F F# G G# A A# B".split(); _, found = book(); mine = {}
for k in found:
    for m in exercise(k, found[k], []):
        row = (set(), set())
        for e in m.mine:
            if not e.grace and not e.rest:
                for h in e.heads: row[h.staff].add((float(e.start), mid(h, e)))
        mine.setdefault(m.sys["pageno"], []).append((k, m.number, [[p for _, p in sorted(r)] for r in row]))


def read(xml):
    out = []
    for part in ET.fromstring(xml).findall("part"):
        div = 1
        for me in part.findall("measure"):
            now = last = 0; row = (set(), set())
            for e in me:
                dur = float(e.findtext("duration") or 0) / div
                if e.tag == "attributes": div = float(e.findtext("divisions") or div)
                elif e.tag in ("backup", "forward"): now += -dur if e.tag == "backup" else dur
                elif e.tag == "note" and e.find("grace") is None:
                    at = last if e.find("chord") is not None else now
                    if e.find("chord") is None: last = now; now += dur
                    p = e.find("pitch")
                    if p is not None: row[int(e.findtext("staff") or 1) - 1].add((round(at, 3), 12 * (int(p.findtext("octave")) + 1) + {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}[p.findtext("step")] + int(float(p.findtext("alter") or 0))))
            out.append([[p for _, p in sorted(r)] for r in row])
    return out


total = same = octave = 0
for f in sorted((WORK / "ocr").glob("*.json")):
    p = int(f.stem); o, a = read(json.loads(f.read_text())["xml"]), mine.get(p, [])
    pairs = list(zip(range(len(a)), range(len(o)))) if len(a) == len(o) else [(i + t, j + t) for i, j, n in SequenceMatcher(None, [str(m[2]) for m in a], [str(m) for m in o], False).get_matching_blocks() for t in range(n)]
    total += len(a); hit = {i for i, _ in pairs}
    if len(a) != len(o): print(f"第 {p} 页小节数 {len(a)}，引擎 {len(o)}")
    for i, j in pairs:
        diff = [(s, x, y) for s, (x, y) in enumerate(zip(a[i][2], o[j])) if x != y]
        if not diff: same += 1
        elif all(len(x) == len(y) and len({q - r for q, r in zip(x, y)}) == 1 and (x[0] - y[0]) % 12 == 0 for _, x, y in diff): octave += 1; print(f"第 {p} 页 {a[i][0]}·第{a[i][1]}个小节 {'右左'[diff[0][0]]} 差整八度")
        else:
            for s, x, y in diff: print(f"第 {p} 页 {a[i][0]}·第{a[i][1]}个小节 {'右左'[s]}", *(NAMES[v % 12] + str(v // 12 - 1) for v in x), "| 引擎", *(NAMES[v % 12] + str(v // 12 - 1) for v in y))
    for i in range(len(a)):
        if i not in hit: print(f"第 {p} 页 {a[i][0]}·第{a[i][1]}个小节 没对上")
print(f"{total} 小节，完全一致 {same}，只差八度 {octave}")
