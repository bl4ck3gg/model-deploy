#!/bin/bash
# 并发分块下载 hf-mirror 文件：追加式续传（不会在重试时截断已有数据）
# 用法: dl.sh <url> <outfile> [连接数]
set -u

# 跨平台取文件大小：macOS 用 stat -f%z，Linux 用 stat -c%s
fsize() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1" 2>/dev/null || echo 0; }
URL="$1"; OUT="$2"; N="${3:-8}"
TOTAL=$(curl -sfIL "$URL" 2>/dev/null | grep -i '^content-length' | tail -1 | tr -d '\r' | awk '{print $2}')
[ -z "$TOTAL" ] && { echo "无法获取大小"; exit 1; }
echo "总大小: $TOTAL bytes ($(echo "scale=2;$TOTAL/1073741824" | bc) GB), 分 $N 块"

CHUNK=$(( (TOTAL + N - 1) / N ))
PARTDIR="${OUT}.parts"; mkdir -p "$PARTDIR"

for i in $(seq 0 $((N-1))); do
  S=$((i*CHUNK)); E=$((S+CHUNK-1)); [ $E -ge $TOTAL ] && E=$((TOTAL-1))
  WANT=$((E-S+1))
  P="$PARTDIR/p$(printf %02d $i)"
  [ -f "$P" ] || : > "$P"
  (
    for try in $(seq 1 200); do
      HAVE=$(fsize "$P")
      [ "$HAVE" -ge "$WANT" ] && break
      curl -sfL --max-time 600 -r $((S+HAVE))-$E "$URL" >> "$P" || sleep 2
    done
    CUR=$(fsize "$P")
    if [ "$CUR" -gt "$WANT" ]; then
      # 超出说明服务端忽略了 range 返回整文件，报错
      echo "!! p$i 超出期望 $CUR > $WANT" >&2
    fi
  ) &
  while [ "$(jobs -rp | wc -l)" -ge "$N" ]; do sleep 1; done
done
wait

echo "合并..."
: > "$OUT"
cat "$PARTDIR"/p* > "$OUT"
GOT=$(fsize "$OUT")
if [ "$GOT" -ne "$TOTAL" ]; then echo "!! 大小不符: $GOT != $TOTAL"; exit 2; fi
echo "OK $OUT ($(echo "scale=2;$GOT/1073741824" | bc) GB)"
rm -rf "$PARTDIR"
