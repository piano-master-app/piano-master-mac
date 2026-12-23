"""读整本书，写出每条练习的 MusicXML，并给出供写讲解用的事实清单（调、拍、音域、指法、记号）。"""
import json, sys
from fractions import Fraction as F
from pathlib import Path
from read_pdf import read_book, exercise, STEPS
from write_xml import write, numbers

SOURCE = "依据 IMSLP 856415（Yufan 2023 年制谱，CC0 1.0）"
MARKS = {"Andante": 72, "Andantino": 80, "Moderato": 92, "Allegretto": 100, "Allegro moderato": 108, "Allegro": 120, "Allegro vivace": 132, "Vivace": 132}


def tempo_of(ms):
    """建议速度（每分钟四分音符数）。原书只写了速度用语，数字是按最密的音符折算的，保证初学者跟得上。"""
    word = next((w[2] for m in ms for w in m.words if w[1] == "tempo"), None); base = MARKS.get(word, 96)
    beat = F(3, 2) if ms[0].beats[1] == 8 else F(1)
    dense = sorted(e.length for m in ms for e in m.mine if not e.grace and e.heads); fine = dense[len(dense) // 8]
    q = base * beat if beat > 1 else base  # 复拍子的速度用语说的是附点四分音符
    if beat > 1: q = q * F(3, 4)
    return int(min(q, 60 * (6 if word and "Allegro" in word or word == "Vivace" else 4.6) * fine)) // 2 * 2


if __name__ == "__main__":
    pages, found = read_book(sys.argv[1]); out = Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True); facts = {}
    for k in sorted(found):
        report = []; ms = exercise(k, found[k], report); t = tempo_of(ms); xml, bad = write(k, ms, f"车尔尼 599 第 {k} 条", "车尔尼 Carl Czerny", t, SOURCE)
        if bad: print(k, "小节号与原谱不符", bad)
        if report: print("\n".join(report))
        (out / f"{k:03d}.musicxml").write_text(xml, encoding="utf-8"); nums, extra, _ = numbers(ms)
        facts[k] = dict(page=found[k][0]["pageno"], bars=len(ms), beats=ms[0].beats, fifths=ms[0].fifths, tempo=t, words=[(nums[i], w[1], w[2]) for i, m in enumerate(ms) for w in m.words if w[1] in ("tempo", "word", "dynamic")],
                        notes=sum(len(e.heads) for m in ms for e in m.mine), implicit=[nums[i] for i in sorted(extra)], systems=[(r['pageno'], round(r['staves'][0].top), round(r['staves'][1].bottom)) for r in found[k]])
    (out / "facts.json").write_text(json.dumps(facts, ensure_ascii=False, indent=0), encoding="utf-8")
    print(len(facts), "条，音符", sum(f["notes"] for f in facts.values()))
    print({k: f["tempo"] for k, f in facts.items()})
