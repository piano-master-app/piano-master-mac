"""各脚本共用：找到仓库、读谱工具和工作目录。工作目录用环境变量 WORK 指定，里面有 source/*.pdf 和 all.xml。"""
import os, sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
READER = REPO / "tools/czerny599"  # 读谱工具，各本书共用
WORK = Path(os.environ.get("WORK") or sys.exit("先设 WORK=<工作目录>，例如 WORK=build/czerny599")).resolve()
TRACE = WORK / "all.xml"
sys.path[:0] = [str(READER)]


def pdf(): return next(WORK.glob("source/*.pdf"), None) or sys.exit(f"{WORK}/source 里没有 PDF")


def book():
    from read_pdf import read_book
    return read_book(str(TRACE))


def page(n, dpi=170, cache={}):
    """第 n 页的图片。"""
    import subprocess, cv2
    f = WORK / f"pages/p{dpi}-{n}.png"
    if n not in cache:
        if not f.exists():
            f.parent.mkdir(exist_ok=True)
            subprocess.run(["pdftoppm", "-r", str(dpi), "-png", "-f", str(n), "-l", str(n), "-singlefile", str(pdf()), str(f.with_suffix(""))], check=True)
        cache[n] = cv2.imread(str(f))
    return cache[n], dpi / 72
