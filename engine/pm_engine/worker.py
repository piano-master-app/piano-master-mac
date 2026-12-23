"""由桌面端启动的常驻进程，标准输入输出逐行收发 JSON。

收：{"id": 1, "image": "/路径/页.png"}
发：{"id": 1, "event": "progress", "stage": "staffs", "value": 0.1}
    {"id": 1, "event": "result", "result": {...}}
    {"id": 1, "event": "error", "code": "notAScore" | "failed", "message": "..."}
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

    from pm_engine.recognize import NotAScore, recognize

    send({"event": "ready"})
    for line in sys.stdin:
        if not line.strip():
            continue
        request = json.loads(line)
        rid = request["id"]
        try:
            result = recognize(request["image"], lambda stage, value: send({"id": rid, "event": "progress", "stage": stage, "value": value}))
            send({"id": rid, "event": "result", "result": result})
        except NotAScore:
            send({"id": rid, "event": "error", "code": "notAScore", "message": "没有找到五线谱"})
        except Exception as e:  # noqa: BLE001 一页失败不影响后面的页
            traceback.print_exc()
            send({"id": rid, "event": "error", "code": "failed", "message": str(e) or type(e).__name__})


if __name__ == "__main__":
    main()
