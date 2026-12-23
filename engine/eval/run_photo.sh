#!/bin/bash
# 真实照片及其变差版本（拍歪、透视、变暗、模糊、缩小、强压缩），分两份并行。用法: eval/run_photo.sh 标准答案.json 图片…
set -euo pipefail
cd "$(dirname "$0")/.."
truth="$1"; shift
half=$(( ($# + 1) / 2 ))
.venv/bin/python eval/score.py "$truth" "${@:1:half}" 2>/dev/null &
.venv/bin/python eval/score.py "$truth" "${@:half+1}" 2>/dev/null &
wait
