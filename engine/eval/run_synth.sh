#!/bin/bash
# 分三份并行跑，最后合计。用法: eval/run_synth.sh 目录 [题数]
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$1"; n="${2:-12}"; part=$(( (n + 2) / 3 ))
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
for i in 0 1 2; do
    .venv/bin/python eval/run_synth.py "$dir" $((i * part)) $((i * part + part)) > "$out/$i" 2>/dev/null &
done
wait
cat "$out"/* | grep -v '^SUM' || true
cat "$out"/* | awk '/^SUM/ { for (i = 2; i <= NF; i += 4) { w[$i] += $(i+1); g[$i] += $(i+2); h[$i] += $(i+3) } }
    END { for (k in w) printf "合计 %s  认对 %d/%d  多认 %d  F1 %.1f%%\n", k, h[k], w[k], g[k] - h[k], 200 * h[k] / (w[k] + g[k]) }'
