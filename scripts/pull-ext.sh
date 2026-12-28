#!/bin/sh
# 拡張と呼び出し側の記録を、それぞれのプロセスの領域から取り出す。使い方: scripts/pull-ext.sh <出力先>
set -eu
mkdir -p "$1"
get() { xcrun devicectl device copy from --device "${KOE_DEVICE:?}" --domain-type appDataContainer --domain-identifier "$1" --source "$2" --destination "$3" >/dev/null 2>&1 || echo "$3 なし"; }
for m in irodori; do get local.watashi.koe.$m "Library/Application Support/Koe/results/ext-$m.jsonl" "$1/ext-$m.jsonl"; done
get local.watashi.koecaller Documents/caller.jsonl "$1/caller.jsonl"
