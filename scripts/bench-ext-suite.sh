#!/bin/sh
# 拡張の連続計測だけをやり直す。使い方: KOE_DEVICE=<UDID> scripts/bench-ext-suite.sh
set -eu
cd "$(dirname "$0")/.."
OUT="device-results/ext-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
for m in irodori; do
  n=0
  until scripts/call-device.sh local.watashi.koe.$m.voice -text all -count 10 -cancel YES > "$OUT/$m.txt" 2>&1; grep -q 'CALLER' "$OUT/$m.txt"; do
    n=$((n + 1)); [ $n -lt 30 ] || { echo "呼べない: $m"; exit 1; }; sleep 10
  done
  echo "$m: $(grep -c ' ok \| cancelled ' "$OUT/$m.txt") / 32"; sleep 3
done
scripts/pull-ext.sh "$OUT"; echo "結果: $OUT"
