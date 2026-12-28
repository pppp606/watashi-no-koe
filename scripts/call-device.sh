#!/bin/sh
# 呼び出し用アプリから標準APIで声を呼ぶ。使い方: scripts/call-device.sh list | <声の識別子> [-text short|numbers|long|all] [-count N] [-cancel YES] [-background YES]
set -eu
xcrun devicectl device process launch --device "${KOE_DEVICE:?}" --terminate-existing --console -- local.watashi.koecaller -auto "$@"
