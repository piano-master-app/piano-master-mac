#!/bin/bash
# 两端各用真实代码导入一次课包，再比较要弹的音是否逐个相同。check_import.sh 课包.pmcourse
set -uo pipefail
P="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; MAC="$(cd "$(dirname "$0")/../../../.." && pwd)"; [ -f "$MAC/local.env" ] && . "$MAC/local.env"; ANDROID="$(cd "$MAC" && cd "${ANDROID_REPO:-../piano-master}" && pwd)" || exit 1; D="$(dirname "$P")"
rm -f "$D"/played-android.txt "$D"/played-mac.txt
(cd "$ANDROID" && ./gradlew -q :score:test --tests "*CourseFileTest*" -PcourseFile="$P" 2>&1 | grep -E "^e:|FAILED|小节号|重叠|超出" | head) &
(cd "$MAC" && xcodegen generate >/dev/null && TEST_RUNNER_PM_COURSE_FILE="$P" xcodebuild -project PianoMaster.xcodeproj -scheme ScoreKit -configuration Debug -derivedDataPath build/DerivedData -only-testing:PracticeKitTests/CourseTests/testCourseFile test 2>&1 | grep -E "swift:[0-9]+:[0-9]+: error|passed \(|failed \(|手势：") &
wait; wc -l "$D"/played-*.txt; cmp "$D/played-android.txt" "$D/played-mac.txt" && echo 两端一致
