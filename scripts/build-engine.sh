#!/bin/bash
# 组装可以随程序分发的识谱引擎：独立的 Python + 依赖 + 模型，放在 build/engine。
# 正式版编译时整个复制进 PianoMaster.app/Contents/Resources/engine，运行时不依赖机器上的任何环境。
# 前提：engine/models 里已有模型文件（来源见 engine/README.md）。
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"; out="$root/build/engine"

echo "==> 校验模型"
( cd engine/models && shasum -a 256 -c "$root/engine/models.sha256" --quiet )

echo "==> 独立的 Python（uv 提供的可移动版本；pyenv 编译的版本写死了路径，不能搬走）"
uv python install --quiet --managed-python 3.13
python="$(uv python find --managed-python 3.13)"
source="$(cd "$(dirname "$(readlink -f "$python")")/.." && pwd)"
rm -rf "$out"; mkdir -p "$out"
cp -R "$source" "$out/python"
chmod -R u+w "$out/python"
rm -f "$out/python/lib/python3.13/EXTERNALLY-MANAGED"

echo "==> 依赖"
# 不装 rapidocr（读曲名用系统自带的文字识别）和只供类型检查的包，用占位模块代替
overrides="$(mktemp)"; trap 'rm -f "$overrides"' EXIT
printf 'rapidocr ; python_version < "3"\ntypes-Pillow ; python_version < "3"\n' > "$overrides"
uv pip install --quiet --python "$out/python/bin/python3" --link-mode copy --override "$overrides" ./engine
site="$out/python/lib/python3.13/site-packages"
cp -R engine/stubs/rapidocr "$site/"
while read -r _ file; do mkdir -p "$site/homr/$(dirname "$file")"; cp "engine/models/$file" "$site/homr/$file"; done < engine/models.sha256

echo "==> 去掉用不到的部分"
lib="$out/python/lib"
rm -rf "$out/python/include" "$out/python/share" "$lib"/pkgconfig "$lib"/tcl* "$lib"/tk* "$lib"/itcl* "$lib"/thread* "$lib"/libtcl* "$lib"/libtk* \
    "$lib"/python3.13/{test,idlelib,tkinter,turtledemo,ensurepip,lib2to3,pydoc_data} "$lib"/python3.13/config-* "$lib"/python3.13/lib-dynload/_tkinter* \
    "$site"/pip "$site"/pip-* "$site"/onnxruntime/{tools,transformers,quantization,datasets}
find "$out/python/bin" -mindepth 1 ! -name 'python3' ! -name 'python3.13' -delete
find "$out" -type d \( -name tests -o -name __pycache__ \) -prune -exec rm -rf {} +
# 预先编译好；按内容校验，复制后时间变了也不会重新编译（否则会改动已签名的程序包）
"$out/python/bin/python3" -I -m compileall -q --invalidation-mode unchecked-hash "$lib/python3.13" || true

echo "==> 换个位置试运行（断开与本机环境的联系）"
try="$(mktemp -d)"; trap 'rm -rf "$try" "$overrides"' EXIT
cp -R "$out/python" "$try/python"
engine/.venv/bin/python engine/synth/make.py "$try" --count 1 --seed 5
echo "{\"id\": 1, \"image\": \"$try/0000.jpg\"}" | env -i PATH=/usr/bin:/bin HOME="$try" "$try/python/bin/python3" -I -B -m pm_engine.worker 2>"$try/err" >"$try/out" || { tail -5 "$try/err"; exit 1; }
grep -q '"event": "result"' "$try/out" || { tail -5 "$try/err"; echo "引擎没有给出结果"; exit 1; }
du -sh "$out" | awk '{print "完成，大小 " $1}'
