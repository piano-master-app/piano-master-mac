import os
import subprocess
import sys
import json
from pathlib import Path

import cv2
import numpy as np
import pytest

from pm_engine.clean import clean
from pm_engine.digits import classify, normalize
from pm_engine.fingering import Digit, Head, StaffLine, _stack_cost, _stacks, assign, locate, Blobs


def digit(value: int, x: float, y: float) -> Digit:
    return Digit(value, x, y, 10, 16, 1.0)


def staff(upper: bool, top: float) -> StaffLine:
    xs = np.array([0.0, 600.0])
    return StaffLine(xs, np.array([top, top]), np.array([top + 48, top + 48]), upper, 0)


def test_stacks_group_only_aligned_digits():
    stacks = _stacks([digit(5, 100, 60), digit(3, 101, 40), digit(1, 100, 20), digit(2, 160, 60), digit(4, 100, 120)])
    assert sorted([d.value for d in s] for s in stacks) == [[1, 3, 5], [2], [4]]


def test_whole_stack_goes_to_the_chord_below():
    """叠放的数字最上面一个离右手更近，也要跟着整叠配给左手的和弦。"""
    right, left = staff(True, 50), staff(False, 190)
    right.heads = [Head(100, 90, 3, 0)]
    left.heads = [Head(100, y, 0, i + 1) for i, y in enumerate((200, 212, 224))]
    stack = [digit(1, 100, 125), digit(3, 100, 147), digit(5, 100, 169)]
    assert _stack_cost(stack, left, left.heads) < (_stack_cost(stack, right, right.heads) or 99)


def test_clean_removes_faint_ink_keeps_thin_lines():
    page = np.full((400, 700), 235, np.uint8)
    for y in range(100, 149, 12):
        cv2.line(page, (30, y), (670, y), 60, 1)
        cv2.line(page, (30, y + 200), (670, y + 200), 205, 1)  # 透过来的谱线
    for x in range(80, 640, 60):
        cv2.circle(page, (x, 124), 6, 40, -1)
        cv2.circle(page, (x + 20, 324), 6, 195, -1)
    page = cv2.GaussianBlur(page, (0, 0), 0.8)
    out = clean(page)
    assert out[112, 50:650].mean() < 190, "正面的谱线要留下"
    assert out[290:360].min() > 200, "透过来的谱子要去掉"


def test_digits_drawn_with_an_unseen_font():
    # OpenCV 自带的线条字体没有参加训练；只要求大多数认对，且不会把圆点当数字
    right = 0
    for value in range(1, 6):
        a = np.zeros((60, 50), np.uint8)
        cv2.putText(a, str(value), (8, 48), cv2.FONT_HERSHEY_DUPLEX, 1.5, 255, 4, cv2.LINE_AA)
        ys, xs = np.where(a > 100)
        p = classify([normalize(a[ys.min() : ys.max() + 1, xs.min() : xs.max() + 1].astype(np.float32) / 255)])[0]
        right += int(p.argmax()) == value
    assert right >= 4
    dot = cv2.circle(np.zeros((30, 30), np.uint8), (15, 15), 14, 255, -1).astype(np.float32) / 255
    assert classify([normalize(dot)])[0].argmax() == 0


def test_assign_without_staffs():
    assert assign(locate(Blobs.of(np.full((50, 50), 255, np.uint8)), [])) == []


@pytest.mark.skipif(not (Path(__file__).parent.parent / "models").exists(), reason="没有模型文件")
def test_worker_reads_a_page(tmp_path):
    """整条流程：生成一页题，交给常驻进程，比较音符。"""
    root = Path(__file__).parent.parent
    subprocess.run([sys.executable, str(root / "synth/make.py"), str(tmp_path), "--count", "1", "--seed", "5"], check=True)
    blank = tmp_path / "blank.png"
    cv2.imwrite(str(blank), np.full((400, 600, 3), 240, np.uint8))
    requests = "".join(json.dumps({"id": i, "image": str(p)}) + "\n" for i, p in enumerate((blank, tmp_path / "0000.jpg")))
    done = subprocess.run([sys.executable, "-m", "pm_engine.worker"], input=requests, capture_output=True, text=True, timeout=120, env={**os.environ, "PYTHONPATH": str(root)})
    messages = [json.loads(line) for line in done.stdout.splitlines()]
    assert messages[0] == {"event": "ready"}
    ends = {m.get("id"): m for m in messages if m["event"] in ("result", "error")}
    assert ends[0]["code"] == "notAScore", "白纸要说明没找到五线谱，不能让进程退出"
    import xml.etree.ElementTree as ET

    sys.path.insert(0, str(root / "eval"))
    from score import compare, from_xml, load

    result = compare(load(tmp_path / "0000.musicxml"), from_xml(ET.fromstring(ends[1]["result"]["xml"])))
    assert result["音符"].f1 > 0.97
