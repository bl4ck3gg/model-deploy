#!/bin/bash
# ═══════════════════════════════════════════════════════════════════
#  Qwen4-35B-A3B-abliterated (UD-Q4_K_M)  ·  llama.cpp 本地服务
#  上下文、KV 量化等参数见 models.ini（按你的内存调）
#
#  ./daemon.sh start | stop | restart | status | logs | fg
# ═══════════════════════════════════════════════════════════════════
set -uo pipefail

# 必须切到脚本所在目录：models.ini 里的模型路径是相对路径，
# 基准是「启动时的工作目录」，换个目录启动就会 failed to load model。
cd "$(dirname "$0")" || exit 1

# 端口可换。默认 47613 只是取了个不常见的值：避开 8080/11434 这类常被占用的，
# 且小于 49152（Linux 的 ip_local_port_range 与 macOS 的 ip.portrange.first 默认起点）。
PORT="${PORT:-47613}"
PIDFILE="$PWD/.daemon.pid"
LOG="$PWD/server.log"
BIN="$PWD/bin/llama-server"
ARGS=(--models-preset models.ini --models-autoload --jinja
      --host 127.0.0.1 --port "$PORT" --no-webui)

# ── 机器相关参数：环境变量优先，覆盖 models.ini 里的值 ──────────────
# 这些是「按内存/显存算出来的」，不该写死在仓库里。
#   CTX=32768                上下文长度
#   KV=f16                   KV 量化（f16 / q8_0 / q4_0）
#   NGL=999                  卸载到 GPU 的层数
#   EXTRA="--threads 8"      透传任意 llama-server 参数
[ -n "${CTX:-}" ] && ARGS+=(-c "$CTX")
[ -n "${KV:-}" ]  && ARGS+=(-ctk "$KV" -ctv "$KV")
[ -n "${NGL:-}" ] && ARGS+=(-ngl "$NGL")
# shellcheck disable=SC2206
[ -n "${EXTRA:-}" ] && ARGS+=($EXTRA)

die() { echo "✗ $*" >&2; exit 1; }
pid()  { [ -f "$PIDFILE" ] && cat "$PIDFILE" 2>/dev/null; }
alive() { local p; p=$(pid); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }

# ── start ─────────────────────────────────────────────────────────
start() {
  alive && die "已经在跑  pid $(pid)   →  ./daemon.sh restart"
  [ -x "$BIN" ] || die "找不到 bin/llama-server（文件夹不完整？）"
  [ -f models.ini ] || die "找不到 models.ini"
  ls data/Qwen4-*-of-*.gguf >/dev/null 2>&1 || die "找不到 data/Qwen4-*-of-*.gguf（先跑 ./scripts/fetch.sh）"

  if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    die "端口 $PORT 被占用：$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN | awk 'NR==2{print $1}')"
  fi

  printf "启动中"
  nohup "$BIN" "${ARGS[@]}" > "$LOG" 2>&1 &
  echo $! > "$PIDFILE"

  for _ in $(seq 60); do
    curl -s -m 1 "http://127.0.0.1:$PORT/health" 2>/dev/null | grep -q ok && break
    printf "."; sleep 0.5
  done
  echo

  if alive; then
    echo "● 已启动  pid $(pid)"
    echo "   地址  http://127.0.0.1:$PORT/v1"
    echo "   模型  qwen4-ablit    （API 里 model 字段用这个）"
    echo "   首次请求加载模型，约 5 秒"
  else
    rm -f "$PIDFILE"
    die "启动失败，看 $LOG"
  fi
}

# ── stop ──────────────────────────────────────────────────────────
stop() {
  if alive; then
    kill "$(pid)" 2>/dev/null
    printf "停止中"
    for _ in $(seq 30); do alive || break; printf "."; sleep 0.5; done
    alive && kill -9 "$(pid)" 2>/dev/null
    echo; echo "● 已停止"
  else
    pkill -f 'llama-server.*--models-preset' 2>/dev/null && echo "● 已停止" || echo "○ 本来就没在跑"
  fi
  rm -f "$PIDFILE"
}

# ── status ────────────────────────────────────────────────────────
status() {
  if alive; then
    echo "● 运行中  pid $(pid)  →  http://127.0.0.1:$PORT"
    curl -s -m 3 "http://127.0.0.1:$PORT/models" 2>/dev/null | python3 -c "
import json,sys
try:
    for m in json.load(sys.stdin)['data']:
        ctx = next((a[i+1] for a in [m['status'].get('args',[])] for i,x in enumerate(a) if x=='--ctx-size'),'?')
        print(f\"   {m['id']}  [{m['status']['value']}]  ctx={ctx}\")
except Exception: print('   (服务无响应)')
"
  else
    echo "○ 未运行"
  fi
}

# ── main ──────────────────────────────────────────────────────────
case "${1:-}" in
  start)   start ;;
  stop)    stop ;;
  restart) stop; echo; start ;;
  status)  status ;;
  logs)    tail -f "$LOG" ;;
  fg)      echo "前台运行  http://127.0.0.1:$PORT   （Ctrl+C 退出）"; exec "$BIN" "${ARGS[@]}" ;;
  "")      status ;;
  *)       echo "用法: ./daemon.sh {start|stop|restart|status|logs|fg}"; exit 1 ;;
esac
