#!/usr/bin/env bash
#
# 把上游公共镜像同步（复制 manifest，不下载镜像层）到自有镜像仓库。
#
# 用法：
#   ci/sync_images.sh --registry REG --namespace NS [选项] <image>...
#   printf '%s\n' <image>... | ci/sync_images.sh --registry REG --namespace NS [选项] -
#
# <image> 用逗号/空格分隔（也接受每行一个、# 注释与空行），支持三种写法：
#   ubuntu:noble                                  源：docker.io/library/ubuntu:noble
#   docker.io/library/ubuntu:24.04=ubuntu:noble   源=目标（自定义目标名/tag）
#   quay.io/openeuler/openeuler:24.03-lts=openeuler:24.03-lts
#   alpine:3.22=registry.cn-hangzhou.aliyuncs.com/sarmn/alpine:3.22  完整目标地址
#
# 不带 "=" 时目标为 <registry>/<namespace>/<源仓库名>:<源 tag>；
# 带 "=" 时目标不带仓库域名则相对 <registry>/<namespace>/ 解析，
# 不带 tag 则沿用源 tag；源用 digest 时必须显式给目标 tag。
#
# 选项：
#   --registry REG        目标仓库（默认 $REGISTRY）
#   --namespace NS        目标命名空间（默认 $NAMESPACE）
#   --platform LIST       只保留指定架构，逗号分隔（如 linux/amd64,linux/arm64；
#                         留空或 all = 保留上游全部架构）
#   --skip-existing       目标 tag 已存在时跳过（不覆盖）
#   --dry-run             只解析并校验源镜像，不推送
#   -h, --help            显示本帮助
#
# 依赖 docker buildx（imagetools create；--platform 过滤需要支持该参数的版本，
# CI 里 setup-buildx-action 安装的是最新版）。登录目标仓库由调用方负责。
set -u -o pipefail


REGISTRY="${REGISTRY:-}"
NAMESPACE="${NAMESPACE:-}"
PLATFORMS=""
SKIP_EXISTING=0
DRY_RUN=0

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 2
}

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

# 解析源引用，设置 SRC_NAME/SRC_TAG/SRC_DIGEST/SRC_FULL。
# SRC_NAME 含 registry 与仓库路径，不含 tag/digest；SRC_TAG 不带冒号。
parse_source() {
  local ref=$1 name tag='' digest='' first='' last=''

  [[ $ref == *://* ]] && die "源镜像不要带协议：$ref"

  if [[ $ref == *@* ]]; then
    name=${ref%%@*}
    digest="@${ref#*@}"
    [[ ${#digest} -le 1 ]] && die "源镜像 digest 为空：$ref"
  else
    name=$ref
  fi

  last=${name##*/}
  if [[ $last == *:* ]]; then
    tag=${last##*:}
    [[ -z $tag ]] && die "源镜像 tag 为空：$ref"
    name=${name%:*}
  fi

  if [[ $name == */* ]]; then
    first=${name%%/*}
    # 首段带 . / : 或为 localhost 时视为仓库域名，否则补 Docker Hub
    if [[ $first != *.* && $first != *:* && $first != localhost ]]; then
      name="docker.io/$name"
    fi
  else
    name="docker.io/library/$name"
  fi

  [[ -n $name && $name != */ ]] || die "无效的源镜像：$ref"
  [[ -z $tag && -z $digest ]] && tag=latest
  SRC_NAME=$name
  SRC_TAG=$tag
  SRC_DIGEST=$digest
  SRC_FULL="$name${tag:+:$tag}$digest"
}

# 解析目标引用，设置 TARGET_FULL。依赖 parse_source 设置的 SRC_TAG。
parse_target() {
  local target=$1 first='' last='' tag=''

  [[ $target == *@* ]] && die "目标地址不支持 digest：$target"

  last=${target##*/}
  if [[ $last == *:* ]]; then
    tag=${last##*:}
    [[ -z $tag ]] && die "目标 tag 为空：$target"
    target=${target%:*}
  fi

  if [[ $target == */* ]]; then
    first=${target%%/*}
    # 首段不是仓库域名时，目标相对 <registry>/<namespace>/ 解析
    if [[ $first != *.* && $first != *:* && $first != localhost ]]; then
      target="$REGISTRY/$NAMESPACE/$target"
    fi
  else
    target="$REGISTRY/$NAMESPACE/$target"
  fi

  [[ -n $target && $target != */ ]] || die "无效的目标镜像：$1"
  if [[ -z $tag ]]; then
    [[ -z $SRC_TAG ]] && die "源镜像使用 digest 时必须显式指定目标 tag：$target"
    tag=$SRC_TAG
  fi
  TARGET_FULL="$target:$tag"
}

# 从 imagetools inspect 输出里提取架构列表
platforms_of() {
  sed -n 's/^ *Platform: *//p' | paste -sd, -
}

while (($#)); do
  case "$1" in
    --registry) REGISTRY=${2:-}; shift 2 ;;
    --registry=*) REGISTRY=${1#*=}; shift ;;
    --namespace) NAMESPACE=${2:-}; shift 2 ;;
    --namespace=*) NAMESPACE=${1#*=}; shift ;;
    --platform|--platforms) PLATFORMS=${2:-}; shift 2 ;;
    --platform=*|--platforms=*) PLATFORMS=${1#*=}; shift ;;
    --skip-existing) SKIP_EXISTING=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -) break ;;
    -*) die "未知选项：$1（--help 查看用法）" ;;
    *) break ;;
  esac
done

PLATFORMS=${PLATFORMS//[[:space:]]/}

[[ -n $REGISTRY ]] || die "未指定目标仓库（--registry 或环境变量 REGISTRY）"
[[ -n $NAMESPACE ]] || die "未指定目标命名空间（--namespace 或环境变量 NAMESPACE）"
[[ $REGISTRY != */* ]] || die "REGISTRY 不应包含路径：$REGISTRY"
[[ $NAMESPACE != */* ]] || die "NAMESPACE 不应包含路径：$NAMESPACE"

lines=()
if (($#)); then
  if [[ $# -eq 1 && $1 == - ]]; then
    [[ -t 0 ]] && die "指定了 - 但没有从 stdin 读到镜像列表"
    while IFS= read -r line || [[ -n $line ]]; do lines+=("$line"); done
  else
    lines=("$@")
  fi
else
  [[ -t 0 ]] && { usage >&2; exit 2; }
  while IFS= read -r line || [[ -n $line ]]; do lines+=("$line"); done
fi

# GitHub 手动触发时输入框是单行的，所以逗号/空格分隔和换行一样都要支持
entries=()
for raw in "${lines[@]}"; do
  line=$(trim "$raw")
  [[ -z $line || $line == \#* ]] && continue
  IFS=$', \t' read -r -a parts <<< "$line"
  for part in "${parts[@]}"; do
    part=$(trim "$part")
    [[ -z $part ]] && continue
    [[ $part == \#* ]] && break
    entries+=("$part")
  done
done

sources=()
targets=()
total=0
declare -A seen_targets=()

# 第一遍：全部解析 + 校验，避免推到一半才发现后面的行写错
for line in "${entries[@]}"; do
  source=${line%%=*}
  if [[ $line == *=* ]]; then target=${line#*=}; else target=''; fi
  source=$(trim "$source")
  target=$(trim "$target")

  [[ -n $source ]] || die "缺少源镜像：$line"
  [[ $source =~ [[:space:]] ]] && die "源镜像含空白字符：$source"

  parse_source "$source"
  if [[ -n $target ]]; then
    parse_target "$target"
  else
    [[ -z $SRC_TAG ]] && die "源镜像使用 digest 时必须显式指定目标：$source"
    TARGET_FULL="$REGISTRY/$NAMESPACE/${SRC_NAME##*/}:$SRC_TAG"
  fi

  [[ -n ${seen_targets[$TARGET_FULL]:-} ]] && die "多个源镜像映射到同一目标：$TARGET_FULL"
  seen_targets[$TARGET_FULL]=1

  sources+=("$SRC_FULL")
  targets+=("$TARGET_FULL")
  total=$((total + 1))
done

((total > 0)) || die "镜像列表为空"

echo "目标仓库：${REGISTRY}/${NAMESPACE}"
[[ -n $PLATFORMS && $PLATFORMS != all ]] && echo "保留架构：${PLATFORMS}"
((SKIP_EXISTING && !DRY_RUN)) && echo "已存在的目标 tag：跳过"
((DRY_RUN)) && echo "模式：dry-run（只校验源镜像，不推送）"
echo

for i in "${!sources[@]}"; do
  n=$((i + 1))
  source=${sources[$i]}
  target=${targets[$i]}
  echo "[$n/$total] $source -> $target"
done
echo

if ((DRY_RUN)); then
  ok=0
  failed=0
  for i in "${!sources[@]}"; do
    source=${sources[$i]}
    if out=$(docker buildx imagetools inspect "$source" 2>&1); then
      echo "OK       $source（架构：$(printf '%s\n' "$out" | platforms_of)）"
      ok=$((ok + 1))
    else
      echo "FAILED   $source" >&2
      printf '%s\n' "$out" | sed 's/^/         /' >&2
      failed=$((failed + 1))
    fi
  done
else
  ok=0
  skipped=0
  failed=0
  for i in "${!sources[@]}"; do
    source=${sources[$i]}
    target=${targets[$i]}

    if ((SKIP_EXISTING)) && docker buildx imagetools inspect "$target" >/dev/null 2>&1; then
      echo "SKIPPED  $target（已存在）"
      skipped=$((skipped + 1))
      continue
    fi

    args=(--tag "$target")
    [[ -n $PLATFORMS && $PLATFORMS != all ]] && args=(--platform "$PLATFORMS" "${args[@]}")

    if docker buildx imagetools create "${args[@]}" "$source" && \
       out=$(docker buildx imagetools inspect "$target" 2>&1); then
      echo "OK       $target（架构：$(printf '%s\n' "$out" | platforms_of)）"
      ok=$((ok + 1))
    else
      echo "FAILED   $source -> $target" >&2
      failed=$((failed + 1))
    fi
  done
fi

echo
echo "同步结束：成功 ${ok}，跳过 ${skipped:-0}，失败 ${failed}（共 ${total}）"
((failed == 0))
