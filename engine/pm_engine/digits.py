"""指法数字分类：把一小块图判为 1–5 或“不是指法”。

模型是两层全连接网络，权重在 digits.npz，由 train/train_digits.py 用字体合成的样本训练。
只依赖 numpy 和 OpenCV，不额外引入机器学习框架。
"""

from functools import lru_cache
from pathlib import Path

import cv2
import numpy as np

SIZE = 28  # 归一化后的边长
INNER = 22  # 数字本身占的高度
CELLS = 7
BINS = 8


def normalize(ink: np.ndarray) -> np.ndarray:
    """把墨迹图（1 = 墨，0 = 纸，已裁到外框）等比缩放后放进 SIZE × SIZE 的中央。"""
    h, w = ink.shape
    k = INNER / max(h, w)
    size = (max(1, round(w * k)), max(1, round(h * k)))
    small = cv2.resize(ink.astype(np.float32), size, interpolation=cv2.INTER_AREA if k < 1 else cv2.INTER_LINEAR)
    out = np.zeros((SIZE, SIZE), np.float32)
    y, x = (SIZE - small.shape[0]) // 2, (SIZE - small.shape[1]) // 2
    out[y : y + small.shape[0], x : x + small.shape[1]] = small
    return out


def features(images: np.ndarray) -> np.ndarray:
    """images: n × SIZE × SIZE。特征为分格的笔画方向统计，加上缩小的原图。"""
    n = len(images)
    gy, gx = np.gradient(images, axis=(1, 2))
    magnitude = np.hypot(gx, gy)
    angle = (np.arctan2(gy, gx) + np.pi) / (2 * np.pi) * BINS
    low = np.floor(angle).astype(int) % BINS
    part = angle - np.floor(angle)
    cell = SIZE // CELLS
    hist = np.zeros((n, CELLS, CELLS, BINS), np.float32)
    for b in range(BINS):
        weight = magnitude * ((low == b) * (1 - part) + ((low + 1) % BINS == b) * part)
        hist[..., b] = weight.reshape(n, CELLS, cell, CELLS, cell).sum(axis=(2, 4))
    hist /= np.sqrt((hist**2).sum(axis=(1, 2, 3), keepdims=True)) + 1e-4
    small = images.reshape(n, SIZE // 2, 2, SIZE // 2, 2).mean(axis=(2, 4))
    return np.concatenate([hist.reshape(n, -1) * 6, small.reshape(n, -1)], axis=1).astype(np.float32)


@lru_cache(maxsize=1)
def _weights() -> dict[str, np.ndarray]:
    with np.load(Path(__file__).with_name("digits.npz")) as data:
        return {k: data[k].astype(np.float32) for k in data.files}


def classify(images: list[np.ndarray]) -> np.ndarray:
    """每张归一化图属于 [不是指法, 1, 2, 3, 4, 5] 的概率。"""
    if not images:
        return np.zeros((0, 6), np.float32)
    w = _weights()
    x = (features(np.stack(images)) - w["mean"]) / w["std"]
    hidden = np.maximum(x @ w["w1"] + w["b1"], 0)
    logits = hidden @ w["w2"] + w["b2"]
    logits -= logits.max(axis=1, keepdims=True)
    p = np.exp(logits)
    return p / p.sum(axis=1, keepdims=True)
