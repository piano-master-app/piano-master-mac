"""拍照预处理：拉平光照，去掉背面透过来的字，只留正面的墨迹。识谱前必须做。

只看深浅不够：照片稍微模糊，正面的谱线、符干和数字的细笔画就会变得和透字一样浅。所以分三路判断，取并集：
1. 足够深的一定是正面的；
2. 浅，但紧挨着浓墨的，是正面字的细部；
3. 又长又直的线，和同一页里最深的那批线比，而不是和音符比：透过来的谱线比正面的谱线浅得多。

判断结果只当遮罩用：遮掉不是正面的部分，留下的保持照片原有的灰度。直接输出黑白图的话，
线条过硬，不像识谱模型见过的扫描件，反而认得差。
"""

import cv2
import numpy as np


def _ink(image: np.ndarray) -> np.ndarray:
    """每个像素比周围纸面暗多少：0 = 纸，1 = 全黑。"""
    gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY) if image.ndim == 3 else image
    gray = gray.astype(np.float32)
    k = int(min(gray.shape) / 18) | 1
    # 纸面亮度：先取局部最亮（抹掉细墨迹），再平滑
    paper = cv2.GaussianBlur(cv2.dilate(gray, np.ones((k, k), np.uint8)), (0, 0), k)
    return 1 - np.clip(gray / np.maximum(paper, 1), 0, 1)


def _ramp(value: np.ndarray, low: float, high: float) -> np.ndarray:
    return np.clip((value - low) / (high - low), 0, 1)


def _along(ink: np.ndarray, length: int, vertical: bool) -> np.ndarray:
    """沿横向或纵向（允许歪 4 度）的平均墨量：长线条高，零散的点低。"""
    best = np.zeros_like(ink)
    c = (length - 1) / 2
    for degrees in range(-4, 5):
        a = np.deg2rad(degrees + (90 if vertical else 0))
        dx, dy = np.cos(a) * c, np.sin(a) * c
        kernel = np.zeros((length, length), np.float32)
        cv2.line(kernel, (round(c - dx), round(c - dy)), (round(c + dx), round(c + dy)), 1.0, 1)
        best = np.maximum(best, cv2.filter2D(ink, -1, kernel / kernel.sum(), borderType=cv2.BORDER_REPLICATE))
    return best


def clean(image: np.ndarray) -> np.ndarray:
    """彩色或灰度照片 → 白底黑字的灰度图，尺寸不变。"""
    plain = _ink(image)
    ink = cv2.GaussianBlur(plain, (0, 0), 0.6)
    width = ink.shape[1]
    # 适度锐化，补回失焦损失的细线；透过来的字本来就是糊的，得到的加强少
    ink = np.clip(ink + 1.2 * (ink - cv2.GaussianBlur(ink, (0, 0), 2.0)), 0, 1.2)
    strong = max(float(np.percentile(ink, 99.5)), 0.05)
    out = _ramp(ink, 0.36 * strong, 0.62 * strong)

    r = max(3, round(width / 330))
    solid = cv2.morphologyEx((out > 0.6).astype(np.uint8), cv2.MORPH_OPEN, np.ones((2, 2), np.uint8))
    near = cv2.dilate(solid, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1)))
    out = np.maximum(out, _ramp(ink, 0.2 * strong, 0.4 * strong) * cv2.GaussianBlur(near.astype(np.float32), (0, 0), 1))

    t = max(3, round(width / 260)) | 1  # 比谱线粗、比符杠细
    for vertical, length in ((False, max(15, round(width / 22)) | 1), (True, max(11, round(width / 60)) | 1)):
        across = np.ones((1, t) if vertical else (t, 1), np.uint8)
        thin = np.clip(ink - cv2.morphologyEx(ink, cv2.MORPH_OPEN, across), 0, None)
        line = _along(thin, length, vertical)
        ridge = (line >= cv2.dilate(line, across) - 1e-6) & (line > 0.04 * strong)
        if ridge.sum() < 50:
            continue
        depth = float(np.percentile(line[ridge], 92))  # 这一页正面线条的深度
        out = np.maximum(out, _ramp(np.minimum(line * 1.25, thin * 1.6), 0.5 * depth, 0.75 * depth))
    mask = np.clip(cv2.GaussianBlur(cv2.dilate(out, np.ones((3, 3), np.uint8)), (0, 0), 0.8) * 1.3, 0, 1)
    dark = max(float(np.percentile(plain, 99.5)), 0.05)
    return ((1 - np.clip(plain / dark, 0, 1) * mask) * 255).astype(np.uint8)
