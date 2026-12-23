"""检查直接读 PDF 的准确率：读出来的曲谱和标准答案逐小节比。

用法：python eval/pdf_check.py 目录 [-看 音 指法 …]
目录里放成对的 x.pdf 和 x.musicxml（或 x.musicxml.gz），两个都由制谱软件从同一份谱导出，例如：
    mscore -o x.pdf x.mscz; mscore -o x.musicxml x.mscz
两边都是 MusicXML，用同一种方法读，所以写出来的格式也一并检查了。
"""

import argparse
import collections
import gzip
import re
import sys
import xml.etree.ElementTree as ET
from fractions import Fraction as F
from multiprocessing import Pool
from pathlib import Path

KINDS = ["小节长度", "音", "指法", "演奏记号", "连线", "延音", "装饰音", "力度", "渐变", "文字", "速度", "反复", "几房", "踏板", "八度", "琶音", "延长", "装饰记号"]
STEPS = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
SIMPLE = {1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 15, 16, 20, 24, 28, 30, 32}


def _tidy(v: F) -> F:
    """制谱软件导出七连音时，时值取的是近似值"""
    near = F(round(v * 14), 14)
    return v if v.denominator in SIMPLE or abs(v - near) > F(1, 100) else near


def facts(measures: list[ET.Element]) -> list[dict[str, collections.Counter]]:
    """每个小节里有什么：{种类: {(时刻, …): 个数}}"""
    out = []
    div, wedge = 1, {}
    for k, measure in enumerate(measures):
        now = last = longest = F(0)
        f: dict = collections.defaultdict(collections.Counter)
        out.append(f)
        for e in measure:
            d = F(int(e.findtext("duration") or 0), div)
            if e.tag == "attributes":
                div = int(e.findtext("divisions") or div)
            elif e.tag == "backup":
                now -= d
            elif e.tag == "forward":
                now += d
            elif e.tag == "barline":
                for q in e.findall("repeat"):
                    f["反复"][q.get("direction")] += 1
                for q in e.findall("ending"):
                    f["几房"][(q.get("number").replace(" ", ""), q.get("type") == "start")] += 1
            elif e.tag == "direction":
                at = now + F(int(e.findtext("offset") or 0), div)
                sound = e.find("sound")
                tempo = sound.get("tempo") if sound is not None else None
                words = "".join("".join(w.text or "" for w in e.iter("words")).split())
                if e.find("direction-type/metronome") is not None:
                    f["速度"][round(float(tempo or 0))] += 1
                elif words and not tempo:
                    f["文字"][words] += 1
                for q in e.iter("dynamics"):
                    f["力度"][(at, q[0].tag)] += 1
                for q in e.iter("wedge"):
                    if q.get("type") != "stop":
                        wedge[q.get("number")] = (q.get("type"), k, at)
                    elif q.get("number") in wedge:
                        f["渐变"][wedge.pop(q.get("number"))] += 1
                for q in e.iter("pedal"):
                    f["踏板"][(q.get("type"), at)] += 1
                for q in e.iter("octave-shift"):
                    f["八度"][(q.get("type"), e.findtext("staff") or "1")] += 1
            elif e.tag == "note":
                grace, chord = e.find("grace") is not None, e.find("chord") is not None
                at = last if chord else now
                if not chord:
                    last = now
                    now += 0 if grace else d
                if e.get("print-object") == "no":
                    continue
                at, d = _tidy(at), _tidy(d)
                p = e.find("pitch")
                midi = None if p is None else 12 * (int(p.findtext("octave")) + 1) + STEPS[p.findtext("step")] + int(float(p.findtext("alter") or 0))
                if midi is not None:
                    f["装饰音" if grace else "音"][(at, midi) if grace else (at, midi, d)] += 1
                for q in e.iter("fingering"):
                    f["指法"][(at, midi, grace, q.text)] += 1
                for q in e.iter("articulations"):
                    for a in q:
                        f["演奏记号"][(at, grace, e.findtext("staff") or "1", a.tag)] += 1
                for q in e.iter("tied"):
                    f["延音"][(at, midi, q.get("type"))] += 1
                for q in e.iter("slur"):
                    f["连线"][(at, grace, q.get("type"))] += 1
                for q in e.iter("ornaments"):
                    for a in q:
                        f["装饰记号"][(at, a.tag)] += 1
                if e.find("notations/arpeggiate") is not None:
                    f["琶音"][(at, midi)] += 1
                if e.find("notations/fermata") is not None:
                    f["延长"][at] += 1
            longest = max(longest, now)
        f["小节长度"][_tidy(longest)] += 1
    return out


def answer(pdf: Path) -> list[dict[str, collections.Counter]]:
    plain = pdf.with_suffix(".musicxml")
    data = plain.read_bytes() if plain.exists() else gzip.decompress(plain.with_name(plain.name + ".gz").read_bytes())
    return facts(ET.fromstring(data).find("part").findall("measure"))


def compare(pdf: Path) -> dict:
    """{"小节": (答案, 读出), "种类": {种类: (对, 漏, 多, 例子)}, "提醒": Counter}"""
    from pm_engine import pdf as reader

    result = reader.read(str(pdf))
    measures = [m for p in result["pages"] if p for m in ET.fromstring(p["xml"]).iter("measure")]
    a, b = answer(pdf), facts(measures)
    out: dict = {"小节": (len(a), len(b)), "种类": {}, "提醒": collections.Counter()}
    if len(a) != len(b):
        return out
    for kind in KINDS:
        examples = [(i + 1, list((x[kind] - y[kind]).elements()), list((y[kind] - x[kind]).elements())) for i, (x, y) in enumerate(zip(a, b)) if x[kind] != y[kind]]
        same = sum(sum((x[kind] & y[kind]).values()) for x, y in zip(a, b))
        out["种类"][kind] = (same, sum(len(e[1]) for e in examples), sum(len(e[2]) for e in examples), examples)
    asked = {p["notes"][d["note"]]["id"] for p in result["pages"] if p for d in p["doubts"]}
    for x, y, m in zip(a, b, measures):
        flag = any(n.get("id") in asked for n in m.iter("note"))
        out["提醒"][("错" if x["音"] != y["音"] else "对") + ("，请人看" if flag else "，没提醒")] += 1
    return out


def _try(pdf: Path) -> tuple[Path, dict | str]:
    from pm_engine.vector import NotExact

    try:
        return pdf, compare(pdf)
    except NotExact as e:
        return pdf, f"不能直接读：{e}"
    except Exception as e:  # noqa: BLE001 一份出错不影响别的
        return pdf, f"出错：{type(e).__name__} {e}"


def main() -> None:
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("folder", type=Path)
    args.add_argument("-看", nargs="*", default=[], dest="show", help="列出这些种类里错得最多的谱")
    args = args.parse_args()
    total: dict = {k: [0, 0, 0] for k in KINDS}
    asked: collections.Counter = collections.Counter()
    worst: dict = collections.defaultdict(list)
    with Pool(4) as pool:
        for path, r in pool.imap(_try, sorted(args.folder.glob("*.pdf")), chunksize=2):
            if isinstance(r, str) or not r["种类"]:
                print(path.stem, r if isinstance(r, str) else "小节数不同 %d / %d" % r["小节"])
                continue
            asked += r["提醒"]
            for k, (same, miss, more, examples) in r["种类"].items():
                total[k] = [u + v for u, v in zip(total[k], (same, miss, more))]
                if examples:
                    worst[k].append((miss + more, path.stem, examples))
    for k, (same, miss, more) in total.items():
        print(f"{k}\t对 {same}\t漏 {miss}\t多 {more}\t找全 {100 * same / max(1, same + miss):.1f}%\t找准 {100 * same / max(1, same + more):.1f}%")
    print("小节：", dict(asked))
    for k in args.show:
        for n, name, examples in sorted(worst[k], key=lambda t: -t[0])[:12]:
            print(k, name, n, re.sub(r"Fraction\((\d+), (\d+)\)", r"\1/\2", str(examples[:3]))[:400])


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).parent.parent))
    main()
