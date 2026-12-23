#!/bin/bash
# 单元测试：曲谱逻辑（Swift）和识谱引擎（Python）并行跑。
# PM_SAMPLES=<目录> 时另外检查那里的真实 .mxl 都能原样读写。
set -uo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
( cd engine && .venv/bin/python -m pytest -q 2>&1 | tail -15 ) & py=$!
TEST_RUNNER_PM_SAMPLES="${PM_SAMPLES:-}" xcodebuild -project PianoMaster.xcodeproj -scheme ScoreKit -configuration Debug \
    -derivedDataPath build/DerivedData test 2>&1 | grep -E "error:|failed \(|passed \(|skipped \(|TEST |Executed"
swift=$?
wait $py; engine=$?
[ $swift -eq 0 ] && [ $engine -eq 0 ]
