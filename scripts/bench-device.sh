#!/bin/sh
# 通常アプリの基準計測を続けて実行し、結果を device-results/ に取り出す
#   変換 → 初回×3（毎回プロセスを作り直し、モデルを交互に） → 連続計測（モデルごとに新しいプロセス）
# iPhone はロックを解除し、充電しながら置いておく。ロック中・接続切れなら戻るまで待つ（1項目につき最大10分）
set -eu
cd "$(dirname "$0")/.."
: "${KOE_DEVICE:?KOE_DEVICE に端末の UDID を指定}"
# 端末側の試行は app.jsonl にも残る
STAMP=$(date +%Y%m%d-%H%M%S); OUT=device-results/$STAMP; mkdir -p "$OUT"
run() {
  n=0
  while :; do
    # 終了コードはアプリの exit。失敗も記録に残して次へ進む
    scripts/device-run.sh "$@" > "$OUT/$1-$2-$(date +%H%M%S).txt" 2>&1 || true
    last=$(ls -t "$OUT"/*.txt | head -1)
    # 起動できていれば、結果がどうであれやり直さない（失敗を隠さない）
    grep -q 'Launched application' "$last" && break
    [ $n -gt 0 ] || { echo "待機中: $(grep -aoE 'Locked|connection to this device could not be established' "$last" | head -1)"; }
    rm "$last"; n=$((n + 1)); [ $n -le 60 ] || { echo "端末を使えない"; exit 1; }
    sleep 10
  done
  echo "$* : $(grep -a 'KOE-END' "$last" || echo '終了の記録なし')"
}
for m in irodori; do run setup $m; done
for i in 1 2 3; do for m in irodori; do run cold $m; sleep 3; done; done
for m in irodori; do run suite $m; sleep 10; done
xcrun devicectl device copy from --device "$KOE_DEVICE" --domain-type appDataContainer --domain-identifier local.watashi.koe \
  --source "Library/Application Support/Koe/results/app.jsonl" --destination "$OUT/app.jsonl" >/dev/null
echo "結果: $OUT/app.jsonl"
