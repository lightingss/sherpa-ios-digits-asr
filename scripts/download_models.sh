#!/usr/bin/env bash
# 下载 9x9 同款中文数字模型（全部来自 sherpa-onnx 官方 GitHub Release；模型不进 git）
#   Models/streaming/   sherpa-onnx-streaming-zipformer-multi-zh-hans-int8-2023-12-13  (~62 MB)
#   Models/offline/     sherpa-onnx-paraformer-zh-small-2024-03-09                    (~78 MB)
#   Models/hotwords.txt 数字热词（一…十，仓库自带 hotwords.txt 复制而来）
#
# 用法：scripts/download_models.sh [目标目录，默认 <repo>/Models]
# 需要代理时：https_proxy=http://127.0.0.1:7890 scripts/download_models.sh

set -euo pipefail
cd "$(dirname "$0")/.."

DEST="${1:-Models}"
TMP="$DEST/.download"
BASE="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"
STREAMING_TAR="sherpa-onnx-streaming-zipformer-multi-zh-hans-int8-2023-12-13.tar.bz2"
OFFLINE_TAR="sherpa-onnx-paraformer-zh-small-2024-03-09.tar.bz2"

mkdir -p "$TMP"

fetch() { # $1 = 文件名
  if [ -f "$TMP/$1" ]; then echo "已缓存 $1"; return; fi
  echo "下载 $1 …"
  curl -fL --retry 3 --retry-delay 2 -o "$TMP/$1.part" "$BASE/$1"
  mv "$TMP/$1.part" "$TMP/$1"
}

extract() { # $1 = tar 文件名, $2 = 目标目录
  echo "解压 $1 → $2"
  rm -rf "$2" && mkdir -p "$2"
  tar -xjf "$TMP/$1" -C "$2" --strip-components=1
}

fetch "$STREAMING_TAR"
fetch "$OFFLINE_TAR"
extract "$STREAMING_TAR" "$DEST/streaming"
extract "$OFFLINE_TAR" "$DEST/offline"
cp hotwords.txt "$DEST/hotwords.txt"
rm -rf "$TMP"

echo
echo "完成："
du -sh "$DEST/streaming" "$DEST/offline"
ls "$DEST/streaming" "$DEST/offline"
