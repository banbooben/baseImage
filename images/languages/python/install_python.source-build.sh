# 备份：源码编译 CPython 的旧实现（2026-12-03 切换为 uv 管理的
# python-build-standalone 预编译包之前）。保留用于回退/对照，正常构建
# 不再使用本文件；当前入口是 install_python.sh。
#
source /deployment/scripts/common.sh

setEnv(){
  export INSTALL_PATH=/deployment/software/python
  export PATH=${INSTALL_PATH}/bin:$PATH
  export LANG=C.UTF-8
  export PYTHON_SERIES="${PYTHON_SERIES:?PYTHON_SERIES is required (e.g. 3.12)}"
  PYTHON_VERSION="$(resolve_python_latest_version "$PYTHON_SERIES")" || return 1
  export PYTHON_VERSION
  echo "Using Python ${PYTHON_VERSION} (series ${PYTHON_SERIES})"
  write_cont_env PYTHON_VERSION "${PYTHON_VERSION}"
  write_cont_env PYTHON_SERIES "${PYTHON_SERIES}"

}

download_python_package(){

  mkdir -p ${INSTALL_PATH}/install
  cd ${INSTALL_PATH}/install || return 1

  # 预发布 tar 包也放在基础版本目录里（3.15.0/Python-3.15.0rc2.tar.xz），
  # 故目录名剥离 a/b/rc 后缀；wget/tar 失败必须返回非 0，
  # 否则 404 页面流入后续 ./configure 产生无效重试
  wget -O python.tar.xz "https://www.python.org/ftp/python/${PYTHON_VERSION%%[a-z]*}/Python-$PYTHON_VERSION.tar.xz" --no-check-certificate || return 1
  GNUPGHOME="$(mktemp -d)"; export GNUPGHOME
  tar --extract --directory ${INSTALL_PATH}/install --strip-components=1 --file python.tar.xz || return 1
  rm python.tar.xz
  gnuArch="$(build_triplet)"
}

make_install(){
  buildArch="$(deb_arch)"
  cpuCount="$(nproc)"
  armExtraCflags=""
  configure_args=(
    "--build=$gnuArch"
    "--prefix=${INSTALL_PATH}"
    "--enable-loadable-sqlite-extensions"
    "--enable-option-checking=fatal"
    "--enable-shared"
  )
  # free-threaded 构建（tag 后缀 -ft）：PYTHON_DISABLE_GIL=true
  if [ "${PYTHON_DISABLE_GIL:-false}" = "true" ]; then
    configure_args+=("--disable-gil")
  fi
  configure_args+=(
    "--with-system-expat"
    "--with-ensurepip"
  )

  if [ "$buildArch" = "arm64" ]; then
    echo "arm64 build detected, disabling PGO/LTO for better build stability"
    makeJobs="${PYTHON_MAKE_JOBS:-1}"
    armExtraCflags="${PYTHON_ARM_EXTRA_CFLAGS:--O2 -fno-strict-aliasing}"
  else
    if [ -n "${PYTHON_PERF_FLAGS:-}" ]; then
      # 兼容旧接口：PYTHON_PERF_FLAGS 显式设置时整体覆盖 PGO 参数
      # （新接口用 PYTHON_ENABLE_OPTIMIZATIONS=false 关闭即可）
      for flag in $PYTHON_PERF_FLAGS; do
        configure_args+=("$flag")
      done
    elif [ "${PYTHON_ENABLE_OPTIMIZATIONS:-true}" != "false" ]; then
      configure_args+=("--enable-optimizations" "--with-lto")
    fi
    makeJobs="${PYTHON_MAKE_JOBS:-$cpuCount}"
  fi

  if [ "$makeJobs" -gt "$cpuCount" ]; then
    makeJobs="$cpuCount"
  fi

  ./configure "${configure_args[@]}"

  EXTRA_CFLAGS="$(build_cflags)"
  LDFLAGS="$(build_ldflags)"
  if ! make -j "$makeJobs" \
    "EXTRA_CFLAGS=${EXTRA_CFLAGS:-} ${armExtraCflags}" \
    "LDFLAGS=${LDFLAGS:+$LDFLAGS }-Wl,-rpath='\$\$ORIGIN/../lib'" \
    "PROFILE_TASK=${PROFILE_TASK:-}"; then
    if [ "$buildArch" = "arm64" ]; then
      echo "arm64 build failed, retrying with single job and safer flags"
      make clean || true
      make -j 1 \
    "EXTRA_CFLAGS=${EXTRA_CFLAGS:-} -O1 -fno-strict-aliasing -fno-tree-vectorize" \
    "LDFLAGS=${LDFLAGS:+$LDFLAGS }-Wl,-rpath='\$\$ORIGIN/../lib'" \
    "PROFILE_TASK=${PROFILE_TASK:-}"
    else
      return 1
    fi
  fi
	make install

  find ${INSTALL_PATH}/install -depth \
    \( \
      \( -type d -a \( -name test -o -name tests -o -name idle_test \) \) \
      -o \( -type f -a \( -name '*.pyc' -o -name '*.pyo' -o -name 'libpython*.a' \) \) \
    \) -exec rm -rf '{}' + \
  ; \
  \
  ldconfig
  [ -n "$GNUPGHOME" ] && rm -rf "$GNUPGHOME"
}

verify_install(){
  # 3.14+ 的 compression.zstd 是标准库模块，但 CPython 只在构建期检测到
  # libzstd 头文件时才编译 _zstd；漏装 libzstd-dev 会让 scrapy 等依赖
  # compression.zstd 的库在运行期直接 ImportError。这里把问题挡在构建期。
  if "${INSTALL_PATH}/bin/python3" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 14) else 1)'; then
    if ! "${INSTALL_PATH}/bin/python3" -c 'import compression.zstd'; then
      echo "Python ${PYTHON_VERSION} 缺少 compression.zstd（_zstd）模块；" \
           "请确认构建镜像安装了 libzstd-dev" >&2
      return 1
    fi
  fi
}

clear_folder(){
  rm -rf ${INSTALL_PATH}/install
}


autoExecuteFunc setEnv download_python_package make_install verify_install clear_folder
