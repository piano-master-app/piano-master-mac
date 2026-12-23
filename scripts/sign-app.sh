#!/bin/bash
# 用 Developer ID 签名整个程序包：先签引擎里的每个动态库和 Python，最后签外层。
# 团队编号写在 local.env 的 SIGN_TEAM。用法：scripts/sign-app.sh 程序包.app
set -euo pipefail
app="$1"; cd "$(dirname "$0")/.."; [ -f local.env ] && . ./local.env
: "${SIGN_TEAM:?在 local.env 里写 SIGN_TEAM=<开发者团队编号>}"
id="$(security find-identity -v -p codesigning | sed -n "s/.*\([0-9A-F]\{40\}\) \"Developer ID Application: .*(${SIGN_TEAM})\"/\1/p" | head -1)"
[ -n "$id" ] || { echo "钥匙串里没有 ${SIGN_TEAM} 的 Developer ID Application 证书"; exit 1; }
sign=(codesign --force --options runtime --timestamp -s "$id")
list="$(mktemp)"; todo="$(mktemp)"; trap 'rm -f "$list" "$todo"' EXIT
# 签好的标准：这个团队签的、开了强化运行时、带时间戳
good() { local d; d="$(codesign -dvv "$1" 2>&1)"; [[ "$d" == *"TeamIdentifier=${SIGN_TEAM}"* && "$d" == *"(runtime)"* && "$d" == *"Timestamp="* ]]; }
# 签名单里还没签好的。苹果的时间戳服务偶尔不响应，所以多试几轮
sign_all() {
    local round f
    for round in 1 2 3 4 5; do
        : > "$todo"; while IFS= read -r -d '' f; do good "$f" || printf '%s\0' "$f" >> "$todo"; done < "$1"
        [ -s "$todo" ] || return 0
        [ "$round" = 1 ] || { echo "还有 $(tr -cd '\0' < "$todo" | wc -c | tr -d ' ') 个没签好，重试"; sleep $((round * 3)); }
        xargs -0 -n 6 -P 4 "${sign[@]}" < "$todo" 2>&1 | grep -v "replacing existing signature" || true
    done
    while IFS= read -r -d '' f; do good "$f" || { echo "没签好：$f"; return 1; }; done < "$1"
}
# 只有原生代码要签；脚本和模型由外层签名一起保护
find "$app/Contents/Resources/engine" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 | while IFS= read -r -d '' f; do
    case "$(head -c 4 "$f" | xxd -p)" in cffaedfe|cafebabe|cafebabf) printf '%s\0' "$f";; esac
done > "$list"
echo "引擎里的原生代码：$(tr -cd '\0' < "$list" | wc -c | tr -d ' ') 个"
sign_all "$list"
# 外层总要重签，里面的内容变了
"${sign[@]}" "$app" 2>&1 | grep -v "replacing existing signature" || true
printf '%s\0' "$app" > "$list"; sign_all "$list"
codesign --verify --deep --strict "$app"
echo "签名完成"
