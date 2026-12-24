#!/bin/bash
# 单元测试：曲谱、同步、练习逻辑（Swift）和识谱引擎（Python）并行跑。
# PM_SAMPLES=<目录> 时另外检查那里的真实 .mxl 都能原样读写。
# PM_COURSE_FILE=<课包> 时另外检查这个课包。
# PM_REAL_SCORES=<目录> 时另外用真实曲谱核对练习逻辑，需先按 docs/practice-content.md 导出安卓端的结果。
set -uo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
( cd engine && .venv/bin/python -m pytest -q 2>&1 | tail -15 ) & py=$!
TEST_RUNNER_PM_SAMPLES="${PM_SAMPLES:-}" TEST_RUNNER_PM_COURSE_FILE="${PM_COURSE_FILE:-}" TEST_RUNNER_PM_REAL_SCORES="${PM_REAL_SCORES:-}" xcodebuild -project PianoMaster.xcodeproj -scheme ScoreKit -configuration Debug \
    -derivedDataPath build/DerivedData.noindex test 2>&1 | grep -E "error:|failed \(|passed \(|skipped \(|TEST |Executed"
swift=$?
wait $py; engine=$?
[ $swift -eq 0 ] && [ $engine -eq 0 ]
