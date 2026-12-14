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

# resolute 的 libxml2 soname 是 16，而 WPS 11.1 仍链接 libxml2.so.2。
# 从 noble 基座取 libxml2 2.9 + ICU74，放到 WPS 自己的 office6（LD_LIBRARY_PATH
# 第一位），只影响 WPS 进程，不污染系统库。
FROM ${REGISTRY}/${NAMESPACE}/base:${TOOLCHAIN_OS_TAG} AS noblelibs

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
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gnome-terminal; \
    DEBIAN_FRONTEND=noninteractive apt-get remove -y ptyxis || true; \
    rm -rf /var/lib/apt/lists/*; \
    chmod 0755 /etc/cont-init.d/05-dbus-system /etc/cont-init.d/07-rdp-home; \
    ldconfig

RUN set -eux; \
    /bin/bash /tmp/install_chrome.sh; \
    /bin/bash /tmp/install_wps.sh; \
    /bin/bash /tmp/install_vscode.sh; \
    /bin/bash /tmp/install_apifox.sh; \
    ldconfig

# DBeaver 单独一层：DBEAVER_CACHE_BUST 变化时只重建驱动预取层
RUN set -eux; \
    echo "dbeaver driver cache bust: ${DBEAVER_CACHE_BUST}"; \
    /bin/bash /tmp/install_dbeaver.sh; \
    ldconfig

# WPS 的 libxml2 ABI 兼容层（resolute 只有 libxml2.so.16）
COPY --from=noblelibs /usr/lib/x86_64-linux-gnu/libxml2.so.2.9.14 /deployment/software/wps/opt/office6/
COPY --from=noblelibs /usr/lib/x86_64-linux-gnu/libicuuc.so.74.2 /deployment/software/wps/opt/office6/
COPY --from=noblelibs /usr/lib/x86_64-linux-gnu/libicudata.so.74.2 /deployment/software/wps/opt/office6/
RUN set -eux; \
    cd /deployment/software/wps/opt/office6; \
    ln -sfn libxml2.so.2.9.14 libxml2.so.2; \
    ln -sfn libicuuc.so.74.2 libicuuc.so.74; \
    ln -sfn libicudata.so.74.2 libicudata.so.74; \
    ldconfig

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
