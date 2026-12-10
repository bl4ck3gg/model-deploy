#!/bin/bash
# ═══════════════════════════════════════════════════════════════════
#  下载模型与二进制到 data/ 和 bin/
#
#  ./scripts/fetch.sh            下载模型（缺什么下什么）
#  ./scripts/fetch.sh --bin      只下载 llama.cpp 二进制
#  ./scripts/fetch.sh --check    只校验已有文件，不下载
#  ./scripts/fetch.sh --all      全部（模型 + 二进制）
#
#  镜像：hf-mirror.com（huggingface.co 在国内被墙）
#  需要：curl, tar（sha256 校验会自动选 shasum 或 sha256sum）
# ═══════════════════════════════════════════════════════════════════
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

REPO="SC117/Qwen4-35B-A3B-abliterated-UD-GGUF"
MIRROR="${HF_MIRROR:-https://hf-mirror.com}"
BASE="$MIRROR/$REPO/resolve/main"

LLAMA_BUILD="b13132"
LLAMA_REPO="ggml-org/llama.cpp"

# 自动识别平台。上游资产命名（b13132 实测）：
#   macOS  llama-bXXXXX-bin-macos-arm64.tar.gz / -macos-x64.tar.gz
#   Linux  llama-bXXXXX-bin-ubuntu-x64.tar.gz  / -ubuntu-arm64.tar.gz
#   加速版  -ubuntu-cuda-13.5-x64 / -ubuntu-rocm-10.0-x64 / -ubuntu-sycl-fp16-x64
# 用 VARIANT 覆盖，例如： VARIANT=cuda-13.5-x64 ./scripts/fetch.sh --bin
detect_platform() {
  local os arch
  os=$(uname -s); arch=$(uname -m)
  case "$os" in
    Darwin)
      case "$arch" in arm64|aarch64) echo "macos-arm64" ;; *) echo "macos-x64" ;; esac ;;
    Linux)
      case "$arch" in
        x86_64|amd64)  echo "ubuntu-${VARIANT:-x64}" ;;
        aarch64|arm64) echo "ubuntu-${VARIANT:-arm64}" ;;
        *) echo "" ;;
      esac ;;
    *) echo "" ;;
  esac
}
PLATFORM="${PLATFORM:-$(detect_platform)}"
[ -n "$PLATFORM" ] || die "不支持的系统：$(uname -s) $(uname -m)"
LLAMA_FILE="llama-${LLAMA_BUILD}-bin-${PLATFORM}.tar.gz"
LLAMA_URL="https://github.com/$LLAMA_REPO/releases/download/$LLAMA_BUILD/$LLAMA_FILE"
PROXY="${DL_PROXY:-}"          # 例：socks5://127.0.0.1:1080（github 被墙时用）

# 分片文件 → 分块数（分块数必须与上次一致，否则续传会错位）
MODEL_FILES=(
  "UD-Q4_K_M/Qwen4-35B-A3B-abliterated-UD-Q4_K_M-00001-of-00002.gguf|16"
  "UD-Q4_K_M/Qwen4-35B-A3B-abliterated-UD-Q4_K_M-00002-of-00002.gguf|8"
  "mmproj-BF16.gguf|4"
)

die() { echo "✗ $*" >&2; exit 1; }
mkdir -p data bin

# SHA256SUMS.txt 里路径带目录前缀，例如 "UD-Q4_K_M/Foo.gguf"，
# 所以按「路径以 /<basename> 结尾」或「整字段相等」来匹配。
# 跨平台 SHA256：macOS 有 shasum，Linux 有 sha256sum
sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'; fi
}

sha_of() { awk -v f="$1" '($2==f) || ($2 ~ "/" f "$") {print $1; exit}' SHA256SUMS.txt 2>/dev/null; }

verify() {   # verify <file> <expected-sha>
  local f="$1" want="$2" got
  [ -f "$f" ] || return 1
  got=$(sha256 "$f")
  [ "$got" = "$want" ]
}

fetch_model() {  # fetch_model <repo-path> <chunks>
  local rp="$1" n="$2" out="data/$(basename "$1")" want
  want=$(sha_of "$(basename "$rp")")

  if verify "$out" "$want"; then
    echo "✓ $(basename "$out")  已存在且校验通过"
    return 0
  fi

  echo "↓ $(basename "$out")  (分 $n 块)"
  ./scripts/dl.sh "$BASE/$rp" "$out" "$n" || die "下载失败: $rp"

  if [ -n "$want" ]; then
    verify "$out" "$want" || die "SHA256 不符: $(basename "$out")"
    echo "✓ SHA256 通过"
  else
    echo "! SHA256SUMS.txt 里没有这个文件，跳过校验"
  fi
}

fetch_bin() {
  if [ -x "bin/llama-server" ]; then
    echo "✓ bin/llama-server  已存在  ($(./bin/llama-server --version 2>&1 | head -1))"
    return 0
  fi
  echo "↓ llama.cpp $LLAMA_BUILD  (~17M)"
  local tmp; tmp=$(mktemp -d)
  # 注意 set -u：空数组直接展开 "${pc[@]}" 会报 unbound variable，用 ${pc[@]+...} 包裹
  local pc=()
  [ -n "$PROXY" ] && pc=(--proxy "$PROXY")
  curl -fL --progress-bar ${pc[@]+"${pc[@]}"} -o "$tmp/l.tar.gz" "$LLAMA_URL" \
    || die "下载失败：$LLAMA_FILE
   github 被墙时用 DL_PROXY=socks5://127.0.0.1:1080
   想看有哪些资产：gh release view $LLAMA_BUILD -R $LLAMA_REPO"
  tar -xzf "$tmp/l.tar.gz" -C "$tmp" || die "解压失败"
  local d; d=$(find "$tmp" -maxdepth 1 -type d -name 'llama-*' | head -1)
  [ -n "$d" ] || d="$tmp"
  cp -R "$d"/* bin/
  chmod +x bin/llama-server bin/llama-* 2>/dev/null
  rm -rf "$tmp"
  echo "✓ bin/ 就绪"
}

check_all() {
  local ok=1
  for entry in "${MODEL_FILES[@]}"; do
    local rp="${entry%|*}" f="data/$(basename "${entry%|*}")" want
    want=$(sha_of "$(basename "$rp")")
    if verify "$f" "$want"; then echo "✓ $(basename "$f")"
    else echo "✗ $(basename "$f")  缺失或不符"; ok=0; fi
  done
  [ -x bin/llama-server ] && echo "✓ bin/llama-server" || { echo "✗ bin/llama-server"; ok=0; }
  return $((1-ok))
}

case "${1:-}" in
  --check) check_all; exit $? ;;
  --bin)   fetch_bin ;;
  --all)   fetch_bin; for e in "${MODEL_FILES[@]}"; do fetch_model "${e%|*}" "${e#*|}"; done ;;
  "")      for e in "${MODEL_FILES[@]}"; do fetch_model "${e%|*}" "${e#*|}"; done ;;
  *)       echo "用法: ./scripts/fetch.sh [--check|--bin|--all]"; exit 1 ;;
esac

echo
echo "完成。启动： ./daemon.sh start"
