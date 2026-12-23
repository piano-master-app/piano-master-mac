"""随机生成入门程度的钢琴练习曲：标准答案（MusicXML）加一张像手机拍的图。

    .venv/bin/python synth/make.py 输出目录 --count 12 --seed 1

用途：评测识谱引擎；以后训练端到端模型也用它出数据。曲子由程序随机写成，不含任何出版物内容。
"""

import argparse
import re
from pathlib import Path

import cv2
import numpy as np
import resvg_py
import verovio

STEPS = "CDEFGAB"
FONTS = ["Leipzig", "Bravura", "Leland", "Gootville"]
SHARPS, FLATS = "FCGDAEB", "BEADGCF"
# (拍数, 单位, [每小节的节奏型：以十六分音符为 1])
METERS = [
    (4, 4, [[4, 4, 4, 4], [2, 2, 2, 2, 4, 4], [8, 8], [4, 4, 8], [2] * 8, [6, 2, 4, 4], [4, 2, 2, 4, 4], [1, 1, 1, 1, 4, 8]]),
    (3, 4, [[4, 4, 4], [8, 4], [2] * 6, [12], [4, 2, 2, 4], [6, 2, 4]]),
    (2, 4, [[4, 4], [2, 2, 2, 2], [8], [2, 2, 4], [1, 1, 1, 1, 4], [6, 2]]),
    (6, 8, [[2] * 6, [6, 6], [4, 2, 4, 2], [12], [2, 2, 2, 6]]),
]
TYPES = {1: ("16th", 0), 2: ("eighth", 0), 3: ("eighth", 1), 4: ("quarter", 0), 6: ("quarter", 1), 8: ("half", 0), 12: ("half", 1), 16: ("whole", 0)}
TEMPOS = ["Allegro", "Andante", "Moderato", "Allegretto", "Allegro moderato", "Vivace", "Lento"]
WORDS = ["legato", "dolce", "cantabile", "leggiero", "cresc."]


def key_alters(fifths: int) -> dict[str, int]:
    return {s: 1 for s in SHARPS[:fifths]} if fifths > 0 else {s: -1 for s in FLATS[:-fifths]}


def compose(rng: np.random.Generator, bars: int) -> str:
    beats, unit, rhythms = METERS[rng.integers(len(METERS))]
    fifths = int(rng.choice([0, 0, 0, 1, 1, -1, 2, -2, 3, -3]))
    alters = key_alters(fifths)
    dense = rng.uniform(0.15, 0.6)  # 标指法的密度
    bar_length = beats * 16 // unit
    # 右手 C4–C6，左手 C2–C4，都用自然音级编号
    ranges = {1: (28, 41), 2: (15, 28)}
    here = {1: int(rng.integers(30, 37)), 2: int(rng.integers(18, 24))}
    left_style = rng.choice(["alberti", "chord", "melody", "held"])
    out = []

    def pick(staff: int, jump: int) -> int:
        low, high = ranges[staff]
        here[staff] = int(np.clip(here[staff] + rng.integers(-jump, jump + 1), low, high))
        return here[staff]

    def note(d: int, length: int, staff: int, chord: bool, beam: str | None, finger: int | None, seen: dict, extra: str) -> str:
        step, octave = STEPS[d % 7], d // 7
        alter = alters.get(step, 0)
        if not chord and rng.random() < 0.06:
            alter = 1 if step in "CDFGA" else 0
        mark = ""
        if seen.get(d, alters.get(step, 0)) != alter:
            mark = f"<accidental>{ {1: 'sharp', 0: 'natural', -1: 'flat'}[alter] }</accidental>"
        seen[d] = alter
        kind, dots = TYPES[length]
        technical = f"<technical><fingering>{finger}</fingering></technical>" if finger else ""
        notations = f"<notations>{extra}{technical}</notations>" if technical or extra else ""
        return (
            f"<note>{'<chord/>' if chord else ''}<pitch><step>{step}</step>{f'<alter>{alter}</alter>' if alter else ''}<octave>{octave}</octave></pitch>"
            f"<duration>{length}</duration><voice>{1 if staff == 1 else 5}</voice><type>{kind}</type>{'<dot/>' * dots}{mark}"
            f"<staff>{staff}</staff>{f'<beam number=\"1\">{beam}</beam>' if beam else ''}{notations}</note>"
        )

    def beams(rhythm: list[int]) -> list[str | None]:
        group = 6 if unit == 8 else 4
        out_beams: list[str | None] = [None] * len(rhythm)
        at, run = 0, []
        for i, length in enumerate([*rhythm, 99]):
            same = run and at // group == run[0][1] and length <= 2
            if not same:
                if len(run) > 1:
                    for k, (j, _) in enumerate(run):
                        out_beams[j] = "begin" if k == 0 else "end" if k == len(run) - 1 else "continue"
                run = []
            if length <= 2:
                run.append((i, at // group))
            at += length
        return out_beams

    for bar in range(bars):
        body = ""
        if bar == 0:
            body += (
                f"<attributes><divisions>4</divisions><key><fifths>{fifths}</fifths></key><time><beats>{beats}</beats><beat-type>{unit}</beat-type></time>"
                "<staves>2</staves><clef number='1'><sign>G</sign><line>2</line></clef><clef number='2'><sign>F</sign><line>4</line></clef></attributes>"
                f"<direction placement='above'><direction-type><words font-weight='bold'>{rng.choice(TEMPOS)}</words></direction-type><staff>1</staff></direction>"
                f"<direction placement='below'><direction-type><dynamics><{(d := rng.choice(['p', 'mf', 'f', 'mp']))}/></dynamics></direction-type><staff>1</staff></direction>"
            )
            if rng.random() < 0.6:
                body += f"<direction placement='below'><direction-type><words font-style='italic'>{rng.choice(WORDS)}</words></direction-type><staff>{rng.integers(1, 3)}</staff></direction>"
        for staff in (1, 2):
            seen: dict = {}
            if staff == 2:
                body += f"<backup><duration>{bar_length}</duration></backup>"
            style = "melody" if staff == 1 else left_style
            if style == "alberti":
                rhythm = [2] * (bar_length // 2)
            elif style in ("chord", "held"):
                rhythm = [bar_length] if style == "held" and bar_length in TYPES else rhythms[0] if unit == 4 else [6, 6]
            else:
                rhythm = [int(v) for v in rhythms[rng.integers(len(rhythms))]]
            if staff == 1 and bar == bars - 1:
                rhythm = [bar_length] if bar_length in TYPES else rhythms[0]
            root = pick(staff, 2) if style == "alberti" else 0
            slur_to = int(rng.integers(2, len(rhythm) + 1)) if staff == 1 and len(rhythm) > 1 and rng.random() < 0.5 else 0
            marks = beams(rhythm)
            for i, length in enumerate(rhythm):
                if style == "melody" and length == 4 and rng.random() < 0.07:
                    body += f"<note><rest/><duration>4</duration><voice>{1 if staff == 1 else 5}</voice><type>quarter</type><staff>{staff}</staff></note>"
                    if slur_to:
                        slur_to = max(slur_to, i + 1)
                    continue
                if style == "alberti":
                    pitches = [root + [0, 4, 2, 4][i % 4]]
                elif style in ("chord", "held") or (staff == 1 and length >= 4 and rng.random() < 0.12):
                    base = pick(staff, 2)
                    pitches = [base, base + 2] + ([base + 4] if rng.random() < 0.6 else [])
                else:
                    pitches = [pick(staff, 2)]
                marked = rng.random() < dense
                fingers = sorted(int(v) for v in rng.choice(np.arange(1, 6), len(pitches), replace=False))
                if staff == 2:
                    fingers.reverse()
                extra = ""
                if slur_to and i == 0:
                    extra = "<slur type='start' number='1'/>"
                elif slur_to and i == slur_to - 1:
                    extra = "<slur type='stop' number='1'/>"
                for k, d in enumerate(pitches):
                    body += note(d, length, staff, k > 0, marks[i] if k == 0 else None, fingers[k] if marked else None, seen, extra if k == 0 else "")
        if bar == bars - 1:
            body += "<barline location='right'><bar-style>light-heavy</bar-style></barline>"
        out.append(f"<measure number='{bar + 1}'>{body}</measure>")
    return (
        "<?xml version='1.0' encoding='UTF-8'?><score-partwise version='4.0'><part-list><score-part id='P1'><part-name></part-name></score-part></part-list>"
        f"<part id='P1'>{''.join(out)}</part></score-partwise>"
    )


def fix_slurs(xml: str) -> str:
    """休止符可能占了连线的起点或终点，配不上对的连线整条去掉。"""
    for bar in re.findall(r"<measure.*?</measure>", xml, re.S):
        if bar.count("type='start'") != bar.count("type='stop'"):
            fixed = re.sub(r"<slur [^>]*/>", "", bar)
            xml = xml.replace(bar, fixed.replace("<notations></notations>", ""))
    return xml


def engrave(xml: str, rng: np.random.Generator) -> np.ndarray:
    kit = verovio.toolkit()
    kit.setOptions({
        "font": str(rng.choice(FONTS)), "scale": 50, "pageWidth": int(rng.integers(1700, 2300)), "pageHeight": 2900, "adjustPageHeight": True,
        "header": "none", "footer": "none", "breaks": "auto", "pageMarginLeft": 110, "pageMarginRight": 90, "pageMarginTop": 140, "pageMarginBottom": 120,
        "staffLineWidth": float(rng.uniform(0.12, 0.22)), "spacingStaff": int(rng.integers(8, 14)), "smuflTextFont": "embedded",
    })
    if not kit.loadData(xml):
        raise ValueError("排版失败")
    png = resvg_py.svg_to_bytes(svg_string=kit.renderToSVG(1), background="white", width=int(rng.integers(1300, 2100)))
    return cv2.imdecode(np.frombuffer(bytes(png), np.uint8), cv2.IMREAD_GRAYSCALE)


def photograph(page: np.ndarray, rng: np.random.Generator) -> tuple[np.ndarray, np.ndarray]:
    """纸色、背面透字、光照不均、轻微歪斜和透视、失焦、噪点、压缩。返回照片和只含正面墨迹的干净图。"""
    h, w = page.shape
    ink = (255 - page.astype(np.float32)) / 255
    back = cv2.GaussianBlur(np.roll(ink[:, ::-1], (int(rng.integers(-80, 80)), int(rng.integers(-60, 60))), (0, 1)), (0, 0), 1.5)
    ink = np.clip(ink * rng.uniform(0.75, 0.95) + back * rng.uniform(0, 0.24), 0, 1)
    a = rng.uniform(0, 2 * np.pi)
    ys, xs = np.mgrid[0:h, 0:w].astype(np.float32)
    light = 1 - rng.uniform(0.05, 0.4) * ((np.cos(a) * xs / w + np.sin(a) * ys / h) * 0.5 + 0.5)
    paper = np.array([rng.uniform(190, 235), rng.uniform(210, 245), rng.uniform(220, 250)], np.float32)
    photo = paper[None, None] * (light * (1 - ink))[..., None]
    j = 0.025 * w
    src = np.float32([[0, 0], [w, 0], [w, h], [0, h]])
    dst = src + rng.uniform(-j, j, (4, 2)).astype(np.float32)
    m = cv2.getPerspectiveTransform(src, dst)
    photo = cv2.warpPerspective(photo, m, (w, h), borderMode=cv2.BORDER_REPLICATE)
    front = cv2.warpPerspective(page, m, (w, h), borderValue=255)
    photo = cv2.GaussianBlur(photo, (0, 0), float(rng.uniform(0.3, 1.5)))
    photo = np.clip(photo + rng.normal(0, rng.uniform(1, 6), photo.shape), 0, 255).astype(np.uint8)
    return cv2.imdecode(cv2.imencode(".jpg", photo, [cv2.IMWRITE_JPEG_QUALITY, int(rng.integers(45, 92))])[1], cv2.IMREAD_COLOR), front


def main() -> None:
    args = argparse.ArgumentParser()
    args.add_argument("out", type=Path)
    args.add_argument("--count", type=int, default=12)
    args.add_argument("--seed", type=int, default=1)
    args.add_argument("--front", action="store_true", help="另存只含正面墨迹的干净图，评测去透字用")
    opts = args.parse_args()
    opts.out.mkdir(parents=True, exist_ok=True)
    verovio.enableLog(verovio.LOG_OFF)
    for i in range(opts.count):
        rng = np.random.default_rng([opts.seed, i])
        xml = fix_slurs(compose(rng, int(rng.integers(8, 17))))
        (opts.out / f"{i:04d}.musicxml").write_text(xml, "utf-8")
        photo, front = photograph(engrave(xml, rng), rng)
        cv2.imwrite(str(opts.out / f"{i:04d}.jpg"), photo, [cv2.IMWRITE_JPEG_QUALITY, 92])
        if opts.front:
            cv2.imwrite(str(opts.out / f"{i:04d}.front.png"), front)


if __name__ == "__main__":
    main()
