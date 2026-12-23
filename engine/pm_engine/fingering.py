"""在去透字后的图上找指法数字，并配到音符上。坐标都是输入图的像素。"""

from dataclasses import dataclass, field

import cv2
import numpy as np

from pm_engine.digits import classify, normalize

SURE = 0.8  # 分类器至少要有的把握
LIKELY = 0.25  # 大小和本页其他指法一致、又对准音符时，放宽到这里
SURE_WINDOW = 0.95  # 从连线里逐格查找时要求更高


@dataclass
class Head:
    """一个符头。step 是谱表上的位置：下加一间为 0，第一线为 1，每上一级加 1。"""

    x: float
    y: float
    step: int
    note: int | None = None  # 对应曲谱里的第几个音
    ink: float = 1.0  # 符头范围内有多黑


@dataclass
class StaffLine:
    """一行谱表。upper 表示它是大谱表里的上面一行（右手）。"""

    xs: np.ndarray
    tops: np.ndarray
    bottoms: np.ndarray
    upper: bool
    system: int
    heads: list[Head] = field(default_factory=list)

    def top(self, x: float) -> float:
        return float(np.interp(x, self.xs, self.tops))

    def bottom(self, x: float) -> float:
        return float(np.interp(x, self.xs, self.bottoms))

    @property
    def unit(self) -> float:
        return float(np.median(self.bottoms - self.tops)) / 4

    def exact_step(self, head: Head) -> float:
        """不取整的谱表位置，用来判断读音和符头到底差多少。"""
        top, bottom = self.top(head.x), self.bottom(head.x)
        return 1 + 8 * (bottom - head.y) / (bottom - top)

    def columns(self) -> list[list[Head]]:
        """同时弹的音归为一列，从左到右。"""
        out: list[list[Head]] = []
        for head in sorted(self.heads, key=lambda h: h.x):
            if out and head.x - np.mean([h.x for h in out[-1]]) < 0.8 * self.unit:
                out[-1].append(head)
            else:
                out.append([head])
        return out


@dataclass
class Digit:
    value: int
    x: float
    y: float
    w: float
    h: float
    confidence: float


def _in_word(i: int, boxes: np.ndarray, unit: float) -> bool:
    """左右紧挨着差不多高的墨块，说明是单词或数字串里的一个字。"""
    x, y, w, h = boxes[i]
    gap = np.maximum(boxes[:, 0] - (x + w), x - (boxes[:, 0] + boxes[:, 2]))
    overlap = np.minimum(y + h, boxes[:, 1] + boxes[:, 3]) - np.maximum(y, boxes[:, 1])
    near = (gap < 0.55 * unit) & (gap > -0.3 * w) & (overlap > 0.5 * np.minimum(h, boxes[:, 3]))
    near &= (boxes[:, 3] > 0.55 * h) & (boxes[:, 3] < 1.9 * h) & (boxes[:, 2] < 2.2 * unit)
    near[i] = False
    return bool(near.any())


def _stacks(digits: list[Digit]) -> list[list[Digit]]:
    """上下紧挨着、左右对齐的数字是同一个和弦的指法，合成一叠，从上到下。"""
    out: list[list[Digit]] = []
    for d in sorted(digits, key=lambda d: d.y):
        for stack in out:
            last = stack[-1]
            if abs(d.x - last.x) < 0.5 * max(d.w, last.w, 0.6 * d.h) and 0.6 * d.h < d.y - last.y < 1.9 * d.h:
                stack.append(d)
                break
        else:
            out.append([d])
    return out


def _stack_cost(stack: list[Digit], staff: StaffLine, column: list[Head]) -> float | None:
    """整叠到这一列音的距离，以最靠近音符的那个数字为准；数字比音多说明很可能不是它的。"""
    middle = (min(h.y for h in column) + max(h.y for h in column)) / 2
    near = stack[-1] if stack[-1].y < middle else stack[0]
    if (near is stack[0]) and stack[0].y < middle < stack[-1].y:
        return None  # 横跨音符两侧，不会是一叠
    cost = _cost(near, staff, column)
    return None if cost is None else cost + 3.0 * max(len(stack) - len(column), 0) + 0.8 * max(len(column) - len(stack), 0) * (len(stack) > 1)


@dataclass
class Blobs:
    """图上的墨块。boxes 为 (x, y, 宽, 高)，labels 里第 i 块的编号是 i + 1。"""

    ink: np.ndarray
    labels: np.ndarray
    boxes: np.ndarray

    @classmethod
    def of(cls, gray: np.ndarray) -> "Blobs":
        _, labels, stats, _ = cv2.connectedComponentsWithStats((gray < 175).astype(np.uint8), connectivity=8)
        return cls(1 - gray.astype(np.float32) / 255, labels, stats[1:, :4].astype(np.float32))

    def only(self, i: int, x0: int, y0: int, x1: int, y1: int) -> np.ndarray:
        """一块区域里只属于第 i 块的墨。"""
        return np.where(self.labels[y0:y1, x0:x1] == i + 1, self.ink[y0:y1, x0:x1], 0)


def find_digits(blobs: Blobs, unit: float) -> list[Digit]:
    """把单独成块、大小合适的墨迹逐个分类。把握不够的也返回，由 assign 结合位置决定取舍。"""
    boxes = blobs.boxes
    if not len(boxes):
        return []
    h, w = boxes[:, 3], boxes[:, 2]
    fits = np.where((h >= 0.75 * unit) & (h <= 2.0 * unit) & (w >= 0.28 * unit) & (w <= 1.5 * unit))[0]
    crops = []
    for i in fits:
        x, y, bw, bh = (int(v) for v in boxes[i])
        crops.append(normalize(blobs.only(int(i), x, y, x + bw, y + bh)))
    out = []
    for i, p in zip(fits, classify(crops), strict=True):
        value = int(p[1:].argmax()) + 1
        if p[value] >= LIKELY and not _in_word(int(i), boxes, unit):
            x, y, bw, bh = (float(v) for v in boxes[i])
            out.append(Digit(value, x + bw / 2, y + bh / 2, bw, bh, float(p[value])))
    return out


def _cost(digit: Digit, staff: StaffLine, column: list[Head]) -> float | None:
    """数字离这一列音有多远，单位是谱线间距；不可能属于它时返回 None。"""
    unit = staff.unit
    dx = abs(digit.x - np.mean([h.x for h in column])) / unit
    if dx > 1.25:
        return None
    top = min(min(h.y for h in column) - 0.5 * unit, staff.top(digit.x))
    bottom = max(max(h.y for h in column) + 0.5 * unit, staff.bottom(digit.x))
    above = digit.y < (min(h.y for h in column) + max(h.y for h in column)) / 2
    head_gap = (min(h.y for h in column) - digit.y if above else digit.y - max(h.y for h in column)) / unit
    gap = max(top - digit.y, digit.y - bottom, 0) / unit
    if head_gap < 0.7 or gap > 6.5:
        return None
    # 右手指法习惯写在上面，左手两种都常见
    return dx * 1.5 + gap * 0.6 + head_gap * 0.25 + (1.5 if staff.upper and not above else 0)


def _slurs(blobs: Blobs, staffs: list[StaffLine], unit: float) -> list[int]:
    """可能粘着数字的墨块：比一个数字大，又没有碰到任何符头，主要是连线。

    符干、符杠、谱线总和符头连成一块，因此不会被当成数字去试。
    """
    taken = {int(blobs.labels[min(max(int(h.y), 0), blobs.labels.shape[0] - 1), min(max(int(h.x), 0), blobs.labels.shape[1] - 1)]) - 1 for s in staffs for h in s.heads}
    b = blobs.boxes
    big = np.where((b[:, 2] > 1.5 * unit) & (b[:, 2] < 40 * unit) & (b[:, 3] > 0.9 * unit) & (b[:, 3] < 7 * unit))[0]
    return [int(i) for i in big if int(i) not in taken]


def _stuck(blobs: Blobs, slurs: list[int], staff: StaffLine, column: list[Head], size: tuple[float, float]) -> Digit | None:
    """数字和连线粘在一起时分不出单独的墨块：沿着这条连线，在音符上方一格一格地试。"""
    unit, (w, h) = staff.unit, size
    x = float(np.mean([c.x for c in column]))
    low = min(c.y for c in column) - 0.6 * unit - h / 2
    spots, crops = [], []
    for i in slurs:
        bx, by, bw, bh = blobs.boxes[i]
        if not bx - 0.3 * unit <= x <= bx + bw + 0.3 * unit:
            continue
        for y in np.arange(max(by + h / 2 - 1, low - 5 * unit), min(by + bh - h / 2 + 1, low) + 0.1, max(1.0, h / 9)):
            for dx in np.arange(-0.6 * unit, 0.61 * unit, max(1.0, w / 6)):
                for k in (0.55, 0.8, 1.0):  # “1”比其他数字窄
                    x0, x1 = int(x + dx - w * k / 2), int(x + dx + w * k / 2) + 1
                    y0, y1 = int(y - h / 2), int(y + h / 2) + 1
                    if x0 < 0 or y0 < 0 or x1 > blobs.ink.shape[1] or y1 > blobs.ink.shape[0]:
                        continue
                    crop = blobs.only(i, x0, y0, x1, y1)
                    if crop.mean() >= 0.2 and crop[0].max() > 0.4 and crop[-1].max() > 0.4:
                        spots.append((x + dx, y, x1 - x0, y1 - y0))
                        crops.append(normalize(crop))
    if not crops:
        return None
    p = classify(crops)
    values, votes = p.argmax(1), np.where(p.argmax(1) > 0, p.max(1), 0)
    best = int(votes.argmax())
    # 相邻的几格都认成同一个数才算
    if votes[best] < SURE_WINDOW or ((values == values[best]) & (votes > 0.9)).sum() < 4:
        return None
    return Digit(int(values[best]), *spots[best], float(votes[best]) * 0.8)


def locate(blobs: Blobs, staffs: list[StaffLine]) -> list[tuple[list[Head], list[Digit]]]:
    """找出每一列音旁边的指法数字。只看图，不需要先认出音符。"""
    if not staffs:
        return []
    unit = float(np.median([s.unit for s in staffs]))
    digits = find_digits(blobs, unit)
    columns = [(s, c) for s in staffs for c in s.columns()]
    sure = [d for d in digits if d.confidence >= SURE and any(_cost(d, s, c) is not None for s, c in columns)]
    if not sure:
        return []
    # 同一页的指法字号相同；大小合适、正对着某个音的，把握低一些也接受
    height = float(np.median([d.h for d in sure]))

    def fits(d: Digit) -> bool:
        return abs(d.h / height - 1) < 0.16 and any(
            abs(d.x - np.mean([h.x for h in c])) < 0.6 * unit and _cost(d, s, c) is not None for s, c in columns
        )

    digits = [d for d in digits if (d.confidence >= SURE and 0.7 < d.h / height < 1.4) or fits(d)]
    chosen: dict[int, list[Digit]] = {}
    for stack in _stacks(digits):
        costs = [(cost, i) for i, (s, c) in enumerate(columns) if (cost := _stack_cost(stack, s, c)) is not None]
        if costs:
            chosen.setdefault(min(costs)[1], []).extend(stack)
    if len(chosen) >= 3:
        size = (float(np.median([d.w for ds in chosen.values() for d in ds])), float(np.median([d.h for ds in chosen.values() for d in ds])))
        slurs = _slurs(blobs, staffs, unit)
        for i, (staff, column) in enumerate(columns):
            if i not in chosen and (found := _stuck(blobs, slurs, staff, column, size)):
                chosen[i] = [found]
    return [(columns[i][1], sorted(found, key=lambda d: d.y)) for i, found in chosen.items()]


def words(blobs: Blobs, staffs: list[StaffLine]) -> list[int]:
    """谱表以外的文字（曲名、速度、表情术语）所在的墨块。"""
    if not staffs:
        return []
    unit = float(np.median([s.unit for s in staffs]))
    out = []
    for i, (x, y, w, h) in enumerate(blobs.boxes):
        if not (0.3 * unit < h < 4 * unit and w < 4 * unit) or not _in_word(i, blobs.boxes, unit):
            continue
        cx = x + w / 2
        if all(y + h < s.top(cx) - 0.3 * unit or y > s.bottom(cx) + 0.3 * unit for s in staffs):
            out.append(i)
    return out


def assign(found: list[tuple[list[Head], list[Digit]]]) -> list[tuple[int, Digit]]:
    """返回 (曲谱里第几个音, 数字)。一列有几个音、几个数字时，按从上到下一一对应。"""
    out = []
    for column, digits in found:
        notes = sorted((h for h in column if h.note is not None), key=lambda h: h.y)
        if not notes:
            continue
        if len(notes) == len(digits):
            pairs = zip(notes, digits, strict=True)
        elif len(digits) == 1:
            # 和弦只标一个数字：写在上面的属于最高音，写在下面的属于最低音
            pairs = [(notes[0] if digits[0].y < notes[0].y else notes[-1], digits[0])]
        elif len(notes) == 1:
            # 一个音旁边有几个数字（换指或备选指法），取离音符最近的
            pairs = [(notes[0], min(digits, key=lambda d: abs(d.y - notes[0].y)))]
        else:
            pairs = zip(notes, digits, strict=False)
        out += [(h.note, d) for h, d in pairs]
    return out
