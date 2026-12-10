# Qwen4-35B-A3B-abliterated · 本地部署

在 Mac（Apple Silicon）上跑 [Qwen4-35B-A3B](https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF) 消融版的 llama.cpp 服务，
暴露 OpenAI 兼容接口，任何支持自定义 base_url 的客户端都能接。

本仓库默认参数取自实测机型 **MacBook Pro M1 Pro / 32GB → 128K 上下文、22~25 tok/s**，
其中上下文长度、KV 量化等是**按 32GB 内存算出来的**，换机器需要重调（见下文「按你的机器调」）。

## 快速开始

```bash
git clone <this-repo> model-deploy
cd model-deploy

./scripts/fetch.sh        # 下载模型到 data/（约 34GB，校验 SHA256）
./daemon.sh start         # 启动

./daemon.sh status
```

接口地址 `http://127.0.0.1:47613/v1`，模型名 `qwen4-ablit`。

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

> 默认端口 47613 只是取了个不常被占用的值。若要换端口请注意：
> 小于 `49152`（macOS `net.inet.ip.portrange.first` 默认起点），否则会和随机出站连接抢端口；
> Linux 上对应的安全下限是 `32768` 以下（`net.ipv4.ip_local_port_range` 起点）。

## 性能实测（参考：M1 Pro 32GB）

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

### 参数分两类

**通用，任何机器都建议保留：**

- `jinja = true` —— 用模型的 chat template
- `flash-attn = on` —— KV 量化需要它
- `batch-size / ubatch-size = 512` —— router 子进程默认 2048，Metal 上会直接 OOM
- `lazy-mode = auto` —— PLE 表按需从磁盘读，不常驻内存
- `override-tensor = per_layer_token_embd=CPU` —— 把 11GB 的 PLE 表压到 CPU 侧

**按你的内存算出来的，换机器要重调：**

- `ctx-size` —— 上下文长度，KV 缓存随它线性增长
- `cache-type-k/v` —— KV 量化，`q4_0` 最省、`f16` 质量最好

不想改文件的话，用环境变量覆盖（优先级高于 `models.ini`）：

```bash
CTX=32768 ./daemon.sh start                    # 16GB 机器
CTX=262144 KV=q8_0 ./daemon.sh start           # 64GB+ 机器
KV=f16 ./daemon.sh start                       # 要最高 KV 精度
EXTRA="--threads 8" ./daemon.sh start          # 透传任意 llama-server 参数
```

粗算公式：`ctx` 每增加 1K，`q4_0` 的 KV 约 +16MB（40 层 MoE）。

> **相对路径的坑**：`model` / `mmproj` 是相对路径，基准是**启动时的工作目录**，
> 不是 ini 文件所在目录。`daemon.sh` 第一行 `cd "$(dirname "$0")"` 就是为这个，
> 别删。有了它，你在任何地方调用、文件夹改名挪位置都不会失效。

## 接入客户端

任何支持 OpenAI 兼容接口的客户端都可以，填两项：

| 项 | 值 |
|---|---|
| Base URL | `http://127.0.0.1:47613/v1` |
| Model | `qwen4-ablit` |
| API Key | 随便填（不校验） |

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
