ARG REGISTRY=registry.cn-hangzhou.aliyuncs.com
ARG NAMESPACE=****
# OS_TAG 是最终 RDP 桌面的发行版（resolute / Ubuntu 26.04）。
# TOOLCHAIN_OS_TAG 是 Python 与 code-server 上游层的发行版：resolute 目前没有
# language/software 层，复用 noble 的独立 Python 与 code-server。
ARG OS_TAG=resolute
ARG TOOLCHAIN_OS_TAG=noble
ARG PYTHON_SERIES=3.14


FROM ${REGISTRY}/${NAMESPACE}/software:${TOOLCHAIN_OS_TAG}-code-server AS codeserver
FROM ${REGISTRY}/${NAMESPACE}/language:${TOOLCHAIN_OS_TAG}-python-${PYTHON_SERIES} AS python

# Python 第三方包（与 desktop/server extension-pack 共用 deployment/python-deps）
FROM python AS pydeps
ARG PYTHON_SERIES
ARG PYPI_INDEX=https://mirrors.aliyun.com/pypi/simple
COPY ./deployment/python-deps/pyproject.toml ./deployment/python-deps/uv.lock /tmp/pydeps/
RUN cd /tmp/pydeps \
 && uv export --frozen --no-dev --no-emit-project --format requirements.txt -o /tmp/pydeps/requirements.txt \
 && uv pip install --system \
        --python "/deployment/software/python/bin/python${PYTHON_SERIES}" \
        --default-index "${PYPI_INDEX}" \
        --only-binary=:all: \
        --no-cache \
        -r /tmp/pydeps/requirements.txt

# 剪贴板修复垫片：在独立阶段编译，gcc 不会进最终镜像
FROM ${REGISTRY}/${NAMESPACE}/base:${OS_TAG}-desktop-rdp AS clipboard-utf8
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc libc6-dev; \
    rm -rf /var/lib/apt/lists/*
COPY ./deployment/common/desktop-rdp/clipboard-utf8/clipboard-utf8.c /tmp/clipboard-utf8.c
RUN gcc -shared -fPIC -O2 -Wall -o /clipboard-utf8.so /tmp/clipboard-utf8.c -ldl

FROM ${REGISTRY}/${NAMESPACE}/base:${OS_TAG}-desktop-rdp

LABEL authors="****"

ARG PYTHON_SERIES
# 桌面应用构建参数：必须在最终阶段重新声明，才会出现在该阶段 RUN 的环境里。
# 空值由各 installer 的 ${VAR:-默认值} 兜底。
ARG DBEAVER_PIN_VERSION=""
ARG DBEAVER_DRIVER_IDS=""
ARG MAVEN_CENTRAL_PRIMARY=""
ARG MAVEN_CENTRAL_FALLBACK=""
ARG WPS_PIN_VERSION=""
ARG WPS_DEB_URL=""
ARG WPS_RPM_URL=""
ARG WPS_PKG_URL=""
ARG VSCODE_PIN_VERSION=""
ARG APIFOX_DOWNLOAD_URL=""
ARG APIFOX_DOWNLOAD_URL_FALLBACK=""
ARG DBEAVER_CACHE_BUST=""
ARG UV_DEFAULT_INDEX=https://mirrors.aliyun.com/pypi/simple
ENV UV_DEFAULT_INDEX=${UV_DEFAULT_INDEX}
ENV UV_LINK_MODE=copy
ENV PATH=/deployment/software/code-server/bin:/deployment/bin:$PATH

COPY --from=pydeps /deployment/software/python /deployment/software/python

COPY --from=codeserver /deployment/software/code-server /deployment/software/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/code-server /etc/s6-overlay/s6-rc.d/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/user/contents.d/code-server /etc/s6-overlay/s6-rc.d/user/contents.d/code-server

# 桌面应用安装脚本（Chrome/Chromium、WPS、VS Code、Apifox、DBeaver）
COPY ./images/software/desktop/install_chrome.sh /tmp/install_chrome.sh
COPY ./images/software/desktop/install_dbeaver.sh /tmp/install_dbeaver.sh
COPY ./images/software/desktop/dbeaver_prefetch.py /tmp/dbeaver_prefetch.py
COPY ./images/software/desktop/install_wps.sh /tmp/install_wps.sh
COPY ./images/software/desktop/install_vscode.sh /tmp/install_vscode.sh
COPY ./images/software/desktop/install_apifox.sh /tmp/install_apifox.sh

# 基础 RDP 镜像可能早于以下修复：system bus 残留 socket、~/.local 属主、终端。
# 这里在 extension-pack 层统一补上，保证基于当前 registry base 也能直接跑。
COPY ./deployment/common/desktop-rdp/python-extension-pack/05-dbus-system /etc/cont-init.d/05-dbus-system
COPY ./deployment/common/desktop-rdp/python-extension-pack/07-rdp-home /etc/cont-init.d/07-rdp-home

RUN set -eux; \
    mkdir -p /deployment/bin; \
    : > /etc/s6-overlay/s6-rc.d/user/contents.d/sshd; \
    ln -sfn /deployment/software/code-server/bin/code-server /deployment/bin/code-server; \
    ln -sfn /deployment/software/python/bin/python${PYTHON_SERIES} /deployment/bin/python3; \
    ln -sfn /deployment/software/python/bin/pip${PYTHON_SERIES} /deployment/bin/pip3; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gnome-terminal fonts-ubuntu; \
    DEBIAN_FRONTEND=noninteractive apt-get remove -y ptyxis || true; \
    fc-cache -f >/dev/null 2>&1 || true; \
    rm -rf /var/lib/apt/lists/*; \
    chmod 0755 /etc/cont-init.d/05-dbus-system /etc/cont-init.d/07-rdp-home; \
    ldconfig

RUN set -eux; \
    /bin/bash /tmp/install_chrome.sh; \
    ldconfig

# WPS：amd64 默认装官方 12.x 个人版（仅提供 deb，CDN 地址的签名由
# install_wps.sh 生成），arm64 官方 12.x 仅提供 x64，脚本自动回落到
# 11.1.0.9719。需要固定版本/自定义地址时仍可用 WPS_PIN_VERSION / WPS_PKG_URL。
RUN set -eux; \
    /bin/bash /tmp/install_wps.sh; \
    ldconfig

RUN set -eux; \
    /bin/bash /tmp/install_vscode.sh; \
    ldconfig

RUN set -eux; \
    /bin/bash /tmp/install_apifox.sh; \
    ldconfig

# DBeaver 单独一层：DBEAVER_CACHE_BUST 变化时只重建驱动预取层
RUN set -eux; \
    echo "dbeaver driver cache bust: ${DBEAVER_CACHE_BUST}"; \
    /bin/bash /tmp/install_dbeaver.sh; \
    ldconfig

# arm64 仍走 WPS 11.1（官方 12.x 页面只提供 x64），它链接 libxml2.so.2，
# 而 resolute 只有 libxml2.so.16；用 noble 的 legacy-ABI 包做兼容。
# amd64 用 WPS 12，不再需要这一层。
# 非 x86_64 的 Ubuntu 包在 ports.ubuntu.com；archive/security.ubuntu.com
# 没有 arm64 的 noble 索引，写错会在 apt-get update 阶段 404。
RUN set -eux; \
    if [ "$(uname -m)" != "x86_64" ]; then \
      printf '%s\n' \
        'deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://ports.ubuntu.com/ubuntu-ports noble main universe' \
        'deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://ports.ubuntu.com/ubuntu-ports noble-updates main universe' \
        'deb [signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] http://ports.ubuntu.com/ubuntu-ports noble-security main universe' \
        > /etc/apt/sources.list.d/noble-compat.list; \
      apt-get update; \
      DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libxml2 libicu74; \
      rm -f /etc/apt/sources.list.d/noble-compat.list; \
      apt-get update; \
      rm -rf /var/lib/apt/lists/*; \
      ldconfig; \
    fi

# RDP 的 GNOME Wayland 会话：WPS 是 Qt/X11，GNOME 菜单启动通常带
# DISPLAY/XAUTHORITY；从裸 shell/终端启动时用 XWayland :0 + mutter auth 兜底。
COPY ./deployment/common/desktop-rdp/python-extension-pack/wps-rdp.sh /deployment/software/wps/wps-rdp.sh
RUN set -eux; \
    chmod 0755 /deployment/software/wps/wps-rdp.sh; \
    ln -sfn /deployment/software/wps/wps-rdp.sh /deployment/bin/wps

# GRD 的 headless RDP 剪贴板按 text/plain 读取，winpr 会把中文转成字面量
# \uXXXX。垫片把这类读取重定向到 text/plain;charset=utf-8，只对 RDP 守护进程
# 生效：全局 export 会让 glycin 的 bwrap 沙箱（最小根目录，看不到 /deployment）
# 在 exec 时打印 ld.so 警告；VNC 后端不带 winpr，不需要这个垫片。
COPY --from=clipboard-utf8 /clipboard-utf8.so /deployment/lib/clipboard-utf8.so
RUN set -eux; \
    sed -i '/LD_PRELOAD=.*clipboard-utf8\.so/d' /etc/s6-overlay/s6-rc.d/rdp/start.sh; \
    sed -i 's#^exec /usr/libexec/gnome-remote-desktop-daemon --headless --rdp-port#exec env LD_PRELOAD=/deployment/lib/clipboard-utf8.so /usr/libexec/gnome-remote-desktop-daemon --headless --rdp-port#' \
        /etc/s6-overlay/s6-rc.d/rdp/session.sh; \
    grep -q '^exec env LD_PRELOAD=/deployment/lib/clipboard-utf8.so /usr/libexec/gnome-remote-desktop-daemon' \
        /etc/s6-overlay/s6-rc.d/rdp/session.sh; \
    ! grep -q 'clipboard-utf8.so' /etc/s6-overlay/s6-rc.d/rdp/start.sh

ENV CHROME_HOME=/deployment/software/chrome \
    CHROME_DATA=/deployment/software/chrome/data \
    CHROME_OPTS="--no-sandbox --disable-gpu --disable-dev-shm-usage" \
    DBEAVER_HOME=/deployment/software/dbeaver \
    DBEAVER_DATA=/deployment/software/dbeaver/data \
    WPS_HOME=/deployment/software/wps \
    VSCODE_HOME=/deployment/software/vscode \
    VSCODE_EXTENSIONS=/deployment/software/vscode/extensions \
    VSCODE_DATA=/deployment/software/vscode/data \
    APIFOX_HOME=/deployment/software/apifox \
    APIFOX_DATA=/deployment/software/apifox/data \
    PATH=/deployment/software/dbeaver:/deployment/software/code-server/bin:/deployment/bin:$PATH

ENTRYPOINT ["/init"]
