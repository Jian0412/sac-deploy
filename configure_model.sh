#!/usr/bin/env bash
#=============================================================================
# LightRAG 模型配置脚本 (第三方 LLM / Embedding)
#
# 适用场景: 已用 deploy_lightrag.sh 部署完成后, 再配置/更换第三方模型。
#   因为模型配置全部写在 $DEPLOY_DIR/.env 中并挂载进容器,
#   所以 "先部署 -> 后配置模型" 完全可行: 本脚本改写 .env 后重启容器即可。
#
# 用法:
#   交互式:  bash configure_model.sh
#            bash configure_model.sh --dir ~/lightrag
#   免交互:  bash configure_model.sh -y \
#               --llm-host https://api.siliconflow.cn/v1 \
#               --llm-key sk-xxxx \
#               --llm-model deepseek-chat \
#               --embed-model BAAI/bge-m3
#
# 说明:
#   - 仅支持 OpenAI 兼容接口 (DeepSeek / SiliconFlow / Moonshot / Qwen 等)
  #   - Embedding 维度默认 1024; 若报维度不匹配, 请用 --embed-dim 指定模型真实维度
#   - 不处理 Reranker (保持部署时的 RERANK_BINDING 不变)
#=============================================================================
set -euo pipefail

#---------------------------- 默认配置 ----------------------------
DEPLOY_DIR="$HOME/lightrag"
ASSUME_YES=0

LLM_HOST=""
LLM_KEY=""
LLM_MODEL=""
EMBED_HOST=""
EMBED_KEY=""
EMBED_MODEL=""
EMBED_DIM=""

C_GREEN='\033[0;32m'; C_YELLOW='\033[0;33m'; C_RED='\033[0;31m'; C_OFF='\033[0m'
log()  { echo -e "${C_GREEN}[配置]${C_OFF} $*"; }
warn() { echo -e "${C_YELLOW}[警告]${C_OFF} $*"; }
die()  { echo -e "${C_RED}[失败]${C_OFF} $*" >&2; exit 1; }

#---------------------------- 日志 (终端 + 文件双写) ----------------------------
mkdir -p "$DEPLOY_DIR/logs"
LOG_FILE="$DEPLOY_DIR/logs/configure_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1
log "本脚本所有输出将记录到: $LOG_FILE"

usage() { sed -n '2,30p' "$0"; exit 0; }

#---------------------------- 参数解析 ----------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)       ASSUME_YES=1; shift ;;
    --dir)          DEPLOY_DIR="$2"; shift 2 ;;
    --llm-host)     LLM_HOST="$2"; shift 2 ;;
    --llm-key)      LLM_KEY="$2"; shift 2 ;;
    --llm-model)    LLM_MODEL="$2"; shift 2 ;;
    --embed-host)   EMBED_HOST="$2"; shift 2 ;;
    --embed-key)    EMBED_KEY="$2"; shift 2 ;;
    --embed-model)  EMBED_MODEL="$2"; shift 2 ;;
    --embed-dim)    EMBED_DIM="$2"; shift 2 ;;
    -h|--help)      usage ;;
    *) die "未知参数: $1 (使用 -h 查看帮助)" ;;
  esac
done

#---------------------------- 权限检查 ----------------------------
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "请以 root 用户或先安装 sudo 再运行本脚本"
  SUDO="sudo"
fi

# 必须先部署
[ -f "$DEPLOY_DIR/.env" ] || die "未找到 $DEPLOY_DIR/.env, 请先运行 deploy_lightrag.sh 完成部署"
[ -f "$DEPLOY_DIR/docker-compose.yml" ] || die "未找到 $DEPLOY_DIR/docker-compose.yml, 请先完成部署"

#---------------------------- 工具函数 ----------------------------
ask() { # ask <变量名> <提示语> [默认值]
  local __var="$1" __prompt="$2" __def="${3:-}" ans=""
  [ -n "${!__var}" ] && return 0
  if [ "$ASSUME_YES" = "1" ] || [ ! -t 0 ]; then
    printf -v "$__var" '%s' "$__def"; return 0
  fi
  read -r -p "$__prompt [$__def]: " ans || true
  printf -v "$__var" '%s' "${ans:-$__def}"
}

# Embedding 维度默认 1024, 不自动推断 (不同模型维度差异大, 推断易错)
# 若服务报 dimension mismatch, 用 --embed-dim 指定模型真实维度后重跑本脚本


#---------------------------- 收集配置 ----------------------------
collect_config() {
  echo "=========================================================="
  echo "  LightRAG 第三方模型配置  (OpenAI 兼容接口)"
  echo "=========================================================="
  ask LLM_HOST    "LLM 接口地址 (OpenAI兼容, 含 /v1)"  "$LLM_HOST"
  ask LLM_KEY     "LLM API Key"                          "$LLM_KEY"
  ask LLM_MODEL   "LLM 模型名 (如 deepseek-chat)"        "$LLM_MODEL"
  ask EMBED_HOST  "Embedding 接口地址(留空同LLM)"         "$EMBED_HOST"
  ask EMBED_KEY   "Embedding API Key(留空同LLM)"          "$EMBED_KEY"
  ask EMBED_MODEL "Embedding 模型名 (如 BAAI/bge-m3)"     "$EMBED_MODEL"
  ask EMBED_DIM   "Embedding 向量维度 (默认1024)"         "1024"

  EMBED_HOST="${EMBED_HOST:-$LLM_HOST}"
  EMBED_KEY="${EMBED_KEY:-$LLM_KEY}"

  # 维度默认 1024 (bge-m3 / 百炼 text-embedding-v3 等均为 1024)
  EMBED_DIM="${EMBED_DIM:-1024}"
  log "Embedding 维度 = $EMBED_DIM (若与模型真实维度不符并导致 dimension mismatch, 重跑时加 --embed-dim <真实维度> 即可)"

  [ -n "$LLM_HOST" ]   || die "LLM 接口地址不能为空"
  [ -n "$LLM_KEY" ]    || die "LLM API Key 不能为空"
  [ -n "$LLM_MODEL" ]  || die "LLM 模型名不能为空"
  [ -n "$EMBED_MODEL" ]|| die "Embedding 模型名不能为空"
}

#---------------------------- 写入 .env ----------------------------
# 只更新模型相关字段, 保留 LIGHTRAG_API_KEY / 端口 / 其他配置
update_env() {
  log "更新 $DEPLOY_DIR/.env ..."
  if [ "$LLM_KEY" = "sk-please-replace-me" ] || [ -z "$LLM_KEY" ]; then
    die "LLM API Key 仍是占位符/为空, 请用 --llm-key 传入真实 key"
  fi
  CFG_LLM_HOST="$LLM_HOST" CFG_LLM_KEY="$LLM_KEY" CFG_LLM_MODEL="$LLM_MODEL" \
  CFG_EMBED_HOST="$EMBED_HOST" CFG_EMBED_KEY="$EMBED_KEY" \
  CFG_EMBED_MODEL="$EMBED_MODEL" CFG_EMBED_DIM="$EMBED_DIM" \
  python3 - "$DEPLOY_DIR/.env" <<'PY'
import os, sys, re
path = sys.argv[1]
keys = {
    "LLM_BINDING_HOST":       os.environ["CFG_LLM_HOST"],
    "LLM_BINDING_API_KEY":    os.environ["CFG_LLM_KEY"],
    "LLM_MODEL":              os.environ["CFG_LLM_MODEL"],
    "EMBEDDING_BINDING_HOST": os.environ["CFG_EMBED_HOST"],
    "EMBEDDING_BINDING_API_KEY": os.environ["CFG_EMBED_KEY"],
    "EMBEDDING_MODEL":        os.environ["CFG_EMBED_MODEL"],
    "EMBEDDING_DIM":          os.environ["CFG_EMBED_DIM"],
}
# 读取原始行, 保留注释/顺序, 仅替换目标 key
out = []
seen = set()
with open(path) as f:
    for line in f:
        m = re.match(r'^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$', line)
        if m and m.group(1) in keys:
            out.append(f"{m.group(1)}={keys[m.group(1)]}\n")
            seen.add(m.group(1))
        else:
            out.append(line if line.endswith("\n") else line + "\n")
# 若某些 key 原本不存在则追加
for k, v in keys.items():
    if k not in seen:
        out.append(f"{k}={v}\n")
with open(path, "w") as f:
    f.writelines(out)
print("已更新字段:", ", ".join(keys))
PY
  chmod 644 "$DEPLOY_DIR/.env"
  # 写完后确认占位符已被真实 key 覆盖
  if grep -q "sk-please-replace-me" "$DEPLOY_DIR/.env"; then
    die ".env 中仍残留占位 key, 写入可能失败, 请检查 --llm-key/--embed-key 是否正确传入"
  fi
}

#---------------------------- 重启服务 ----------------------------
restart_service() {
  log "重启 LightRAG 使配置生效..."
  (cd "$DEPLOY_DIR" && $SUDO docker compose up -d --force-recreate) || die "docker compose 启动失败, 请检查 $DEPLOY_DIR/.env 配置"
  log "等待服务就绪..."
  PORT="$(grep -E '^\s*PORT=' "$DEPLOY_DIR/.env" | head -1 | cut -d= -f2 | tr -d ' \t' | tr -d "'\"")"
  PORT="${PORT:-9621}"
  ok=0
  for i in $(seq 1 60); do
    if curl -fsS --max-time 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then ok=1; break; fi
    sleep 2
  done
  [ "$ok" = "1" ] || { $SUDO docker logs --tail 30 lightrag 2>&1 | sed 's/^/    /'; die "服务未就绪, 请按上方日志排查 (多半是 Key/模型名/维度填错)"; }
  log "✔ 模型配置已生效, 服务健康运行于端口 $PORT"
}

#---------------------------- 主流程 ---------------------------------
collect_config
update_env
restart_service

cat <<EOF

==========================================================
  模型配置完成!
  - LLM      : $LLM_MODEL @ $LLM_HOST
  - Embedding: $EMBED_MODEL (dim=$EMBED_DIM) @ $EMBED_HOST
  如需再次修改, 重跑本脚本即可。
==========================================================
EOF
