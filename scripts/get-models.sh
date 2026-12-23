#!/bin/bash
# 下载识谱模型到 engine/models 并核对，已有的跳过。模型来自 homr 的发布页，许可 CC BY-SA 4.0。
set -euo pipefail
cd "$(dirname "$0")/../engine"
base="https://github.com/liebharc/homr/releases/download/onnx_checkpoints"
sum() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
while read -r want file; do
    if [ -f "models/$file" ] && [ "$(sum "models/$file")" = "$want" ]; then echo "已有 $file"; continue; fi
    name="$(basename "$file" .onnx)"; tmp="$(mktemp -d)"
    echo "下载 $name"
    curl -fL --retry 3 -sS -o "$tmp/m.zip" "$base/$name.zip"
    unzip -q -o "$tmp/m.zip" -d "$tmp"; found="$(find "$tmp" -name "*.onnx" | head -1)"
    [ -n "$found" ] && [ "$(sum "$found")" = "$want" ] || { echo "校验不符：$file"; rm -rf "$tmp"; exit 1; }
    mkdir -p "models/$(dirname "$file")"; mv "$found" "models/$file"; rm -rf "$tmp"
done < models.sha256
echo "模型齐了"
