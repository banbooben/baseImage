source /deployment/scripts/common.sh

# 用 uv 管理的 python-build-standalone 预编译包安装 CPython。
# 不再现场编译：省掉 gcc/PGO/LTO 和一堆 -dev 依赖，arm64 也不再需要
# 单线程降级重试；代价是 Python 自带的 OpenSSL/SQLite 随上游版本走，
# 系统包升级不会自动修 CPython 内嵌的 SSL（见 README「语言镜像」）。
#
# 路径契约保持不变：最终仍落到 /deployment/software/python，供
# extension-pack 的 `uv pip install --system --python ...` 和 PYTHONPATH 使用。

setEnv(){
  export INSTALL_PATH="${INSTALL_PATH:-/deployment/software/python}"
  INSTALL_PATH="${INSTALL_PATH%/}"
  export INSTALL_PATH
  export PATH=${INSTALL_PATH}/bin:$PATH
  export LANG=C.UTF-8
  export PYTHON_SERIES="${PYTHON_SERIES:?PYTHON_SERIES is required (e.g. 3.12)}"
  command -v uv >/dev/null 2>&1 || {
    echo "uv not found in PATH（base 镜像应已安装 uv）" >&2
    return 1
  }
  local variant=""
  [ "${PYTHON_DISABLE_GIL:-false}" = "true" ] && variant=" (free-threaded)"
  echo "Using uv-managed Python ${PYTHON_SERIES}${variant}"
}

# 从 uv 自带的可用版本清单里选版本。
# 不能直接拿 python.org 的最新 patch 去 install：uv 的清单与 uv 发布绑定，
# 太新的 patch 可能还没有对应构建，会直接失败。清单里同时有正式版和预发布版，
# 优先正式版；整个系列还没有正式版时才取最新的预发布版。
select_python_version(){
  local ft="${PYTHON_DISABLE_GIL:-false}"
  local keys pattern versions stable

  keys="$(uv python list --all-versions --only-downloads --output-format json 2>/dev/null \
    | grep -oE '"key":"cpython-[^"]+"' \
    | sed 's/^"key":"//; s/"$//')"
  if [ -z "$keys" ]; then
    echo "uv 未返回可下载的 CPython 清单" >&2
    return 1
  fi

  # key 形如 cpython-3.14.6-linux-x86_64-gnu
  # 或 cpython-3.14.6+freethreaded-linux-x86_64-gnu
  if [ "$ft" = "true" ]; then
    pattern="^cpython-${PYTHON_SERIES}\\.[0-9]+[^+-]*[+]freethreaded-"
  else
    pattern="^cpython-${PYTHON_SERIES}\\.[0-9]+[^+-]*-"
  fi
  versions="$(printf '%s\n' "$keys" | grep -E "$pattern" \
    | sed -E 's/^cpython-([0-9]+\.[0-9]+\.[0-9]+([a-z]+[0-9]+)?).*/\1/' \
    | sort -Vu)"
  if [ -z "$versions" ]; then
    echo "uv 清单里没有 Python ${PYTHON_SERIES} 的可用安装包（free-threaded=${ft}）" >&2
    return 1
  fi

  # 显式 pin 且 uv 能装 → 用 pin；否则退到该系列最新可用版本
  if [ -n "${PYTHON_PIN_VERSION:-}" ]; then
    if printf '%s\n' "$versions" | grep -qx "${PYTHON_PIN_VERSION}"; then
      echo "${PYTHON_PIN_VERSION}"
      return 0
    fi
    echo "警告：PYTHON_PIN_VERSION=${PYTHON_PIN_VERSION} 不在当前 uv 的可用清单里，" \
         "改用 ${PYTHON_SERIES} 系列最新可安装版本" >&2
  fi

  stable="$(printf '%s\n' "$versions" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | tail -n 1)"
  if [ -n "$stable" ]; then
    echo "$stable"
  else
    printf '%s\n' "$versions" | tail -n 1
  fi
}

install_python(){
  local ft="${PYTHON_DISABLE_GIL:-false}"
  local version request uv_dir installed_dir

  version="$(select_python_version)" || return 1
  request="$version"
  [ "$ft" = "true" ] && request="${version}+freethreaded"
  export PYTHON_VERSION="$version"

  local uv_root install_args installed_dir version_dir_name
  uv_root="$(dirname "$INSTALL_PATH")/uv-python"
  rm -rf "$uv_root" "$INSTALL_PATH"
  mkdir -p "$uv_root" || return 1

  install_args=(--no-bin --install-dir "$uv_root" --compile-bytecode)
  if [ -n "${PYTHON_INSTALL_MIRROR:-}" ]; then
    install_args+=(--mirror "${PYTHON_INSTALL_MIRROR}")
  fi

  echo "Installing Python ${request} (uv-managed, python-build-standalone)"
  if ! uv python install "${install_args[@]}" "$request"; then
    return 1
  fi

  installed_dir="$(find "$uv_root" -mindepth 1 -maxdepth 1 -type d -name 'cpython-*' -print -quit)"
  if [ -z "$installed_dir" ]; then
    echo "uv 安装后未找到 cpython-* 目录：${uv_root}" >&2
    return 1
  fi
  version_dir_name="$(basename "$installed_dir")"

  # 版本目录挪到约定的 /deployment/software/python，并在 uv 记录的原路径
  # 留一个软链。python-build-standalone 的 _sysconfigdata 仍写着安装时的
  # 绝对路径（LIBDIR/INCLUDEPY 等），保留软链这些变量才不会指向不存在的目录，
  # 编译 C 扩展/嵌入 Python 时才不会踩空。
  rm -rf "$uv_root"/.temp "$uv_root"/.lock "$uv_root"/.gitignore
  mv "$installed_dir" "$INSTALL_PATH" || return 1
  find "$uv_root" -mindepth 1 -maxdepth 1 -type l -delete
  ln -s "../$(basename "$INSTALL_PATH")" "$uv_root/$version_dir_name" || return 1

  "${INSTALL_PATH}/bin/python3" -VV || return 1

  # free-threaded 的 stdlib 在 lib/pythonX.Yt；仓库的 PYTHONPATH 约定是
  # lib/pythonX.Y，补一个软链后两种路径都能落到同一份 site-packages。
  if [ "$ft" = "true" ] && [ -d "${INSTALL_PATH}/lib/python${PYTHON_SERIES}t" ] \
     && [ ! -e "${INSTALL_PATH}/lib/python${PYTHON_SERIES}" ]; then
    ln -s "python${PYTHON_SERIES}t" "${INSTALL_PATH}/lib/python${PYTHON_SERIES}"
  fi

  # python-build-standalone 带 PEP 668 的 EXTERNALLY-MANAGED 标记，会拒绝
  # `uv pip install --system` / `pip install`。本仓库把它当系统 Python 用，
  # extension-pack 正是往这个前缀里装依赖；源码构建没有该标记，删掉保持行为一致。
  find "${INSTALL_PATH}/lib" -maxdepth 2 -type f -name EXTERNALLY-MANAGED -delete

  write_cont_env PYTHON_VERSION "$PYTHON_VERSION"
  write_cont_env PYTHON_SERIES "$PYTHON_SERIES"
  echo "Installed Python ${PYTHON_VERSION} to ${INSTALL_PATH}"
}

verify_install(){
  local py="${INSTALL_PATH}/bin/python3"

  [ -x "$py" ] || { echo "Python 未安装到 ${INSTALL_PATH}" >&2; return 1; }
  [ -x "${INSTALL_PATH}/bin/python${PYTHON_SERIES}" ] || {
    echo "缺少 bin/python${PYTHON_SERIES}（extension-pack 依赖这个路径）" >&2
    return 1
  }

  # 基础扩展：ssl/sqlite3/zlib/bz2/lzma/ctypes 任一缺失都属于残缺安装
  "$py" -c 'import ssl, sqlite3, zlib, bz2, lzma, ctypes' || {
    echo "Python 基础扩展模块导入失败" >&2
    return 1
  }

  # 3.14+ 的 compression.zstd 是标准库模块；历史源码构建漏装 libzstd-dev
  # 会导致 scrapy 等库在运行期 ImportError，这里挡在构建期。
  if "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 14) else 1)'; then
    "$py" -c 'import compression.zstd' || {
      echo "Python ${PYTHON_VERSION} 缺少 compression.zstd（_zstd）模块" >&2
      return 1
    }
  fi

  if [ "${PYTHON_DISABLE_GIL:-false}" = "true" ]; then
    "$py" -c 'import sys, sysconfig; sys.exit(0 if sysconfig.get_config_var("Py_GIL_DISABLED") else 1)' || {
      echo "期望 free-threaded 构建，但 Py_GIL_DISABLED 未开启" >&2
      return 1
    }
  fi
}

autoExecuteFunc setEnv install_python verify_install
