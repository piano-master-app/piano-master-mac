"""列出指法错在哪里：应为 → 得到。用法: why.py 图片…（同名 .musicxml 是标准答案）"""

import contextlib
import io
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from difflib import SequenceMatcher
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from score import from_xml, load  # noqa: E402

from pm_engine.recognize import recognize  # noqa: E402

total: Counter = Counter()
for path in map(Path, sys.argv[1:]):
    with contextlib.redirect_stderr(io.StringIO()):
        page = recognize(str(path))
    root = ET.fromstring(page["xml"])
    fingers = {n["id"]: n["finger"] for n in page["notes"] if "finger" in n}
    for note in root.iter("note"):
        if note.get("id") in fingers:
            ET.SubElement(ET.SubElement(ET.SubElement(note, "notations"), "technical"), "fingering").text = str(fingers[note.get("id")])
    want, got = load(path.with_suffix(".musicxml")), from_xml(root)
    for key in sorted(want):
        a, b = want[key], got.get(key, [])
        for m in SequenceMatcher(None, [i.pitch for i in a], [i.pitch for i in b], False).get_matching_blocks():
            for k in range(m.size):
                x, y = a[m.a + k].finger, b[m.b + k].finger
                if x != y:
                    total[x, y] += 1
                    print(path.stem, "右手" if key[0] == 0 else "左手", f"第 {key[1] + 1} 小节", a[m.a + k].pitch, f"应为 {x or '无'} 得到 {y or '无'}")
print(total.most_common(12))
