#!/bin/sh
# iPhone 上で自動計測を1回実行する（デバッガなし）。端末のロックは解除しておく
# 使い方: scripts/device-run.sh setup|cold|suite irodori [追加の起動引数]
set -eu
AUTO=$1; MODEL=$2; shift 2
DEVICE=${KOE_DEVICE:?KOE_DEVICE に端末の UDID を指定（xcrun devicectl list devices）}
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing --console \
  -- local.watashi.koe -auto "$AUTO" -benchModel "$MODEL" "$@"
