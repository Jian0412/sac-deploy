#!/usr/bin/env bash
#=============================================================================
# LightRAG 一键部署脚本 (Docker Compose 版, 固定配置 / 非交互)
#
# 目标环境: 全新 Ubuntu 22.04 云服务器 (仅自带 Python 3.10, 无任何预装软件)
# 设计原则:
#   - 全自动, 无任何交互提问 (模型配置已拆分到 configure_model.sh)
#   - Docker 与镜像拉取默认全部走阿里云国内源
#   - 部署目录 / 端口 已在下方写死, 如需改动改对应变量即可
#
# 部署完成后, 再运行 configure_model.sh 填入真实的第三方 LLM/Embedding。
#
# 用法:
#   bash deploy_lightrag.sh            # 部署
#   bash deploy_lightrag.sh --uninstall  # 彻底卸载并删除数据
#=============================================================================
set -euo pipefail

# 避免 apt 安装时弹出交互式配置界面 (tzdata 等)
export DEBIAN_FRONTEND=noninteractive

#---------------------------- 固定配置 (改这里即可) ----------------------------
DEPLOY_DIR="/root/lightrag"
PORT_NUM=9621
MIRROR="cn"                         # 固定走阿里云源 (Docker 软件源 + 镜像加速)
IMAGE_REPO="ghcr.io/hkuds/lightrag"
IMAGE_TAG="latest"

# 模型相关默认填占位符(服务可启动); 也可用下方参数在部署时直接指定真实模型, 免去后续重启
LLM_HOST="https://api.openai.com/v1"
LLM_KEY="sk-please-replace-me"
LLM_MODEL="gpt-4o-mini"
EMBED_HOST="https://api.openai.com/v1"
EMBED_KEY="sk-please-replace-me"
EMBED_MODEL="text-embedding-3-large"
EMBED_DIM="1024"

C_GREEN='\033[0;32m'; C_YELLOW='\033[0;33m'; C_RED='\033[0;31m'; C_OFF='\033[0m'
log()  { echo -e "${C_GREEN}[部署]${C_OFF} $*"; }
warn() { echo -e "${C_YELLOW}[警告]${C_OFF} $*"; }
die()  { echo -e "${C_RED}[失败]${C_OFF} $*" >&2; exit 1; }

#---------------------------- 日志 (终端 + 文件双写) ----------------------------
mkdir -p "$DEPLOY_DIR/logs"
LOG_FILE="$DEPLOY_DIR/logs/deploy_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1
log "本脚本所有输出将记录到: $LOG_FILE"

#---------------------------- 参数解析 (仅保留卸载/帮助) ----------------------------
UNINSTALL=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --uninstall) UNINSTALL=1; shift ;;
    --llm-host)     LLM_HOST="$2"; shift 2 ;;
    --llm-key)      LLM_KEY="$2"; shift 2 ;;
    --llm-model)    LLM_MODEL="$2"; shift 2 ;;
    --embed-host)   EMBED_HOST="$2"; shift 2 ;;
    --embed-key)    EMBED_KEY="$2"; shift 2 ;;
    --embed-model)  EMBED_MODEL="$2"; shift 2 ;;
    --embed-dim)    EMBED_DIM="$2"; shift 2 ;;
    -h|--help)   sed -n '2,18p' "$0"; exit 0 ;;
    *) die "未知参数: $1 (可用: --uninstall / --llm-host / --llm-key / --llm-model / --embed-host / --embed-key / --embed-model / --embed-dim / -h)" ;;
  esac
done

#---------------------------- 权限检查 ----------------------------
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "请以 root 用户或先安装 sudo 再运行本脚本"
  SUDO="sudo"
fi

# 卸载分支
if [ "$UNINSTALL" = "1" ]; then
  [ -f "$DEPLOY_DIR/docker-compose.yml" ] || die "未找到 $DEPLOY_DIR 的部署, 无需卸载"
  log "停止并删除容器与数据卷..."
  (cd "$DEPLOY_DIR" && $SUDO docker compose down -v --remove-orphans)
  $SUDO rm -rf "$DEPLOY_DIR"
  log "已彻底卸载 LightRAG (Docker 本体保留)。"
  exit 0
fi

trap 'echo; echo -e "${C_RED}[失败]${C_OFF} 部署中断。可重新运行本脚本继续; 查看日志: cd '"$DEPLOY_DIR"' && docker compose logs' ERR

#---------------------------- 安装 Docker (阿里云源) ----------------------------
install_docker() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    log "检测到 Docker $(docker --version | awk '{print $3}' | tr -d ,), 跳过安装"
    return 0
  fi
  log "安装基础依赖 (ca-certificates/curl)..."
  $SUDO apt-get update -qq
  $SUDO apt-get install -y -qq ca-certificates curl gnupg >/dev/null

  log "使用阿里云软件源安装 Docker..."
  $SUDO install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg \
    | $SUDO gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://mirrors.aliyun.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | $SUDO tee /etc/apt/sources.list.d/docker.list >/dev/null
  $SUDO apt-get update -qq
  $SUDO apt-get install -y -qq \
    docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
  log "Docker 安装完成: $($SUDO docker --version)"
}

configure_hub_mirrors() {
  log "配置 Docker Hub 国内镜像加速..."
  $SUDO mkdir -p /etc/docker
  $SUDO python3 - <<'PY'
import json, os
p = "/etc/docker/daemon.json"
d = {}
if os.path.exists(p):
    try: d = json.load(open(p))
    except Exception: d = {}
cur = d.setdefault("registry-mirrors", [])
for m in ["https://docker.m.daocloud.io", "https://docker.1ms.run"]:
    if m not in cur: cur.append(m)
json.dump(d, open(p, "w"), indent=2)
print("registry-mirrors =", d["registry-mirrors"])
PY
  $SUDO systemctl restart docker
}

gen_key() {
  openssl rand -hex 16 2>/dev/null || python3 -c 'import secrets;print(secrets.token_hex(16))'
}

#------------------------- 生成配置文件 ---------------------------
LRAG_KEY="$(gen_key)"

mkdir -p "$DEPLOY_DIR/data/rag_storage" "$DEPLOY_DIR/data/inputs" "$DEPLOY_DIR/data/prompts"

cat > "$DEPLOY_DIR/.env" <<EOF
#======== 由 deploy_lightrag.sh 自动生成 (模型配置; 如需更换可运行 configure_model.sh) ========
HOST=0.0.0.0
PORT=$PORT_NUM
WEBUI_TITLE='LightRAG'
WEBUI_DESCRIPTION='Simple and Fast Graph Based RAG System'
LOG_LEVEL=INFO

### 访问密钥: 浏览器 WebUI 与 API 均需携带此 Key
LIGHTRAG_API_KEY=$LRAG_KEY
### 公网暴露时收紧白名单: 仅保留健康检查
WHITELIST_PATHS=/health

### LLM 绑定 (OpenAI 兼容接口, 占位符, 待 configure_model.sh 覆盖)
LLM_BINDING=openai
LLM_BINDING_HOST=$LLM_HOST
LLM_BINDING_API_KEY=$LLM_KEY
LLM_MODEL=$LLM_MODEL

### Embedding 绑定 (OpenAI 兼容接口, 占位符, 待 configure_model.sh 覆盖)
EMBEDDING_BINDING=openai
EMBEDDING_BINDING_HOST=$EMBED_HOST
EMBEDDING_BINDING_API_KEY=$EMBED_KEY
EMBEDDING_MODEL=$EMBED_MODEL
EMBEDDING_DIM=$EMBED_DIM
EMBEDDING_TOKEN_LIMIT=8192
EMBEDDING_SEND_DIM=false
EMBEDDING_USE_BASE64=true

RERANK_BINDING=null
EOF
chmod 644 "$DEPLOY_DIR/.env"

cat > "$DEPLOY_DIR/docker-compose.yml" <<EOF
services:
  lightrag:
    image: ${IMAGE_REPO}:${IMAGE_TAG}
    container_name: lightrag
    ports:
      - "${PORT_NUM}:9621"
    volumes:
      - ./data/rag_storage:/app/data/rag_storage
      - ./data/inputs:/app/data/inputs
      - ./data/prompts:/app/data/prompts
      - ./.env:/app/.env
    restart: on-failure
    extra_hosts:
      - "host.docker.internal:host-gateway"
    environment:
      WORKING_DIR: "/app/data/rag_storage"
      INPUT_DIR: "/app/data/inputs"
      PROMPT_DIR: "/app/data/prompts"
      HOST: "0.0.0.0"
      PORT: "9621"
    healthcheck:
      test: ["CMD-SHELL", "python -c \"import urllib.request as u;u.urlopen('http://127.0.0.1:9621/health',timeout=5)\""]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 40s
EOF

#------------------------- 主流程 ---------------------------------
log "目标环境检查: $(. /etc/os-release && echo "$PRETTY_NAME"), $(nproc) 核 / $(free -h | awk '/Mem/{print $2}') 内存"

FREE_GB=$(( $(df -BG --output=size / | tail -1 | tr -dc '0-9') ))
[ "$FREE_GB" -lt 10 ] && warn "根分区仅剩 ${FREE_GB}GB, LightRAG 镜像约 2GB, 可能空间不足!"

install_docker
configure_hub_mirrors

# 防火墙放行 (若 ufw 启用)
if command -v ufw >/dev/null 2>&1 && $SUDO ufw status 2>/dev/null | grep -q "Status: active"; then
  $SUDO ufw allow "$PORT_NUM/tcp" >/dev/null && log "ufw 已放行端口 $PORT_NUM"
fi

log "拉取镜像 $IMAGE_REPO:$IMAGE_TAG (首次约 1-3 分钟)..."
($SUDO docker compose -f "$DEPLOY_DIR/docker-compose.yml" pull) || \
  warn "镜像拉取报错, 若为网络原因可重试"
log "启动服务..."
($SUDO docker compose -f "$DEPLOY_DIR/docker-compose.yml" up -d)

#------------------------- 健康检查 -------------------------------
log "等待服务就绪..."
ok=0
for i in $(seq 1 60); do
  if curl -fsS --max-time 3 "http://127.0.0.1:$PORT_NUM/health" >/dev/null 2>&1; then ok=1; break; fi
  sleep 2
done
[ "$ok" = "1" ] || { $SUDO docker logs --tail 30 lightrag 2>&1 | sed 's/^/    /'; die "服务未在预期时间就绪, 请根据上方日志排查"; }

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if [ "$LLM_KEY" = "sk-please-replace-me" ] || [ -z "$LLM_KEY" ]; then
  MODEL_HINT="模型为占位符, 暂不能查询 (可跑 configure_model.sh 配置, 或重装时加 --llm-key/--llm-model/--embed-model)"
else
  MODEL_HINT="模型已在部署时配置: LLM=$LLM_MODEL / Embedding=$EMBED_MODEL (无需再重启)"
fi
cat <<EOF

==========================================================
  ✔ LightRAG 部署成功! ($MODEL_HINT)
----------------------------------------------------------
  WebUI : http://${IP:-<服务器IP>}:${PORT_NUM}/webui/
  API   : http://${IP:-<服务器IP>}:${PORT_NUM}
  访问密钥(LIGHTRAG_API_KEY): $LRAG_KEY
  部署目录: $DEPLOY_DIR
----------------------------------------------------------
  下一步: 配置真实第三方模型
    bash configure_model.sh -y \\
        --llm-host https://api.siliconflow.cn/v1 \\
        --llm-key sk-xxxx --llm-model deepseek-chat \\
        --embed-model BAAI/bge-m3
----------------------------------------------------------
   1. 云控制台安全组需放行 TCP $PORT_NUM 端口
   2. 打开 WebUI 后, 在设置中粘贴上面的访问密钥即可使用
   3. 上传文档放入: $DEPLOY_DIR/data/inputs/
==========================================================
EOF
printf 'URL=http://%s:%s\nLIGHTRAG_API_KEY=%s\n' "$IP" "$PORT_NUM" "$LRAG_KEY" > "$DEPLOY_DIR/CREDENTIALS.txt"
chmod 600 "$DEPLOY_DIR/CREDENTIALS.txt"
