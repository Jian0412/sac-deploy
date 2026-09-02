# sac-deploy — LightRAG 一键部署脚本

在全新的 Linux 服务器上一键部署 [LightRAG Server](https://github.com/HKUDS/LightRAG),包含 Miniconda 安装、Python 环境、服务配置与启动。

**默认模型接入**(均可在运行时通过环境变量覆盖):

| 组件 | 服务商 | 模型 | 接入点 |
|---|---|---|---|
| LLM | 华为 ModelArts MaaS | `glm-5.1` | `https://api-ap-southeast-1.modelarts-maas.com/openai/v1` |
| Embedding | SiliconFlow | `BAAI/bge-m3`(1024 维) | `https://api.siliconflow.cn/v1` |

## 快速开始

```bash
git clone https://github.com/Jian0412/sac-deploy.git
cd sac-deploy
bash install-lightrag.sh
# 按提示输入两个 API Key:
#   LLM_API_KEY        —— ModelArts MaaS 密钥
#   EMBEDDING_API_KEY  —— SiliconFlow 密钥(sk-...)
```

安装完成后服务自动启动,WebUI 地址为 `http://<服务器IP>:9621`(需在云安全组放行 9621 端口)。

> 前置要求:Linux x86_64 / aarch64、root 权限、可访问外网。

## 脚本做了什么

1. 下载 LightRAG 官方 `.env` 配置模板,替换模型接入项并写入 API Key
2. 安装 Miniconda(清华镜像,自动识别 x86_64/aarch64),配置 conda 频道
3. 创建 conda 环境 `lightRAG`(Python 3.12),安装 `lightrag-hku[api]`
4. 在当前目录前台启动 `lightrag-server`

## 环境变量(可选覆盖)

| 变量 | 默认值 | 说明 |
|---|---|---|
| `LLM_BINDING_HOST` | MAAS 新加坡区 | LLM 接入点(OpenAI 兼容) |
| `LLM_MODEL` | `glm-5.1` | LLM 模型名 |
| `LLM_API_KEY` | 交互输入 | LLM 服务商密钥 |
| `EMBEDDING_BINDING_HOST` | `https://api.siliconflow.cn/v1` | Embedding 接入点 |
| `EMBEDDING_MODEL` | `BAAI/bge-m3` | Embedding 模型名 |
| `EMBEDDING_DIM` | `1024` | 向量维度,**必须与模型匹配,建库后不可更改** |
| `EMBEDDING_API_KEY` | 交互输入 | Embedding 服务商密钥 |
| `MAX_ASYNC` | `8` | LLM 最大并发,按服务商 RPM 配额调整 |
| `MAX_PARALLEL_INSERT` | `3` | 并行处理的文档数 |
| `MAX_GLEANING` | `0` | 实体补抽轮数;0 可省约 60% 输出 token |
| `LLM_TIMEOUT` | `600` | LLM 调用超时(秒),防止 worker 超时报错 |

示例(非交互运行):

```bash
LLM_API_KEY=xxx EMBEDDING_API_KEY=sk-xxx bash install-lightrag.sh
```

## 日常管理

```bash
# 查看日志(nohup 方式启动时)
tail -f ~/install.log

# 停止服务
pkill -f lightrag-server

# 再次启动
source ~/miniconda3/etc/profile.d/conda.sh && conda activate lightRAG
cd ~ && lightrag-server
```

## 建库成本与调优

LightRAG 建库是对每个文档分块后调用 LLM 做实体/关系抽取,属于**重度 token 消耗**任务(单个中等大小 PDF 约 30~60 万 token)。省钱要点:

- `MAX_GLEANING=0`(脚本默认已设):关闭补抽,输出 token 大幅下降
- `ENABLE_LLM_CACHE=true`(模板默认已开):重复处理相同 chunk 不再计费
- 不要反复删除重传同一文档;换 LLM 模型会使响应缓存失效
- 按服务商限流调整 `MAX_ASYNC`,过低浪费配额、过高触发 429 重试反而更烧钱

## 常见问题(踩过的坑)

| 现象 | 原因与解决 |
|---|---|
| `KeyError: 'OPENAI_API_KEY'` | `.env` 里没有 LLM key。注意官方 `.env` 模板**末尾无换行符**,脚本已处理 |
| Embedding 报 `404 APIG.0101` | Embedding 接入点路径与 LLM 不同(如 MAAS 的 embeddings 不在 `/openai/v1` 下),需单独配置 `EMBEDDING_BINDING_HOST` |
| `InvalidResponseError: empty content` | 部分思考模型(如 glm-5.2)只返回 `reasoning_content` 不返回正文,LightRAG 会判定为空响应;换非思考模型或有正文输出的模型 |
| `Worker execution timeout after 480s` | 并发过高导致服务商排队,降低 `MAX_ASYNC` 或调大 `LLM_TIMEOUT` |
| `RateLimitError` | 触发限流,降低 `MAX_ASYNC` / `MAX_PARALLEL_INSERT` |
| 换了 Embedding 模型后报维度错误 | 删除 `rag_storage/` 目录重新入库 |

## 卸载

```bash
pkill -f lightrag-server
rm -rf ~/miniconda3 ~/.condarc ~/.conda ~/.env ~/rag_storage ~/inputs ~/lightrag.log
for f in ~/.bashrc ~/.bash_profile ~/.profile ~/.zshrc; do
  [ -f "$f" ] && sed -i '/# >>> conda initialize >>>/,/# <<< conda initialize <<</d' "$f"
done
```
