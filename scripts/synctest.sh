#!/bin/bash
# 两端对接测试：启动 Mac 端同步服务（只在本机回环地址，数据放临时目录），再跑安卓仓库里的 InteropTest。
# 用法：scripts/synctest.sh [照片]    给了照片就连识谱一起测
set -uo pipefail
cd "$(dirname "$0")/.."
[ -f local.env ] && . ./local.env
android="${ANDROID_REPO:-../piano-master}"; port=18765
store="$(mktemp -d)"; log=build/synctest.log
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
build/DerivedData.noindex/Build/Products/Debug/PianoMaster.app/Contents/MacOS/PianoMaster -syncserve $port -storeDir "$store" -ApplePersistenceIgnoreState YES -NSApplicationCrashOnExceptions YES > "$log" 2>&1 & pid=$!
trap 'kill $pid 2>/dev/null; wait $pid 2>/dev/null; rm -rf "$store"' EXIT
for _ in $(seq 20); do grep -q 已启动 "$log" && break; sleep 0.3; done
photo=(); [ $# -gt 0 ] && photo=(-PsyncPhoto="$1")
( cd "$android" && ./gradlew :sync:test --tests '*InteropTest*' -PsyncPort=$port ${photo[@]+"${photo[@]}"} --rerun -q 2>&1 | tail -15 )
grep -h '<testsuite \|<failure' "$android"/sync/build/test-results/test/*Interop*.xml | sed -E 's/hostname="[^"]*"//' | cut -c1-400
echo "Mac 端存下的内容：$(find "$store/Library" -type f | wc -l | tr -d ' ') 个文件；local.json 权限 $(stat -f %Lp "$store/local.json")"
grep -vE '^[0-9]{4}-|核对码|已启动' "$log" | head -20
true
