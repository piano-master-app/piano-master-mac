"""左原谱、右重排。WORK=… compare.py 输出.png 编号…　（--original 只要原谱，写讲解时通读用）"""
import sys, cv2, numpy as np
from ctx import book, page
import read_pdf, write_xml

W, only = 900, "--original" in sys.argv; args = [a for a in sys.argv[1:] if a[0] != "-"]; _, found = book(); rows = []
pad = lambda i, h, w: cv2.copyMakeBorder(i, 0, h - i.shape[0], 0, w - i.shape[1], cv2.BORDER_CONSTANT, value=(255,) * 3)


def original(k):
    r = []
    for s in found[k]: im, z = page(s["pageno"]); r.append(im[int(max(0, s["staves"][0].top - 36) * z):int((s["staves"][1].bottom + 30) * z), int(18 * z):int(592 * z)])
    w = max(i.shape[1] for i in r); a = np.vstack([pad(i, i.shape[0], w) for i in r]); return cv2.resize(a, (W, a.shape[0] * W // a.shape[1]), interpolation=cv2.INTER_AREA)


def engraved(k):
    import resvg_py, verovio
    verovio.enableLog(verovio.LOG_ERROR); t = verovio.toolkit()
    t.setOptions(dict(pageWidth=2100, pageHeight=20000, adjustPageHeight=True, scale=40, header="none", footer="none", svgViewBox=True, font="Bravura", pageMarginLeft=30, pageMarginRight=30))
    assert t.loadData(write_xml.write(k, read_pdf.exercise(k, found[k], []), str(k), "", 90, "")[0]), k
    return np.vstack([cv2.imdecode(np.frombuffer(bytes(resvg_py.svg_to_bytes(svg_string=t.renderToSVG(i + 1), width=W, background="white")), np.uint8), 1) for i in range(t.getPageCount())])


for k in map(int, args[1:]):
    a = original(k); cv2.putText(a, str(k), (4, 24), 0, .8, (0, 0, 255), 2)
    if not only: b = engraved(k); h = max(a.shape[0], b.shape[0]); a = np.hstack([pad(a, h, W + 4), np.full((h, 3, 3), (0, 0, 255), np.uint8), pad(b, h, W + 4)])
    rows.append(cv2.copyMakeBorder(a, 0, 8, 0, 0, cv2.BORDER_CONSTANT, value=(180, 220, 180)))
if only:  # 两栏，省地方
    cols, h = [[], []], [0, 0]
    for r in rows: c = h.index(min(h)); cols[c].append(r); h[c] += r.shape[0]
    cv2.imwrite(args[0], np.hstack([pad(np.vstack(c), max(h), W + 6) for c in cols if c]))
else: cv2.imwrite(args[0], np.vstack(rows))
