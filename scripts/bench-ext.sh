#!/bin/sh
# 別アプリから拡張の声を呼んで計測する（変換 → 入れ直し直後の1回 → 初回×3 → 3文×10回 → 停止と再開）。使い方: KOE_DEVICE=<UDID> scripts/bench-ext.sh
set -eu
cd "$(dirname "$0")/.."
OUT="device-results/ext-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
call() {
  n=0
  until scripts/call-device.sh "$@" > "$OUT/last.txt" 2>&1; grep -q CALLER-END "$OUT/last.txt"; do
    n=$((n + 1)); [ $n -lt 30 ] || { echo "呼べない: $*"; exit 1; }
    grep -aoE 'Locked|error [0-9]+' "$OUT/last.txt" | head -1; sleep 10
  done
  cat "$OUT/last.txt" >> "$OUT/calls.txt"; echo "$*: $(grep -ac ' ok \| cancelled ' "$OUT/last.txt") 件"
}
for m in irodori; do
  scripts/device-run.sh setup $m > "$OUT/setup-$m.txt" 2>&1 || true
  grep -a KOE-END "$OUT/setup-$m.txt" || echo "setup $m 失敗"
  v=local.watashi.koe.$m.voice
  for t in short numbers long; do call $v -text $t -count 1; done
  for i in 1 2 3; do sleep 3; call $v -text short -count 1; done
  sleep 3; call $v -text all -count 10 -cancel YES
done
scripts/pull-ext.sh "$OUT"
echo "結果: $OUT"
