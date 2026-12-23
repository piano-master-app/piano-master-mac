"""裁图看原谱。WORK=… crop.py 输出.png 位置…　位置写 页,x,y[,半宽,半高]（PDF 坐标）或 编号:小节"""
import sys, cv2, numpy as np
from ctx import book, page

out, spots, B = [], sys.argv[2:], None
for a in spots:
    if ":" in a:
        import read_pdf, write_xml
        B = B or book(); k, n = map(int, a.split(":")); ms = read_pdf.exercise(k, B[1][k], []); m = ms[write_xml.numbers(ms)[0].index(n)]; st = m.sys["staves"]
        v = [m.sys["pageno"], sum(m.x) / 2, (st[0].top + st[1].bottom) / 2, (m.x[1] - m.x[0]) / 2 + 14, 68]
    else: v = [float(q) for q in a.split(",")]; v += [100, 45][: 5 - len(v)] if len(v) == 3 else []
    im, s = page(int(v[0])); im = cv2.copyMakeBorder(im, 400, 400, 400, 400, cv2.BORDER_CONSTANT, value=(255,) * 3); x, y, w, h = v[1:5]
    c = im[int((y - h) * s) + 400:int((y + h) * s) + 400, int((x - w) * s) + 400:int((x + w) * s) + 400].copy(); cv2.putText(c, a, (4, 14), 0, .45, (0, 0, 255), 1); out.append(c)
H, W = max(c.shape[0] for c in out) + 6, max(c.shape[1] for c in out) + 6; n = max(1, 1500 // W)
out = [cv2.copyMakeBorder(c, 0, H - c.shape[0], 0, W - c.shape[1], cv2.BORDER_CONSTANT, value=(180, 220, 180)) for c in out]; out += [np.full((H, W, 3), 255, np.uint8)] * (-len(out) % n)
cv2.imwrite(sys.argv[1], np.vstack([np.hstack(out[i:i + n]) for i in range(0, len(out), n)]))
