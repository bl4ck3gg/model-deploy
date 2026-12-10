# Qwen4-35B-A3B-abliterated · 本地部署

在 Mac（Apple Silicon）上跑 [Qwen4-35B-A3B](https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF) 消融版的 llama.cpp 服务，
OpenAI 兼容接口，可直接喂给 Pi / pi-web-ui / 任何 OpenAI 客户端。

实测机型：**MacBook Pro M1 Pro / 32GB** → 128K 上下文，**22~25 tok/s**。

## 快速开始

```bash
git clone <this-repo> model-deploy
cd model-deploy

./scripts/fetch.sh        # 下载模型到 data/（约 34GB，校验 SHA256）
./daemon.sh start         # 启动

./daemon.sh status
```

需要在 [pi](https://pi.dev) 里用的话，把 `models.json` 里的 `local` provider 填进 `~/.pi/agent/models.json`，模型名 `local/qwen4-ablit`。

## daemon.sh

```bash
./daemon.sh start      # 启动，等 health 就绪才返回
./daemon.sh stop       # 停止
./daemon.sh restart    # 重启
./daemon.sh status     # 状态（含模型是否已加载、上下文大小）
./daemon.sh logs       # 跟踪日志
./daemon.sh fg         # 前台跑，Ctrl+C 退出
./daemon.sh            # 不带参数 = status
PORT=50000 ./daemon.sh start    # 换端口
```

服务默认 `http://127.0.0.1:47613/v1`，只监听本机。

> 端口 47613 是刻意选的：macOS 的 `net.inet.ip.portrange.first = 49152`，
> 49152 以上会被随机出站连接占用，所以必须取在它下面，同时避开 ollama 的 11434。

## 性能实测（M1 Pro 32GB）

| 上下文 | KV 量化 | 速度 | 说明 |
|---|---|---|---|
| 32K | f16 | 25.8 tok/s | |
| 64K | q8_0 | 22.4 tok/s | KV 精度最好 |
| **128K** | **q4_0** | **22~25 tok/s** | **默认** |
| 192K | q4_0 | 10.8 tok/s | 开始挤内存 |
| 256K | q4_0 | 4.2 tok/s | 需把 KV 挪到主机内存 |

上限卡在 **Metal wired limit**（32GB 机器默认约 24GB）：模型占 22GB，只剩 ~2GB 给 KV。
128K + q4_0 刚好塞进去，q8_0 就 OOM。

### 为什么是 Mac

32GB **统一内存**可以整块当显存用 —— 这是这台机器能跑 35B-A3B 的根本原因。
同价位的 PC 显卡只有 8~12GB 显存，22GB 的模型装不下，只能退回 CPU 推理，
速度掉到个位数 tok/s。Mac 没有这块独立的显存墙，代价是要跟系统抢内存
（所以有 wired limit 这个天花板）。

## 文件结构

```
model-deploy/
├── daemon.sh             启动/停止/状态
├── models.ini            llama.cpp router preset（模型参数都在这）
├── models.json.example   Pi provider 配置样例
├── scripts/
│   ├── fetch.sh          下载模型 + 二进制（带 SHA256 校验）
│   └── dl.sh             并发分块下载器（fetch.sh 调用它）
├── data/                 模型文件（gitignore，约 34GB）
│   ├── Qwen4-...00001-of-00002.gguf   22G  主体
│   ├── Qwen4-...00002-of-00002.gguf   11G  PLE n-gram 表
│   └── mmproj-BF16.gguf              861M  视觉
├── bin/                  llama.cpp b13132（gitignore，43M）
└── SHA256SUMS.txt        上游全量校验和
```

## 改参数

编辑 `models.ini`，改完 `./daemon.sh restart`：

```ini
[*]                       # 所有模型共用
jinja = true
n-gpu-layers = 999
flash-attn = on
batch-size = 512
ubatch-size = 512

[qwen4-ablit]             # 段名，请求里的 model 字段用这个
model = data/Qwen4-...-00001-of-00002.gguf
mmproj = data/mmproj-BF16.gguf
ctx-size = 131072
cache-type-k = q4_0
cache-type-v = q4_0
lazy-mode = auto
override-tensor = per_layer_token_embd=CPU
```

### 四个不能删的参数

删了直接跑不起来或 OOM：

- `override-tensor = per_layer_token_embd=CPU` —— 11GB PLE 表压到 CPU 侧
- `lazy-mode = auto` —— PLE 表按需从 SSD 读，不常驻内存
- `cache-type-k/v = q4_0` —— 128K 的 KV 必须量化，q8_0 会 OOM
- `batch-size = 512` —— router 子进程默认 2048，会把 Metal 打爆

> **相对路径的坑**：`model` / `mmproj` 是相对路径，基准是**启动时的工作目录**，
> 不是 ini 文件所在目录。`daemon.sh` 第一行 `cd "$(dirname "$0")"` 就是为这个，
> 别删。有了它，你在任何地方调用、文件夹改名挪位置都不会失效。

## 下载与代理

模型走 **hf-mirror.com**（huggingface.co 在国内不通）。
llama.cpp 二进制在 GitHub，被墙时用代理：

```bash
DL_PROXY=socks5://127.0.0.1:1080 ./scripts/fetch.sh --bin
```

只下载二进制 / 只校验：

```bash
./scripts/fetch.sh --bin
./scripts/fetch.sh --check
```

`dl.sh` 是并发分块下载器，16 块约 10-11 MB/s（单连接只有 2.4 MB/s）。

> **分块数必须与上次一致**。改变块数会让已下载的 part 文件错位，
> 只能整个重下。`fetch.sh` 里每个文件的分块数是固定的。

## API

```
POST /v1/chat/completions    推理，返回含 reasoning_content
GET  /models                 模型状态
POST /models/load            {"model":"qwen4-ablit"}
GET  /health
```

```bash
curl http://127.0.0.1:47613/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen4-ablit","messages":[{"role":"user","content":"你好"}],"max_tokens":512}'
```

## 想更长

```bash
sudo sysctl iogpu.wired_limit_mb=28672
```

再试 256K。代价：系统只剩约 3GB 余量，其他应用会疯狂 swap，重启后失效。

更大的上下文本质上要更多内存。64GB / 128GB 的 Mac 可以直接把 `ctx-size`
往上调，不需要这套 sysctl 折腾。

## 来源

- 模型：[`SC117/Qwen4-35B-A3B-abliterated-UD-GGUF`](https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF)
  消融版仅改动 L8–L33 的 78 个 residual write projection，834/912 个张量与官方版逐字节相同
- 量化：UD-Q4_K_M（unsloth dynamic）
- 二进制：llama.cpp `b13132`（commit `756aea708`）
