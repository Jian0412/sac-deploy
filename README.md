# SAC 课堂 · LightRAG 一键部署

本仓库提供两个脚本，用于在全新 Ubuntu 22.04 服务器上一键部署 [LightRAG](https://github.com/HKUDS/LightRAG)（基于图结构的 RAG 系统），并配置第三方大模型。

## 脚本说明

| 脚本 | 作用 |
|------|------|
| `deploy_lightrag.sh`  | 安装 Docker（阿里云源）+ 拉起 LightRAG 服务（WebUI 可访问）。模型先填占位符。 |
| `configure_model.sh` | 部署完成后，配置/更换第三方 LLM 与 Embedding 模型（OpenAI 兼容接口）。 |

> 所有模型配置写在 `/root/lightrag/.env`，改完重启即可生效，无需重装。

## 快速开始

### 1. 部署（在目标服务器以 root 执行）

```bash
cd ~
wget -O deploy_lightrag.sh https://raw.githubusercontent.com/Jian0412/sac-deploy/main/deploy_lightrag.sh
bash deploy_lightrag.sh
```

完成后会打印：
- WebUI 地址：`http://<服务器IP>:9621/webui/`
- 访问密钥 `LIGHTRAG_API_KEY`（也存于 `/root/lightrag/CREDENTIALS.txt`）

> 外部访问需：云安全组放行 TCP 9621；若在 WebUI 使用，填入上面的密钥。

**部署时直接指定模型（推荐，一次启动即用，无需重启）**：
```bash
bash deploy_lightrag.sh \
  --llm-host https://dashscope.aliyuncs.com/compatible-mode/v1 \
  --llm-key sk-你的百炼key --llm-model qwen3.7-flash \
  --embed-model text-embedding-v3 --embed-dim 1024
```
所有 `--llm-*` / `--embed-*` 参数均为可选；不传则先用占位符启动，再用 `configure_model.sh` 配置（该方式会改 `.env` 并自动重启容器）。

### 2. 配置第三方模型

```bash
cd ~
wget -O configure_model.sh https://raw.githubusercontent.com/Jian0412/sac-deploy/main/configure_model.sh
bash configure_model.sh -y \
  --llm-host https://api.siliconflow.cn/v1 \
  --llm-key sk-你的key \
  --llm-model deepseek-chat \
  --embed-model BAAI/bge-m3
```

常用模型端点（均为 OpenAI 兼容接口）：

| 厂商 | host | 示例模型 |
|------|------|----------|
| SiliconFlow | `https://api.siliconflow.cn/v1` | `deepseek-chat` / `BAAI/bge-m3` |
| 阿里云百炼 | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus` / `text-embedding-v3` |
| DeepSeek | `https://api.deepseek.com/v1` | `deepseek-chat` |
| Moonshot | `https://api.moonshot.cn/v1` | `moonshot-v1-8k` |

## 关于 Embedding 向量维度

每段文本经 Embedding 模型会变成一串固定长度的数字（向量），这个长度就是**向量维度**。
向量数据库需要提前知道它来建索引，因此必须和模型真实维度一致，否则入库/检索会报 `dimension mismatch`。

本脚本的 `configure_model.sh` **默认按 1024 处理**（适用于 `bge-m3`、百炼 `text-embedding-v3/v4` 等）。
若你使用的模型不是 1024 维，请加 `--embed-dim` 显式指定，例如：

- OpenAI `text-embedding-3-large` → `--embed-dim 3072`
- OpenAI `text-embedding-3-small` / `ada-002` → `--embed-dim 1536`
- `BAAI/bge-m3` → `--embed-dim 1024`

若服务报维度不匹配，重新运行 `configure_model.sh` 并带上正确的 `--embed-dim` 即可（无需重装）。

## 日志与排查

- 部署日志：`/root/lightrag/logs/deploy_*.log`
- 配置日志：`/root/lightrag/logs/configure_*.log`
- 查看最新日志：
  ```bash
  ls -t /root/lightrag/logs/ | head -1 | xargs -I{} tail -40 /root/lightrag/logs/{}
  ```

## 常用运维命令

```bash
cd /root/lightrag
docker compose ps          # 状态
docker compose logs -f     # 实时日志
docker compose restart     # 重启
docker compose down        # 停止 (数据保留)
bash deploy_lightrag.sh --uninstall   # 彻底卸载并删除数据
```
