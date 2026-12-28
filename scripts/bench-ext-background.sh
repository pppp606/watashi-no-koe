#!/bin/sh
# 画面を消した状態での計測。ロックを確認できる間だけ要求を出す。声は VOICES で選ぶ。
# ロックを1回解除して置いておく。自動ロックで画面が消えると始まる。使い方: KOE_DEVICE=<UDID> scripts/bench-ext-background.sh
set -eu
cd "$(dirname "$0")/.."
OUT="device-results/ext-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
APP=build/dd-full/Build/Products/Release-iphoneos/KoeCaller.app
n=0
until xcrun devicectl device info lockState --device "$KOE_DEVICE" 2>/dev/null | grep -q 'passcodeRequired: false' \
  && xcrun devicectl device install app --device "$KOE_DEVICE" "$APP" > "$OUT/install.txt" 2>&1; do
  n=$((n + 1)); [ $n -lt 180 ] || { echo "ロックが解除されなかった"; exit 1; }; sleep 5
done
echo "インストール済み"
jetsam() { xcrun devicectl device info files --device "$KOE_DEVICE" --domain-type systemCrashLogs 2>/dev/null | grep -oE 'JetsamEvent[^ ]*' | sort; }
jetsam > "$OUT/jetsam-before.txt" || true
scripts/call-device.sh "${VOICES:-local.watashi.koe.irodori.voice}" -count 3 -background YES > "$OUT/bg.txt" 2>&1 || true
grep -a CALLER "$OUT/bg.txt" || true
jetsam > "$OUT/jetsam-after.txt" || true
echo "新しいJetsamEvent: $(comm -13 "$OUT/jetsam-before.txt" "$OUT/jetsam-after.txt" | wc -l | tr -d ' ') 件"
scripts/pull-ext.sh "$OUT"; echo "結果: $OUT"
