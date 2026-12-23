"""一页照片 → MusicXML，加上每个音在照片上的位置、指法和可疑处。"""

import contextlib
import os
import re
import sys
import tempfile
import xml.etree.ElementTree as ET
from collections.abc import Callable
from dataclasses import dataclass

import cv2
import numpy as np

from pm_engine import fingering
from pm_engine.clean import clean
from pm_engine.fingering import Head, StaffLine

STEPS = "CDEFGAB"
CLEF_BASE = {("G", 2): ("E", 4), ("F", 4): ("G", 2), ("C", 3): ("F", 3), ("C", 4): ("D", 3)}  # 第一线上的音
Progress = Callable[[str, float], None]


class NotAScore(Exception):
    """图上没有找到五线谱。"""


@dataclass
class ScoreNote:
    element: ET.Element
    measure: int
    onset: float
    beats: float
    staff: int  # 1 上，2 下
    step: int | None  # 谱表上的位置，见 Head.step
    x: float | None
    y: float | None
    head: Head | None = None


GOOD = 0.97  # 达到这个吻合度就不再重读


def _homr(image_path: str, gray: np.ndarray, progress: Progress) -> tuple[ET.Element, list[StaffLine], list]:
    """跑 homr。返回曲谱、谱表（带符头）和找到的指法数字，坐标都是输入图的。"""
    from homr import main as homr  # 载入要一两秒，用到时再载入
    from homr.music_xml_generator import XmlGeneratorArguments, generate_xml
    from homr.staff_parsing import parse_staffs
    from homr.system_repair import repair_systems
    from homr.transformer.configs import Config
    from homr.transformer.vocabulary import EncodedSymbol

    config = homr.ProcessingConfig(False, False, False, False, -1, False, False, False, False)
    progress("staffs", 0.1)
    try:
        single = homr.detect_single_staffs(image_path, config)
    except homr.NoStaffDetectedError as e:
        raise NotAScore(str(e)) from e
    systems = repair_systems(single.debug, homr.group_staffs(single.predictions, single.staffs))

    staffs = []
    for s, system in enumerate(systems):
        for staff in system.staffs:
            halves = staff.split() if staff.is_grandstaff else None
            for k, half in enumerate(halves or (staff,)):
                tops = np.array([single.to_input_image((p.x, p.y[0])) for p in half.grid])
                bottoms = np.array([single.to_input_image((p.x, p.y[-1])) for p in half.grid])
                line = StaffLine(tops[:, 0], tops[:, 1], bottoms[:, 1], upper=k == 0, system=s)
                for note in half.get_notes():
                    # 不用 half.get_at：它的容差比网格间距还小，会漏掉近三成符头
                    point = min(half.grid, key=lambda p: abs(p.x - note.center[0]))
                    x, y = single.to_input_image(note.center)
                    line.heads.append(Head(x, y, point.find_position_in_unit_sizes(note.box), ink=_darkness(gray, x, y, line.unit)))
                staffs.append(line)

    transformer = Config()
    transformer.use_gpu_inference = False  # 默认会去找显卡版模型，Mac 上用不了
    page = single.predictions.preprocessed

    def read(image: np.ndarray, system: int = -1) -> list[list[EncodedSymbol]]:
        return parse_staffs(single.debug, systems, image, transformer, selected_staff=system, page_to_input_image=single.to_input_image)

    def xml(symbols: list[list[EncodedSymbol]]) -> ET.Element:
        return generate_xml(XmlGeneratorArguments(), symbols, "")

    progress("notes", 0.5)
    blobs = fingering.Blobs.of(gray)
    digits = fingering.locate(blobs, staffs)
    symbols = read(page)
    rows = _split_rows(symbols, len(systems))
    if rows is not None:
        beats = _usual_length(xml(symbols))
        variants = _variants(page, blobs, digits, staffs, single.to_input_image)
        for k, row in enumerate(rows):
            best = _agreement(xml([row]), staffs, k, beats)
            for n, variant in enumerate(variants):
                if best >= GOOD:
                    break
                progress("notes", 0.5 + 0.4 * (k + n / len(variants)) / len(rows))
                again = _split_rows(read(variant(), k), 1)
                if again is None:
                    continue
                score = _agreement(xml([again[0]]), staffs, k, beats)
                if score > best:
                    best, rows[k] = score, again[0]
        symbols = [[symbol for row in rows for symbol in row]]
    progress("details", 0.9)
    return xml(symbols), staffs, digits


def _variants(page: np.ndarray, blobs: fingering.Blobs, digits: list, staffs: list[StaffLine], to_input: Callable) -> list[Callable[[], np.ndarray]]:
    """重读时用的图。读音模型常把指法数字当成三连音或高八度记号，所以先试擦掉数字和文字的版本；再试改变明暗的。"""
    (x0, y0), (x1, y1) = to_input((0.0, 0.0)), to_input((100.0, 100.0))
    kx, ky = (x1 - x0) / 100, (y1 - y0) / 100  # 输入图 = 页面图 × k + 起点

    def erase(boxes: list[tuple[float, float, float, float]]) -> np.ndarray:
        out = page.copy()
        white = int(np.percentile(page, 95))
        for x, y, w, h in boxes:
            a, b = (int((x - 1 - x0) / kx), int((y - 1 - y0) / ky)), (int((x + w + 1 - x0) / kx) + 1, int((y + h + 1 - y0) / ky) + 1)
            out[max(a[1], 0) : max(b[1], 0), max(a[0], 0) : max(b[0], 0)] = white
        return out

    def stretch(image: np.ndarray, k: float) -> np.ndarray:
        return np.clip((image.astype(np.float32) - 255) * k + 255, 0, 255).astype(np.uint8)

    numbers = [(d.x - d.w / 2, d.y - d.h / 2, d.w, d.h) for _, found in digits for d in found]
    text = [tuple(float(v) for v in blobs.boxes[i]) for i in fingering.words(blobs, staffs)]
    return [
        lambda: erase(numbers),
        lambda: erase(numbers + text),
        lambda: cv2.GaussianBlur(erase(numbers + text), (0, 0), 0.9),
        lambda: stretch(erase(numbers + text), 1.6),
        lambda: stretch(page, 0.7),
        lambda: cv2.erode(page, np.ones((2, 2), np.uint8)),
    ]


def _darkness(gray: np.ndarray, x: float, y: float, unit: float) -> float:
    """符头所在的小块平均有多黑：实心约 0.9，空心约 0.5，只有一条谱线时低于 0.3。"""
    a, b = max(1, round(0.5 * unit)), max(1, round(0.4 * unit))
    patch = gray[max(int(y) - b, 0) : int(y) + b + 1, max(int(x) - a, 0) : int(x) + a + 1]
    return 1 - float(patch.mean()) / 255 if patch.size else 0.0


def _split_rows(symbols: list, count: int) -> list[list] | None:
    """按行拆开。只处理钢琴大谱表（一个声部组）；行数对不上时返回 None，不做重读。"""
    if len(symbols) != 1:
        return None
    rows: list[list] = [[]]
    for symbol in symbols[0]:
        rows[-1].append(symbol)
        if symbol.rhythm == "newline":
            rows.append([])
    rows = [r for r in rows if r]
    return rows if len(rows) == count else None


def _lengths(notes: list[ScoreNote]) -> dict[int, dict[int, float]]:
    """小节 → 谱表 → 实际长度。"""
    out: dict[int, dict[int, float]] = {}
    for n in notes:
        side = out.setdefault(n.measure, {})
        side[n.staff] = max(side.get(n.staff, 0.0), n.onset + n.beats)
    return out


def _usual_length(root: ET.Element) -> float | None:
    """这一页大多数小节的长度。"""
    values = [round(v, 3) for sides in _lengths(_notes(root)).values() for v in sides.values()]
    return max(set(values), key=values.count) if values else None


def _agreement(root: ET.Element, staffs: list[StaffLine], system: int, beats: float | None) -> float:
    """一行的读音和图上符头的吻合度，1 为完全一致；两只手长度不等、或和别的小节长度不同要扣分。"""
    mine = [StaffLine(s.xs, s.tops, s.bottoms, s.upper, s.system, [Head(h.x, h.y, h.step, ink=h.ink) for h in s.heads]) for s in staffs if s.system == system]
    notes = _notes(root)
    _match(notes, mine)
    pitched = [n for n in notes if n.step is not None]
    heads = sum(1 for s in mine for h in s.heads if h.ink > 0.35)
    if not pitched or not heads:
        return 0.0
    same = sum(1 for n in pitched if n.head is not None and abs(n.head.step - (n.step or 0)) <= 1)
    exact = sum(1 for n in pitched if n.head is not None and n.head.step == n.step)
    lengths = _lengths(notes)
    odd = sum(1 for sides in lengths.values() if len({round(v, 2) for v in sides.values()}) > 1 or (beats is not None and any(abs(v - beats) > 0.01 for v in sides.values())))
    # 入门曲子里很少用高低八度记号，多半是误读：先扣一点分去重读，每次都读到的话仍会保留
    shifted = 0.05 if root.find(".//octave-shift") is not None else 0
    return (0.7 * same + 0.3 * exact) / max(len(pitched), heads) - 0.5 * odd / max(len(lengths), 1) - shifted


def _notes(root: ET.Element) -> list[ScoreNote]:
    out = []
    for part in root.findall("part"):
        divisions, clefs, octave = 1.0, {1: ("G", 2), 2: ("F", 4)}, {1: 0, 2: 0}
        for index, measure in enumerate(part.findall("measure")):
            now = last = 0.0
            for e in measure:
                if e.tag == "attributes":
                    divisions = float(e.findtext("divisions") or divisions)
                    for clef in e.findall("clef"):
                        clefs[int(clef.get("number") or 1)] = (clef.findtext("sign") or "G", int(clef.findtext("line") or 2))
                elif e.tag in ("backup", "forward"):
                    now += (-1 if e.tag == "backup" else 1) * float(e.findtext("duration") or 0) / divisions
                elif e.tag == "direction" and (shift := e.find("direction-type/octave-shift")) is not None:
                    # 实际音比记谱高八度时 type 是 down（记谱往下写）
                    octave[int(e.findtext("staff") or 1)] = {"down": -7, "up": 7}.get(shift.get("type") or "", 0)
                elif e.tag == "note":
                    chord = e.find("chord") is not None
                    onset = last if chord else now
                    staff = int(e.findtext("staff") or 1)
                    step = x = y = None
                    if (pitch := e.find("pitch")) is not None:
                        base = CLEF_BASE.get(clefs.get(staff, ("G", 2)), ("E", 4))
                        step = _diatonic(pitch.findtext("step"), int(pitch.findtext("octave") or 4)) - _diatonic(*base) + 1 + octave.get(staff, 0)
                    for child in list(e):
                        if child.tag is ET.Comment:
                            if m := re.search(r"imgpos:\s*(-?[\d.]+),\s*(-?[\d.]+)", child.text or ""):
                                x, y = float(m[1]), float(m[2])
                            e.remove(child)
                    beats = 0.0 if e.find("grace") is not None else float(e.findtext("duration") or 0) / divisions
                    out.append(ScoreNote(e, index, onset, beats, staff, step, x, y))
                    if not chord:
                        last = now
                        now += beats
    return out


def _diatonic(step: str | None, octave: int) -> int:
    return octave * 7 + STEPS.index(step or "C")


def _match(notes: list[ScoreNote], staffs: list[StaffLine]) -> None:
    """把识别出的音和图上实际的符头对上。

    homr 给的位置是估计值，常偏出一个音；这里按“列”（同时弹的音）做从左到右的对齐，
    音高位置要一致，横向距离作参考。
    """
    index = {id(n): i for i, n in enumerate(notes)}
    systems = sorted({s.system for s in staffs})
    centers = {k: np.mean([(s.tops.mean() + s.bottoms.mean()) / 2 for s in staffs if s.system == k]) for k in systems}
    groups: dict[tuple[int, int], list[ScoreNote]] = {}
    # 每个小节属于哪一行：看这个小节里所有音的平均高度
    row_of: dict[int, int] = {}
    for measure in {n.measure for n in notes}:
        ys = [n.y for n in notes if n.measure == measure and n.y is not None]
        if ys:
            row_of[measure] = min(systems, key=lambda k: abs(centers[k] - float(np.mean(ys))))
    for n in notes:
        if n.step is not None and n.measure in row_of:
            groups.setdefault((row_of[n.measure], n.staff), []).append(n)
    for (system, number), members in groups.items():
        rows = [s for s in staffs if s.system == system]
        if number > len(rows):
            continue
        staff = rows[number - 1]
        columns = staff.columns()
        moments: dict[tuple[int, float], list[ScoreNote]] = {}
        for n in members:
            moments.setdefault((n.measure, n.onset), []).append(n)
        left = [moments[k] for k in sorted(moments)]
        unit = staff.unit
        score = np.zeros((len(left) + 1, len(columns) + 1))
        gain = np.zeros((len(left), len(columns)))
        for i, a in enumerate(left):
            xs = [n.x for n in a if n.x is not None]
            for j, b in enumerate(columns):
                steps = [h.step for h in b]
                same = sum(1 for n in a if n.step in steps)
                close = sum(1 for n in a if n.step not in steps and any(abs(n.step - s) == 1 for s in steps))
                dx = abs(float(np.mean(xs)) - b[0].x) / unit if xs else 3.0
                gain[i, j] = (3 * same + close) / max(len(a), len(b)) - 0.35 * dx + 0.8
        for i in range(1, len(left) + 1):
            for j in range(1, len(columns) + 1):
                score[i, j] = max(score[i - 1, j], score[i, j - 1], score[i - 1, j - 1] + gain[i - 1, j - 1])
        i, j = len(left), len(columns)
        while i and j:
            if gain[i - 1, j - 1] > 0 and np.isclose(score[i, j], score[i - 1, j - 1] + gain[i - 1, j - 1]):
                free = list(columns[j - 1])
                for n in sorted(left[i - 1], key=lambda n: -(n.step or 0)):
                    if free:
                        head = min(free, key=lambda h: abs(h.step - (n.step or 0)))
                        if abs(head.step - (n.step or 0)) <= 2:
                            free.remove(head)
                            n.head, head.note = head, index[id(n)]
                i, j = i - 1, j - 1
            elif score[i - 1, j] >= score[i, j - 1]:
                i -= 1
            else:
                j -= 1


def _doubts(notes: list[ScoreNote], staffs: list[StaffLine], width: int, height: int) -> list[dict]:
    """值得人工看一眼的地方：图上有符头但没识别成音，或识别出的音在图上找不到符头。

    宁可少报：清单太长，人就不会认真看了。
    """
    out = []
    owner = {id(h): s for s in staffs for h in s.heads}
    matched = [h.ink for s in staffs for h in s.heads if h.note is not None]
    # 空心符头比实心的浅，所以取较低的分位；比它还浅的多半是谱线或污迹
    faint = float(np.percentile(matched, 5)) * 0.85 if matched else 0.4
    for i, n in enumerate(notes):
        if n.step is None:
            continue
        if n.head is None:
            out.append({"kind": "noHead", "note": i})
        elif abs(owner[id(n.head)].exact_step(n.head) - n.step) > 0.8:
            out.append({"kind": "pitch", "note": i})
    for staff in staffs:
        known = [h for h in staff.heads if h.note is not None]
        for h in staff.heads:
            if h.note is not None or h.ink < faint or not known:
                continue
            # 谱号、小节线外面的不算；和已识别的音几乎重合的是同一个符头被数了两次
            if not min(k.x for k in known) - 2 * staff.unit < h.x < max(k.x for k in known) + 6 * staff.unit:
                continue
            if any(abs(k.x - h.x) < 0.9 * staff.unit and abs(k.y - h.y) < 0.45 * staff.unit for k in known):
                continue
            out.append({"kind": "missed", "x": round(h.x / width, 4), "y": round(h.y / height, 4)})
    return out


def recognize(image_path: str, progress: Progress = lambda stage, value: None) -> dict:
    image = cv2.imread(image_path)
    if image is None:
        raise ValueError("读不了这张图片")
    progress("clean", 0.02)
    gray = clean(image)
    height, width = gray.shape
    with tempfile.TemporaryDirectory(prefix="pm-engine-") as folder:
        path = os.path.join(folder, "page.png")
        cv2.imwrite(path, gray)
        # homr 往标准输出写了不少内容，而标准输出是和桌面端通信用的
        with contextlib.redirect_stdout(sys.stderr):
            root, staffs, digits = _homr(path, gray, progress)
    notes = _notes(root)
    _match(notes, staffs)
    fingers = dict(fingering.assign(digits))
    listed = []
    for i, n in enumerate(notes):
        x, y = (n.head.x, n.head.y) if n.head else (n.x, n.y)
        n.element.set("id", f"n{i}")
        entry: dict = {"id": f"n{i}"}
        if x is not None and y is not None:
            entry["at"] = [round(min(max(x / width, 0), 1), 4), round(min(max(y / height, 0), 1), 4)]
        if i in fingers:
            entry["finger"] = fingers[i].value
            entry["sure"] = round(fingers[i].confidence, 2)
        listed.append(entry)
    progress("done", 1.0)
    return {
        "xml": ET.tostring(root, encoding="unicode"),
        "notes": listed,
        "doubts": _doubts(notes, staffs, width, height),
        "staffs": [
            {"system": s.system, "upper": s.upper, "left": round(float(s.xs.min()) / width, 4), "right": round(float(s.xs.max()) / width, 4),
             "top": round(float(s.tops.min()) / height, 4), "bottom": round(float(s.bottoms.max()) / height, 4)}
            for s in staffs
        ],
    }
