#!/bin/bash
# 装好开发用的识谱引擎：Python 环境、依赖、模型。可以重复运行。需要 Python 3.12 以上，或装有 uv。
set -euo pipefail
cd "$(dirname "$0")/.."
py=engine/.venv/bin/python
if command -v uv >/dev/null; then
    [ -x "$py" ] || uv venv -q --python 3.13 engine/.venv
    uv pip install -q --python "$py" -e "engine[dev]"
else
    [ -x "$py" ] || "${PYTHON:-python3}" -m venv engine/.venv
    "$py" -m pip install -q -e "engine[dev]"
fi
scripts/get-models.sh
# homr 只在自己的目录里找模型，链接过去，不用存两份
site="$("$py" -c 'import importlib.util, os; print(os.path.dirname(importlib.util.find_spec("homr").origin))')"
while read -r _ file; do mkdir -p "$site/$(dirname "$file")"; ln -sfn "$PWD/engine/models/$file" "$site/$file"; done < engine/models.sha256
echo "装好了。确认一下：cd engine && .venv/bin/python -m pytest -q"
