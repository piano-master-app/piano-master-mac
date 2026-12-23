"""训练指法数字分类器，结果写到 pm_engine/digits.npz。

    .venv/bin/python train/train_digits.py --bravura <Bravura.otf> [--preview 样本.png]

样本全部由字体现场生成，不含任何书页图片：正样本是各种字体的 1–5，负样本是字母、其他数字、
乐谱记号、弧线和墨点。生成时加入模糊、粗细变化、倾斜、低分辨率、与连线或谱线粘连等情况。
"""

import argparse
from pathlib import Path

import cv2
import numpy as np
from fontTools.ttLib import TTCollection, TTFont
from PIL import Image, ImageDraw, ImageFont

from pm_engine.digits import features, normalize

ROOTS = ["/System/Library/Fonts", "/System/Library/Fonts/Supplemental"]
SERIF = [
    "Times.ttc", "Palatino.ttc", "Baskerville.ttc", "Bodoni 72 OS.ttc", "Bodoni 72.ttc", "Charter.ttc", "Cochin.ttc",
    "Didot.ttc", "Georgia Bold.ttf", "Georgia.ttf", "Hoefler Text.ttc", "Times New Roman Bold.ttf", "Times New Roman.ttf",
    "Times New Roman Bold Italic.ttf", "Times New Roman Italic.ttf", "Rockwell.ttc", "SuperClarendon.ttc", "NewYork.ttf",
]
SANS = ["Helvetica.ttc", "HelveticaNeue.ttc", "Arial.ttf", "Arial Bold.ttf", "Avenir.ttc", "Optima.ttc", "Verdana.ttf"]
CHINESE = ["Supplemental/Songti.ttc", "STHeiti Medium.ttc", "Hiragino Sans GB.ttc"]
FINGERINGS = [0xED11, 0xED12, 0xED13, 0xED14, 0xED15]
SYMBOLS = (
    [0xE0A2, 0xE0A3, 0xE0A4, 0xE1D9, 0xE1E7, 0xE4A2, 0xE4A0, 0xE4AC, 0xE4C0, 0xE4E3, 0xE4E4, 0xE4E5, 0xE4E6, 0xE4E7]
    + [0xE260, 0xE261, 0xE262, 0xE263, 0xE264, 0xE240, 0xE241, 0xE242, 0xE243, 0xE050, 0xE062, 0xE566, 0xE567, 0xE56C, 0xE56D]
    + [0xE520, 0xE521, 0xE522, 0xE523, 0xE524, 0xE525, 0xE650, 0xE655, 0xE4CE, 0xE4CF, 0xE8E0, 0xED10]
)
LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ067890.,;:-()&!?"
HANZI = "带有升降记号的练习曲第条首右手左钢琴初级教程小连线断奏音阶速度中快板慢"


def open_fonts(bravura: str) -> tuple[list, list, ImageFont.FreeTypeFont]:
    def load(names: list[str]) -> list[ImageFont.FreeTypeFont]:
        found = []
        for name in names:
            path = next((Path(r) / name for r in ROOTS if (Path(r) / name).exists()), None)
            if path is None:
                continue
            faces = len(TTCollection(path).fonts) if path.suffix == ".ttc" else 1
            for index in range(faces):
                font = TTCollection(path).fonts[index] if path.suffix == ".ttc" else TTFont(path)
                if ord("3") in font.getBestCmap() or name in CHINESE:
                    found.append(ImageFont.truetype(str(path), 96, index=index))
        return found

    return load(SERIF) * 3 + load(SANS), load(CHINESE), ImageFont.truetype(bravura, 130)


def glyph(font: ImageFont.FreeTypeFont, text: str) -> np.ndarray | None:
    canvas = Image.new("L", (420, 420))
    ImageDraw.Draw(canvas).text((210, 210), text, 255, font=font, anchor="mm" if len(text) > 1 else None)
    a = np.asarray(canvas, np.float32) / 255
    ys, xs = np.where(a > 0.5)
    if len(ys) < 12:
        return None
    return a[ys.min() : ys.max() + 1, xs.min() : xs.max() + 1]


def scribble(rng: np.random.Generator) -> np.ndarray:
    """弧线、直线、墨点、方格：谱面上常见但不是字的墨迹。"""
    a = np.zeros((96, 96), np.uint8)
    kind = rng.integers(5)
    thick = int(rng.integers(3, 14))
    if kind == 0:
        cv2.ellipse(a, (48, int(rng.integers(40, 140))), (int(rng.integers(30, 120)), int(rng.integers(20, 90))), float(rng.uniform(-30, 30)), 180, 360, 255, thick)
    elif kind == 1:
        p = rng.integers(0, 96, 4)
        cv2.line(a, (int(p[0]), int(p[1])), (int(p[2]), int(p[3])), 255, thick)
    elif kind == 2:
        cv2.ellipse(a, (48, 48), (int(rng.integers(14, 44)), int(rng.integers(12, 40))), float(rng.uniform(-40, 10)), 0, 360, 255, -1 if rng.random() < 0.6 else thick)
        if rng.random() < 0.6:
            x = int(rng.choice([12, 84]))
            cv2.line(a, (x, 48), (x, int(rng.choice([0, 95]))), 255, int(rng.integers(3, 8)))
    elif kind == 3:
        a[:: int(rng.integers(8, 20))] = 255
        a[:, :: int(rng.integers(8, 40))] = 255
    else:
        cells = (rng.random((5, 5)) < 0.5).astype(np.uint8) * 255
        a = cv2.resize(cells, (96, 96), interpolation=cv2.INTER_NEAREST)
    ys, xs = np.where(a > 0)
    if len(ys) < 20:
        return np.ones((20, 6), np.float32)
    return a[ys.min() : ys.max() + 1, xs.min() : xs.max() + 1].astype(np.float32) / 255


def distort(a: np.ndarray, rng: np.random.Generator, clutter: bool) -> np.ndarray:
    """模拟印刷、拍照和去透字之后的样子，返回重新裁好的墨迹图。"""
    pad = 40
    a = cv2.copyMakeBorder(a, pad, pad, pad, pad, cv2.BORDER_CONSTANT, value=0)
    h, w = a.shape
    k = int(rng.integers(0, 6))
    if k:
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k + 1, k + 1))
        a = cv2.dilate(a, kernel) if rng.random() < 0.6 else cv2.erode(a, kernel)
    m = cv2.getRotationMatrix2D((w / 2, h / 2), float(rng.normal(0, 4)), 1)
    m[0, 1] += rng.normal(0, 0.06)
    m[0] *= rng.uniform(0.85, 1.18)
    a = cv2.warpAffine(a, m, (int(w * 1.2), h))
    ys, xs = np.where(a > 0.4)
    if len(ys) < 12:
        return a
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    if clutter and rng.random() < 0.3:
        # 与连线、谱线粘连：线穿过或贴着字
        t = int(rng.integers(3, 9))
        if rng.random() < 0.5:
            y = int(rng.uniform(y0 - 4, y1 + 4))
            cv2.line(a, (0, y), (a.shape[1], y + int(rng.normal(0, 5))), 1.0, t)
        else:
            c = (int(rng.uniform(x0 - 120, x1 + 120)), int(y1 + rng.uniform(10, 70)))
            cv2.ellipse(a, c, (int(rng.integers(80, 220)), int(rng.integers(20, 70))), 0, 180, 360, 1.0, t)
    j = 0.09 * (y1 - y0) if clutter else 0.04 * (y1 - y0)
    x0, x1, y0, y1 = (int(round(v + rng.normal(0, j))) for v in (x0, x1, y0, y1))
    a = a[max(0, y0) : max(y1, y0 + 6), max(0, x0) : max(x1, x0 + 4)]
    # 降到照片里的大小再做模糊、噪点和对比度拉伸
    f = rng.uniform(11, 34) / max(a.shape)
    a = cv2.resize(a, (max(3, round(a.shape[1] * f)), max(3, round(a.shape[0] * f))), interpolation=cv2.INTER_AREA)
    a = cv2.GaussianBlur(a, (0, 0), float(rng.uniform(0.2, 1.7)))
    a = a / max(float(a.max()), 0.2) if rng.random() < 0.5 else a
    a = a + rng.normal(0, rng.uniform(0, 0.08), a.shape)
    lo = rng.uniform(0, 0.3)
    return np.clip((a - lo) / rng.uniform(0.35, 0.95), 0, 1).astype(np.float32)


def make(n: int, fonts: tuple, rng: np.random.Generator) -> tuple[np.ndarray, np.ndarray]:
    text, chinese, music = fonts
    cache: dict = {}

    def draw(font, s: str) -> np.ndarray | None:
        key = (id(font), s)
        if key not in cache:
            cache[key] = glyph(font, s)
        return cache[key]

    xs, ys = [], []
    while len(xs) < n:
        label = 0
        if rng.random() < 0.5:
            label = int(rng.integers(1, 6))
            a = draw(music, chr(FINGERINGS[label - 1])) if rng.random() < 0.25 else draw(text[rng.integers(len(text))], str(label))
        else:
            r = rng.random()
            if r < 0.42:
                # 字母 l、I 与 1 分不开，靠“旁边有没有别的字”排除，不在这里教
                a = draw(text[rng.integers(len(text))], str(rng.choice([c for c in LETTERS if c not in "lI"])))
            elif r < 0.5:
                a = draw(chinese[rng.integers(len(chinese))], str(rng.choice(list(HANZI))))
            elif r < 0.72:
                a = draw(music, chr(int(rng.choice(SYMBOLS))))
            elif r < 0.8:
                a = draw(text[rng.integers(len(text))], str(rng.integers(10, 100)))
            else:
                a = scribble(rng)
        if a is None:
            continue
        a = distort(a, rng, clutter=label > 0)
        if a.size == 0 or a.max() < 0.3:
            continue
        xs.append(normalize(a))
        ys.append(label)
    return np.stack(xs), np.array(ys)


def train(x: np.ndarray, y: np.ndarray, rng: np.random.Generator, hidden: int = 96, epochs: int = 14) -> dict[str, np.ndarray]:
    mean, std = x.mean(0), x.std(0) + 0.05
    x = (x - mean) / std
    p = {
        "w1": rng.normal(0, np.sqrt(2 / x.shape[1]), (x.shape[1], hidden)).astype(np.float32),
        "b1": np.zeros(hidden, np.float32),
        "w2": rng.normal(0, np.sqrt(1 / hidden), (hidden, 6)).astype(np.float32),
        "b2": np.zeros(6, np.float32),
    }
    m = {k: np.zeros_like(v) for k, v in p.items()}
    v = {k: np.zeros_like(a) for k, a in p.items()}
    step, batch = 0, 256
    total = epochs * (len(x) // batch)
    for epoch in range(epochs):
        order = rng.permutation(len(x))
        losses = []
        for i in range(0, len(x) - batch + 1, batch):
            b = order[i : i + batch]
            h = np.maximum(x[b] @ p["w1"] + p["b1"], 0)
            keep = (rng.random(h.shape) > 0.2) / 0.8
            h = (h * keep).astype(np.float32)
            z = h @ p["w2"] + p["b2"]
            q = np.exp(z - z.max(1, keepdims=True))
            q /= q.sum(1, keepdims=True)
            losses.append(-np.log(q[np.arange(batch), y[b]] + 1e-9).mean())
            q[np.arange(batch), y[b]] -= 1
            q /= batch
            back = (q @ p["w2"].T) * (h > 0) * keep
            grads = {"w2": h.T @ q, "b2": q.sum(0), "w1": x[b].T @ back + 1e-5 * p["w1"], "b1": back.sum(0)}
            step += 1
            rate = 2e-3 * 0.5 * (1 + np.cos(np.pi * step / total))
            for k, g in grads.items():
                m[k] = 0.9 * m[k] + 0.1 * g
                v[k] = 0.999 * v[k] + 0.001 * g * g
                p[k] -= (rate * (m[k] / (1 - 0.9**step)) / (np.sqrt(v[k] / (1 - 0.999**step)) + 1e-8)).astype(np.float32)
        print(f"第 {epoch + 1} 轮  损失 {np.mean(losses):.4f}", flush=True)
    return {**p, "mean": mean.astype(np.float32), "std": std.astype(np.float32)}


def main() -> None:
    args = argparse.ArgumentParser()
    args.add_argument("--bravura", required=True)
    args.add_argument("--count", type=int, default=90000)
    args.add_argument("--preview")
    opts = args.parse_args()
    rng = np.random.default_rng(7)
    fonts = open_fonts(opts.bravura)
    print(len(fonts[0]), "个西文字体（含重复加权）", len(fonts[1]), "个中文字体", flush=True)
    x, y = make(opts.count, fonts, rng)
    if opts.preview:
        tiles = [np.hstack([1 - x[r * 40 + c] for c in range(40)]) for r in range(16)]
        cv2.imwrite(opts.preview, (np.vstack(tiles) * 255).astype(np.uint8))
    weights = train(features(x), y, rng)
    out = Path(__file__).parent.parent / "pm_engine" / "digits.npz"
    np.savez_compressed(out, **{k: a.astype(np.float16) for k, a in weights.items()})
    from pm_engine import digits

    digits._weights.cache_clear()
    tx, ty = make(8000, fonts, np.random.default_rng(99))
    p = digits.classify(list(tx))
    got = p.argmax(1)
    sure = p.max(1) >= 0.8
    print(f"新生成的 8000 个样本：全部 {np.mean(got == ty):.2%}；把握 ≥ 0.8 的占 {sure.mean():.1%}，其中正确 {np.mean(got[sure] == ty[sure]):.2%}")
    print("把非指法误认成指法", f"{np.mean((got > 0) & sure & (ty == 0)) / np.mean(ty == 0):.2%}", " 文件", out.stat().st_size // 1024, "KB")


if __name__ == "__main__":
    main()
