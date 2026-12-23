"""由桌面端启动的常驻进程，标准输入输出逐行收发 JSON。

收：{"id": 1, "image": "/路径/页.png"}   识别一张图
    {"id": 2, "pdf": "/路径/谱.pdf"}     直接读制谱软件导出的 PDF，一次给出全部页
发：{"id": 1, "event": "progress", "stage": "staffs", "value": 0.1}
    {"id": 1, "event": "result", "result": {...}}
    {"id": 2, "event": "result", "reading": {"title", "composer", "pages": [result 或 null，…]}}
    {"id": 1, "event": "error", "code": "notAScore" | "notExact" | "failed", "message": "..."}
notExact：这份 PDF 是扫描件或特殊的谱，不能直接读，应改用图像识别。
启动后先发一行 {"event": "ready"}。标准输入关闭就退出，不会在桌面端退出后留下来。
"""

import json
import os
import sys
import traceback


def main() -> None:
    # 真正的标准输出只留给协议；第三方库的 print 全部转到标准错误
    out = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)

    def send(message: dict) -> None:
        out.write(json.dumps(message, ensure_ascii=False) + "\n")
        out.flush()

    send({"event": "ready"})
    for line in sys.stdin:
        if not line.strip():
            continue
        request = json.loads(line)
        rid = request["id"]
        progress = lambda stage, value: send({"id": rid, "event": "progress", "stage": stage, "value": value})
        if "pdf" in request:
            from pm_engine import pdf

            try:
                send({"id": rid, "event": "result", "reading": pdf.read(request["pdf"], progress)})
            except Exception as e:  # noqa: BLE001 读不了不是错误，还有图像识别
                if not isinstance(e, pdf.NotExact):
                    traceback.print_exc()
                send({"id": rid, "event": "error", "code": "notExact", "message": str(e) or type(e).__name__})
            continue
        # 图像识别要载入几个大模型，用到时再载入，直接读 PDF 就不必等
        from pm_engine.recognize import NotAScore, recognize

        try:
            result = recognize(request["image"], progress)
            send({"id": rid, "event": "result", "result": result})
        except NotAScore:
            send({"id": rid, "event": "error", "code": "notAScore", "message": "没有找到五线谱"})
        except Exception as e:  # noqa: BLE001 一页失败不影响后面的页
            traceback.print_exc()
            send({"id": rid, "event": "error", "code": "failed", "message": str(e) or type(e).__name__})


if __name__ == "__main__":
    main()
