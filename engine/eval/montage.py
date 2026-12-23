"""把几张截图拼成一张，便于一起查看。用法: montage.py 输出.png 列数 单张宽 图片…"""
import sys, cv2, numpy as np
out, cols, w, *files = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), *sys.argv[4:]
tiles = []
for f in files:
    a = cv2.imread(f); a = cv2.resize(a, (w, round(a.shape[0] * w / a.shape[1])), interpolation=cv2.INTER_AREA); tiles.append(cv2.copyMakeBorder(a, 3, 3, 3, 3, cv2.BORDER_CONSTANT, value=(120, 120, 120)))
rows = []
for i in range(0, len(tiles), cols):
    r = tiles[i:i + cols]; h = max(t.shape[0] for t in r)
    r = [cv2.copyMakeBorder(t, 0, h - t.shape[0], 0, 0, cv2.BORDER_CONSTANT, value=(120, 120, 120)) for t in r] + [np.full((h, w + 6, 3), 120, np.uint8)] * (cols - len(r))
    rows.append(np.hstack(r))
cv2.imwrite(out, np.vstack(rows))
