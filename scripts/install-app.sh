#!/bin/sh
# ロック解除を待って build/dd-full のアプリを入れ、変換と、声の保存の確認まで行う。使い方: KOE_DEVICE=<UDID> scripts/install-app.sh
set -eu
cd "$(dirname "$0")/.."
LOG=build/install-app.log; : > $LOG
APP=build/dd-full/Build/Products/Release-iphoneos/WatashiNoKoeFull.app
n=0
until xcrun devicectl device info lockState --device "$KOE_DEVICE" 2>/dev/null | grep -q 'passcodeRequired: false' \
  && xcrun devicectl device install app --device "$KOE_DEVICE" "$APP" >> $LOG 2>&1; do
  n=$((n + 1)); [ $n -lt 180 ] || { echo "ロックが解除されなかった"; exit 1; }; sleep 5
done
echo "インストール済み"
for step in setup voice; do
  scripts/device-run.sh $step irodori > build/install-$step.txt 2>&1 || true
  echo "$step: $(grep -aE 'KOE-END|KOE-VOICE|Locked' build/install-$step.txt | cut -c1-200 | tr '\n' ' ')"
done
