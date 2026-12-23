#!/usr/bin/env python3
"""读出来的曲谱加上讲解，做成课包。

用法：build_pack.py 乐谱.xml 车尔尼599.pmcourse
（乐谱.xml 由 mutool trace 得到，见 README.md）
"""
import json, re, sys, zipfile
from pathlib import Path
from export import SOURCE, tempo_of
from read_pdf import exercise, read_book
from write_xml import numbers, write

HERE = Path(__file__).parent
ID = "c5a9e7d2-599c-4b1e-9f3a-0c1d7e8a5990"  # 课包的身份，改内容时不要换，学习进度按它记
ABOUT = "车尔尼《钢琴初步教程》作品 599 全部 100 条，一条一课。每课先看讲解，再听、分手、练难点、双手合起来、跟拍。章节按原书的标题分，最后 14 条原书没有另立标题，这里归为“综合练习”。"
CREDITS = """曲谱：IMSLP 856415，Yufan 2023 年制谱，CC0 1.0（放弃版权）。车尔尼（1791–1857）的原作已进入公有领域。
音符、指法和记号从制谱文件里直接读出。改动：第 41 条第 30 小节、第 88 条第 2 小节误印的指法 6 改为 5，第 41 条同一小节后一个 5 改为 4；第 83 条第 1 小节补上省略的休止符；第 100 条第 14 小节的 8va 虚线延长一个音。
讲解由 Piano Master 编写，尚未经钢琴老师审阅。原书只写了速度用语，每分钟多少拍是本课包的建议。"""
TIPS = dict(LISTEN=("听一遍", "先听熟旋律，眼睛跟着音符走。"), RIGHT=("右手", "应用会等你弹对再往下走，另一只手由应用伴奏。"), LEFT=("左手", "应用会等你弹对再往下走，另一只手由应用伴奏。"),
            TOGETHER=("双手慢合", "两手同时落下的音要一起按。慢一点没关系，应用会等你。"), SLOW=("跟拍 70%", "这次节拍不会停下来等你。弹错了也别停，继续往下走。"))


def lessons():
    """[(章节, [(编号, 标题, 目标, (起, 止), 难点提示, 讲解)])]"""
    units = []
    for path in sorted(HERE.glob("lessons_*.txt")):
        for block in re.split(r"\n(?=\d+ \||== )", "\n" + path.read_text(encoding="utf-8")):
            block = block.strip()
            if block.startswith("== "): units.append((block[3:].strip(), [])); continue
            if not re.match(r"\d+ \|", block): continue
            head, _, body = block.partition("\n"); n, title, goal, bars, tip = [v.strip() for v in head.split("|")]; a, b = map(int, bars.split("-"))
            units[-1][1].append((int(n), title, goal, (a, b), tip, body.strip()))
    return units


def play(kind, key, mode, hands, percent, **more):
    title, text = TIPS[kind]; return dict(type="play", title=title, text=text, score=key, hands=hands, mode=mode, speed=1.0, passPercent=percent) | more


def main():
    _, found = read_book(sys.argv[1]); units = lessons(); wanted = [l[0] for _, ls in units for l in ls]; assert wanted == list(range(1, 101)), "讲解不齐"
    files, scores, out = {}, {}, []
    for title, ls in units:
        made = []
        for n, name, goal, (a, b), tip, text in ls:
            report = []; ms = exercise(n, found[n], report); nums, _, bad = numbers(ms); assert not bad and a in nums and b in nums and a <= b, n; assert not any(m.problem for m in ms) or n == 83, n
            key = str(n); file = f"scores/{n:03d}.musicxml"; full = f"车尔尼 599 第 {n} 条"; files[file] = write(n, ms, full, "车尔尼", tempo_of(ms), SOURCE)[0]; scores[key] = dict(file=file, title=full, composer="车尔尼", part=0)
            both = ["RIGHT", "LEFT"]; spot = f"第 {a}–{b} 小节" if a != b else f"第 {a} 小节"
            made.append(dict(id=key, title=f"第 {n} 条 {name}", goal=goal, steps=[
                dict(type="info", title="讲解", text=text, score=key), play("LISTEN", key, "LISTEN", both, 0), play("RIGHT", key, "WAIT", ["RIGHT"], 85), play("LEFT", key, "WAIT", ["LEFT"], 85),
                dict(type="info", title=f"难点：{spot}", text=tip, score=key, measures=[a, b]),
                play("TOGETHER", key, "WAIT", both, 85) | dict(title=f"难点：{spot}", text="只弹这几个小节，应用会等你弹对。不顺就多来几遍。", measures=[a, b]),
                play("TOGETHER", key, "WAIT", both, 80), play("SLOW", key, "TEMPO", both, 75, speed=0.7)]))
        out.append(dict(title=title, lessons=made))
    info = dict(format=1, id=ID, title="车尔尼 599", author="车尔尼", about=ABOUT, credits=CREDITS, generator="tools/czerny599", units=out, scores=scores)
    stamp = (2026, 12, 23, 0, 0, 0)
    with zipfile.ZipFile(sys.argv[2], "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype", stamp), "application/vnd.pianomaster.course+zip")
        for name, data in [("course.json", json.dumps(info, ensure_ascii=False, indent=1)), *files.items()]:
            i = zipfile.ZipInfo(name, stamp); i.compress_type = zipfile.ZIP_DEFLATED; z.writestr(i, data)
    print(sys.argv[2], round(Path(sys.argv[2]).stat().st_size / 1e6, 2), "MB，", len(wanted), "课，", len(out), "章")


if __name__ == "__main__": main()
