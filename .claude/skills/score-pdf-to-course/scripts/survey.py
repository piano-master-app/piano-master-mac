"""摸底：这份 PDF 能不能直接读，和已有的读谱工具差多少。WORK=… python3 survey.py"""
import re
from collections import Counter
from ctx import TRACE
import read_pdf as R

raw = TRACE.read_text(encoding="utf-8", errors="replace"); pages = raw.count("<page "); fonts, codes, sizes, widths, shapes = Counter(), Counter(), Counter(), Counter(), Counter()
for m in re.finditer(r'<fill_text[^>]*transform="([^"]*)"[^>]*>(.*?)</fill_text>', raw, re.S):
    k = abs(float(m[1].split()[0]))
    for font, trm, body in re.findall(r'<span font="([^"]*)"[^>]*trm="([^"]*)"[^>]*>(.*?)</span>', m[2], re.S):
        cs = [int(c[3:-1], 16) if c.startswith("&#x") else ord(c[0]) for c in re.findall(r'unicode="([^"]+)"', body)]; music = [c for c in cs if 0xE000 <= c <= 0xF8FF]
        fonts[font, round(float(trm.split()[0]) * k)] += body.count("<g ")
        for c in music: codes[c] += 1; sizes[round(float(trm.split()[0]) * k)] += 1
for a, b in re.findall(r"<stroke_path([^>]*)>(.*?)</stroke_path>", raw, re.S):
    p = [tuple(map(float, q)) for q in re.findall(r'<(?:moveto|lineto) x="([-\d.]+)" y="([-\d.]+)"', b)]
    if len(p) == 2:
        dx, dy = abs(p[0][0] - p[1][0]), abs(p[0][1] - p[1][1]); widths[round(float(re.search(r'linewidth="([\d.]+)"', a)[1]), 2), "横" if dy < .02 else "竖" if dx < .02 else "斜", "长" if max(dx, dy) > 30 else "短"] += 1
for b in re.findall(r"<fill_path[^>]*>(.*?)</fill_path>", raw, re.S): shapes["弧" if "<curveto" in b else f"{len(re.findall('<(?:moveto|lineto)', b))} 点多边形"] += 1
heads = sum(codes[c] for c in R.HEADS)
print(f"{pages} 页，图片 {raw.count('<fill_image')} 张，音乐字符 {sum(codes.values())} 个，其中音头 {heads} 个")
print("结论：" + ("可以直接读" if heads > pages * 20 else "有音乐字符，但音头编码不在表里，先补 HEADS" if codes else "没有音乐字符：是扫描件，或音符被转成了轮廓，走识谱引擎"))
print("字体与字号", fonts.most_common(12)); print("音乐字号（最多的是正常大小，约六成的是倚音）", sizes.most_common(5))
known = set(R.HEADS) | set(R.RESTS) | set(R.FLAGS) | set(R.CLEFS) | set(R.ACC) | set(R.ARTIC) | set(R.DYNAMICS) | set(R.FINGER) | R.OTTAVA | {R.DOT, R.REPEAT_DOT, R.TRIPLET, R.COMMON, R.CUT, R.TRILL, R.MORDENT} | set(range(0xE080, 0xE08A))
print("工具不认识的编码（对照 SMuFL 表逐个弄清）", [(hex(c), n) for c, n in codes.most_common() if c not in known])
print("线条（粗细，方向，长短）", widths.most_common(14)); print("填充形状", shapes.most_common(8))
