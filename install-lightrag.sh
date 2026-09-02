#!/bin/bash
set -e

# ========== 配置(默认:MAAS glm-5.1 + SiliconFlow bge-m3,可用同名环境变量覆盖)==========
LLM_BINDING_HOST="${LLM_BINDING_HOST:-https://api-ap-southeast-1.modelarts-maas.com/openai/v1}"
LLM_MODEL="${LLM_MODEL:-glm-5.1}"
EMBEDDING_BINDING_HOST="${EMBEDDING_BINDING_HOST:-https://api.siliconflow.cn/v1}"
EMBEDDING_MODEL="${EMBEDDING_MODEL:-BAAI/bge-m3}"
EMBEDDING_DIM="${EMBEDDING_DIM:-1024}"
MAX_ASYNC="${MAX_ASYNC:-8}"               # 并发适中,防限流/排队超时
MAX_PARALLEL_INSERT="${MAX_PARALLEL_INSERT:-3}"
MAX_GLEANING="${MAX_GLEANING:-0}"         # 关闭补抽,省约60%输出token
LLM_TIMEOUT="${LLM_TIMEOUT:-600}"         # 防抽取 worker 240s 超时
LLM_API_KEY="${LLM_API_KEY:-}"            # MAAS 密钥
EMBEDDING_API_KEY="${EMBEDDING_API_KEY:-}"  # SiliconFlow 密钥

[ -z "$LLM_API_KEY" ]       && read -rsp "LLM_API_KEY (MAAS): " LLM_API_KEY && echo
[ -z "$EMBEDDING_API_KEY" ] && read -rsp "EMBEDDING_API_KEY (SiliconFlow): " EMBEDDING_API_KEY && echo

# ========== 1. 配置文件:下载模板,再覆盖模型相关项 ==========
[ -f .env ] || wget -qO .env https://help-static-aliyun-doc.aliyuncs.com/file-manage-files/zh-CN/20250821/oosmji/env.env
sed -i \
  -e "s|^LLM_BINDING_HOST=.*|LLM_BINDING_HOST=$LLM_BINDING_HOST|" \
  -e "s|^LLM_MODEL=.*|LLM_MODEL=$LLM_MODEL|" \
  -e "s|^EMBEDDING_MODEL=.*|EMBEDDING_MODEL=$EMBEDDING_MODEL|" \
  -e "s|^EMBEDDING_DIM=.*|EMBEDDING_DIM=$EMBEDDING_DIM|" \
  -e "s|^EMBEDDING_BINDING_HOST=.*|EMBEDDING_BINDING_HOST=$EMBEDDING_BINDING_HOST|" \
  -e "s|^MAX_ASYNC=.*|MAX_ASYNC=$MAX_ASYNC|" \
  -e "s|^MAX_PARALLEL_INSERT=.*|MAX_PARALLEL_INSERT=$MAX_PARALLEL_INSERT|" \
  -e "s|^MAX_GLEANING=.*|MAX_GLEANING=$MAX_GLEANING|" \
  .env
[ -n "$(tail -c1 .env 2>/dev/null)" ] && echo >> .env || true   # 模板末尾无换行时先补一个
grep -q '^LLM_BINDING_API_KEY=' .env || echo "LLM_BINDING_API_KEY=$LLM_API_KEY" >> .env
grep -q '^EMBEDDING_BINDING_API_KEY=' .env || echo "EMBEDDING_BINDING_API_KEY=$EMBEDDING_API_KEY" >> .env
grep -q '^EMBEDDING_BINDING_HOST=' .env || echo "EMBEDDING_BINDING_HOST=$EMBEDDING_BINDING_HOST" >> .env
grep -q '^LLM_TIMEOUT=' .env || echo "LLM_TIMEOUT=$LLM_TIMEOUT" >> .env

# ========== 2. 安装 Miniconda(清华镜像) ==========
if [ ! -d ~/miniconda3 ]; then
  mkdir -p ~/miniconda3
  ARCH=$(uname -m)
  [ "$ARCH" != "x86_64" ] && ARCH=aarch64
  wget -qO ~/miniconda3/miniconda.sh \
    "https://mirrors.tuna.tsinghua.edu.cn/anaconda/miniconda/Miniconda3-latest-Linux-${ARCH}.sh"
  bash ~/miniconda3/miniconda.sh -b -u -p ~/miniconda3
  rm -f ~/miniconda3/miniconda.sh
  export CONDA_PLUGINS_AUTO_ACCEPT_TOS=true
  ~/miniconda3/bin/conda init --all >/dev/null
fi
source ~/miniconda3/etc/profile.d/conda.sh
export CONDA_PLUGINS_AUTO_ACCEPT_TOS=true
for c in pkgs/main pkgs/r pkgs/msys2; do
  grep -q "anaconda/$c" ~/.condarc 2>/dev/null || conda config --add channels "https://mirrors.tuna.tsinghua.edu.cn/anaconda/$c"
done

# ========== 3. 环境 + 启动 ==========
conda env list | grep -q '^lightRAG ' || conda create -n lightRAG python=3.12 -y
conda activate lightRAG
pip show lightrag-hku >/dev/null 2>&1 || pip install -q "lightrag-hku[api]"

echo "WebUI: http://$(hostname -I | awk '{print $1}'):9621"
exec lightrag-server
