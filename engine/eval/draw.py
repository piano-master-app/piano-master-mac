"""画出引擎看到的东西：去透字后的图、符头（绿）、找到的数字和它配给了哪个音。用法: draw.py 图片 输出.png"""

import contextlib
import io
import os
import sys
import tempfile

import cv2
import numpy as np

from pm_engine import fingering, recognize as r
from pm_engine.clean import clean


def main() -> None:
    gray = clean(cv2.imread(sys.argv[1]))
    out = cv2.cvtColor(gray, cv2.COLOR_GRAY2BGR)
    with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
        path = os.path.join(folder, "p.png")
        cv2.imwrite(path, gray)
        try:
            root, staffs, digits = r._homr(path, gray, lambda *_: None)
        except Exception as e:  # noqa: BLE001
            root, staffs, digits = None, [], []
            print(type(e).__name__, e, file=sys.__stdout__)
    if root is not None:
        notes = r._notes(root)
        r._match(notes, staffs)
        for s in staffs:
            for x, t, b in zip(s.xs, s.tops, s.bottoms, strict=True):
                cv2.circle(out, (int(x), int(t)), 1, (255, 120, 0), -1)
                cv2.circle(out, (int(x), int(b)), 1, (255, 120, 0), -1)
            for h in s.heads:
                cv2.circle(out, (int(h.x), int(h.y)), 4, (0, 170, 0) if h.note is not None else (0, 0, 255), 2)
        for note, d in fingering.assign(digits):
            p = (int(d.x), int(d.y))
            cv2.rectangle(out, (int(d.x - d.w / 2), int(d.y - d.h / 2)), (int(d.x + d.w / 2), int(d.y + d.h / 2)), (200, 0, 200), 1)
            cv2.putText(out, str(d.value), (p[0] + 8, p[1] - 4), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (200, 0, 200), 1, cv2.LINE_AA)
            if (h := notes[note].head) is not None:
                cv2.line(out, p, (int(h.x), int(h.y)), (200, 0, 200), 1)
    cv2.imwrite(sys.argv[2], np.clip(out, 0, 255))


if __name__ == "__main__":
    main()
