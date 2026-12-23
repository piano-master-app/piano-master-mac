"""识谱引擎独立读每一页，当第二双眼睛。WORK=… ocr.py 份数 第几份（从 0 起）；读过的页跳过，可以随时中断再跑"""
import contextlib, io, json, sys, time
from ctx import REPO, TRACE, WORK, page
sys.path[:0] = [str(REPO / "engine")]
from pm_engine.recognize import recognize

n, i = map(int, sys.argv[1:3]); (WORK / "ocr").mkdir(exist_ok=True)
for p in range(1, TRACE.read_text(encoding="utf-8", errors="replace").count("<page ") + 1):
    f = WORK / f"ocr/{p:02d}.json"
    if p % n != i or f.exists(): continue
    page(p, 220); t = time.time()
    try:
        with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()): r = recognize(str(WORK / f"pages/p220-{p}.png"))
    except Exception as e: print(p, "失败", type(e).__name__, e, flush=True); continue
    f.write_text(json.dumps(r, ensure_ascii=False, default=float)); print(p, round(time.time() - t), "秒", len(r["notes"]), "个音", flush=True)
