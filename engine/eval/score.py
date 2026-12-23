"""评测：识谱结果和标准答案逐音比较。任何识谱办法只要能输出 MusicXML 就能用同一套指标。

    .venv/bin/python eval/score.py truth/czerny599-36.json 图片 [图片…]     跑本引擎再比较
    .venv/bin/python eval/score.py truth/czerny599-36.json 结果.musicxml    直接比较现成结果

标准答案可以是这里的 .json，也可以是 .musicxml。
指标：音符 = 音高和时值都对；指法 = 数字对且落在正确的音上。F1 同时计入漏认和多认。
"""

import json
import sys
import time
import xml.etree.ElementTree as ET
from collections import defaultdict
from dataclasses import dataclass
from difflib import SequenceMatcher
from pathlib import Path


@dataclass(frozen=True)
class Item:
    pitch: str
    beats: float  # 以四分音符为 1
    finger: int | None = None


Staves = dict[tuple[int, int], list[Item]]  # (谱表 0 右手 1 左手, 小节) → 从左到右、同时的从低到高


def from_json(path: Path) -> Staves:
    data, out = json.loads(path.read_text("utf-8")), {}
    for staff, hand in enumerate(("right", "left")):
        for bar, text in enumerate(data[hand]):
            fingers = data[f"{hand}Fingers"][bar].split() if f"{hand}Fingers" in data else []
            beats, items = 1.0, []
            for i, token in enumerate(text.split()):
                pitch, _, length = token.partition("/")
                beats = 4 / int(length) if length else beats
                finger = fingers[i] if i < len(fingers) else "-"
                items.append(Item(pitch, beats, None if finger == "-" else int(finger)))
            out[staff, bar] = items
    return out


def from_xml(root: ET.Element) -> Staves:
    found: dict[tuple[int, int], list] = defaultdict(list)
    base = 0
    for part in root.findall("part"):
        divisions, staves = 1.0, 1
        for bar, measure in enumerate(part.findall("measure")):
            now = last = 0.0
            for e in measure:
                if e.tag == "attributes":
                    divisions = float(e.findtext("divisions") or divisions)
                    staves = max(staves, int(e.findtext("staves") or 1))
                elif e.tag in ("backup", "forward"):
                    now += (-1 if e.tag == "backup" else 1) * float(e.findtext("duration") or 0) / divisions
                elif e.tag == "note":
                    beats = float(e.findtext("duration") or 0) / divisions
                    chord = e.find("chord") is not None
                    onset = last if chord else now
                    if (p := e.find("pitch")) is not None:
                        alter = int(float(p.findtext("alter") or 0))
                        octave = int(p.findtext("octave") or 4)
                        name = (p.findtext("step") or "C") + ("#" * alter if alter > 0 else "b" * -alter) + str(octave)
                        finger = e.findtext("notations/technical/fingering")
                        height = octave * 7 + "CDEFGAB".index(name[0])
                        found[base + int(e.findtext("staff") or 1) - 1, bar].append(
                            (round(onset, 3), height, Item(name, round(beats, 3), int(finger) if finger and finger.isdigit() else None))
                        )
                    if not chord:
                        last = now
                        now += beats if e.find("grace") is None else 0
        base += staves
    return {k: [item for _, _, item in sorted(v, key=lambda t: t[:2])] for k, v in found.items()}


@dataclass
class Tally:
    want: int = 0
    got: int = 0
    hit: int = 0

    @property
    def f1(self) -> float:
        return 2 * self.hit / (self.want + self.got) if self.want + self.got else 1.0

    def __str__(self) -> str:
        return f"{self.hit}/{self.want}（多认 {self.got - self.hit}）F1 {self.f1:.1%}"


def compare(truth: Staves, result: Staves) -> dict[str, Tally]:
    notes, pitches, fingers = Tally(), Tally(), Tally()
    for key in sorted(set(truth) | set(result)):
        want, got = truth.get(key, []), result.get(key, [])
        a, b = [(i.pitch, i.beats) for i in want], [(i.pitch, i.beats) for i in got]
        notes.want, notes.got = notes.want + len(want), notes.got + len(got)
        notes.hit += sum(m.size for m in SequenceMatcher(None, a, b, False).get_matching_blocks())
        blocks = SequenceMatcher(None, [i.pitch for i in want], [i.pitch for i in got], False).get_matching_blocks()
        pitches.want, pitches.got = notes.want, notes.got
        pitches.hit += sum(m.size for m in blocks)
        fingers.want += sum(i.finger is not None for i in want)
        fingers.got += sum(i.finger is not None for i in got)
        for m in blocks:
            for k in range(m.size):
                finger = want[m.a + k].finger
                fingers.hit += finger is not None and finger == got[m.b + k].finger
    return {"音符": notes, "音高": pitches, "指法": fingers}


def load(path: Path) -> Staves:
    return from_json(path) if path.suffix == ".json" else from_xml(ET.parse(path).getroot())


def main() -> None:
    truth, *inputs = (Path(a) for a in sys.argv[1:])
    answers = load(truth)
    for path in inputs:
        seconds = 0.0
        if path.suffix in (".musicxml", ".xml"):
            result = load(path)
        else:
            from pm_engine.recognize import recognize

            start = time.time()
            page = recognize(str(path))
            seconds = time.time() - start
            root = ET.fromstring(page["xml"])
            fingers = {n["id"]: n["finger"] for n in page["notes"] if "finger" in n}
            for note in root.iter("note"):
                if note.get("id") in fingers:
                    technical = ET.SubElement(ET.SubElement(note, "notations"), "technical")
                    ET.SubElement(technical, "fingering").text = str(fingers[note.get("id")])
            result = from_xml(root)
            print(f"{path.stem}: 可疑处 {len(page['doubts'])}", end="  ")
        print(path.name, "  ".join(f"{k} {v}" for k, v in compare(answers, result).items()), f"{seconds:.1f} 秒" if seconds else "")


if __name__ == "__main__":
    main()
