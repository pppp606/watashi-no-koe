#!/bin/sh
# ロック解除を待って両アプリを入れ、変換し、保存した声を別アプリから標準APIで読む。使い方: KOE_DEVICE=<UDID> scripts/check-saved-voices.sh
set -eu
cd "$(dirname "$0")/.."
OUT="device-results/ext-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUT"
put() { xcrun devicectl device install app --device "$KOE_DEVICE" "$1/Build/Products/Release-iphoneos/$2.app" >> "$OUT/install.txt" 2>&1; }
n=0
until xcrun devicectl device info lockState --device "$KOE_DEVICE" 2>/dev/null | grep -q 'passcodeRequired: false' \
  && put "${KOE_BUILD:-build/dd-full}" WatashiNoKoeFull && put build/dd-caller KoeCaller; do
  n=$((n + 1)); [ $n -lt 180 ] || { echo "ロックが解除されなかった"; exit 1; }; sleep 5
done
echo "インストール済み"
scripts/device-run.sh setup irodori > "$OUT/setup.txt" 2>&1 || true; grep -a KOE-END "$OUT/setup.txt" || true
sleep 5
scripts/call-device.sh list > "$OUT/list.txt" 2>&1 || true
grep -a '^CALLER ' "$OUT/list.txt" | sed 's/^CALLER //' | tr -d '\r' | tr ',' '\n' | tee "$OUT/voices.txt"
grep -o 'local\.watashi\.koe\.irodori\.local.*\.voice\..*' "$OUT/voices.txt" > "$OUT/ids.txt" || echo "保存した声が一覧にない"
while read -r id; do
  for t in long short; do scripts/call-device.sh "$id" -text $t -count 1 < /dev/null 2>&1 | grep -aE '^CALLER |Locked' || true; done
done < "$OUT/ids.txt"
scripts/pull-ext.sh "$OUT"; echo "結果: $OUT"
