"""对 synth/make.py 生成的一批题目评测本引擎，汇总成绩。用法: run_synth.py 目录 [起 止]"""

import contextlib
import io
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from score import Tally, compare, from_xml, load  # noqa: E402

from pm_engine.recognize import recognize  # noqa: E402


def main() -> None:
    pages = sorted(Path(sys.argv[1]).glob("*.jpg"))
    if len(sys.argv) > 3:
        pages = pages[int(sys.argv[2]) : int(sys.argv[3])]
    total: dict[str, Tally] = {}
    for path in pages:
        with contextlib.redirect_stderr(io.StringIO()):
            try:
                page = recognize(str(path))
            except Exception as e:  # noqa: BLE001
                print(path.stem, "失败", type(e).__name__, e, flush=True)
                page = {"xml": "<score-partwise/>", "notes": [], "doubts": []}
        root = ET.fromstring(page["xml"])
        fingers = {n["id"]: n["finger"] for n in page["notes"] if "finger" in n}
        for note in root.iter("note"):
            if note.get("id") in fingers:
                technical = ET.SubElement(ET.SubElement(note, "notations"), "technical")
                ET.SubElement(technical, "fingering").text = str(fingers[note.get("id")])
        result = compare(load(path.with_suffix(".musicxml")), from_xml(root))
        print(path.stem, "  ".join(f"{k} {v}" for k, v in result.items()), flush=True)
        for k, v in result.items():
            t = total.setdefault(k, Tally())
            t.want, t.got, t.hit = t.want + v.want, t.got + v.got, t.hit + v.hit
    print("SUM", "  ".join(f"{k} {v.want} {v.got} {v.hit}" for k, v in total.items()))


if __name__ == "__main__":
    main()
