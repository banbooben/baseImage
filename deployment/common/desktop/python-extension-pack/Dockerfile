ARG REGISTRY=registry.cn-hangzhou.aliyuncs.com
ARG NAMESPACE=sarmn
# OS_TAG 产物标签后缀：本层与上游各层（base / language / software / middleware）
#        的标签统一由它派生，例如 base:<OS_TAG>-desktop、language:<OS_TAG>-python-3.12
ARG OS_TAG=noble
# PYTHON_SERIES 必填（如 3.12）：上游 language 镜像与 python/pip 链接名都由它派生
ARG PYTHON_SERIES

FROM ${REGISTRY}/${NAMESPACE}/software:${OS_TAG}-code-server AS codeserver
FROM ${REGISTRY}/${NAMESPACE}/language:${OS_TAG}-python-${PYTHON_SERIES} AS python

# ── Python 第三方包（独立阶段）──────────────────────────────────────────
# 依赖用 uv 管理，清单与锁文件在 deployment/python-deps/（desktop/server 共用）：
#   pyproject.toml  依赖声明；改完在 deployment/python-deps 里执行
#                   `uv lock --default-index https://mirrors.aliyun.com/pypi/simple`
#   uv.lock         锁定版本，构建时 --frozen 保证可复现（源要和 PYPI_INDEX 一致）
# 在 language 镜像里装好依赖，最终镜像只 COPY 整个 Python 前缀：
#   - uv 缓存、下载的 wheel、安装临时文件都留在这个阶段，不会进产物；
#   - --only-binary=:all: 只接受 wheel，amd64/arm64 都不需要现场编译；
#   - uv 默认不生成 .pyc，也少占一点体积。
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


FROM ${REGISTRY}/${NAMESPACE}/base:${OS_TAG}-desktop

LABEL authors="sarmn"

ARG PYTHON_SERIES
# 运行期 uv 的默认源（用户进容器后 uv pip install 用）；清华源在部分网络会 403
ARG UV_DEFAULT_INDEX=https://mirrors.aliyun.com/pypi/simple
ENV UV_DEFAULT_INDEX=${UV_DEFAULT_INDEX}
ENV UV_LINK_MODE=copy

ARG DBEAVER_PIN_VERSION
# 驱动预取：默认全部常用库；DBEAVER_DRIVER_IDS 传逗号分隔的 driver id 可裁剪
ARG DBEAVER_DRIVER_IDS
ARG MAVEN_CENTRAL_PRIMARY
ARG MAVEN_CENTRAL_FALLBACK
ARG WPS_PIN_VERSION
ARG WPS_DEB_URL
# openEuler 侧用 rpm；WPS_PKG_URL 是两者通用的覆盖项，优先级最高
ARG WPS_RPM_URL
ARG WPS_PKG_URL
ARG VSCODE_PIN_VERSION
# Apifox 官方只提供 -latest 包；需要钉版本时指向自建镜像的 zip。
# 默认下载源是阿里云 OSS CDN，FALLBACK 为官方站点（部分地区会返回下载验证页）。
ARG APIFOX_DOWNLOAD_URL
ARG APIFOX_DOWNLOAD_URL_FALLBACK
# 圈圈（Circle）桌面客户端：vendor 只提供 x64 AppImage，构建期解包；arm64 构建设置
# 为空/跳过。升级版本时同时改 URL、SHA256、VERSION 三个默认值（或 CI --build-arg 覆盖）。
# 默认 URL 里的 sha256 查询参数与 CIRCLE_SHA256 保持一致。
ARG CIRCLE_APPIMAGE_URL="https://circle-dev.datagrand.com/api/app-downloads/linux?arch=x64&client=local-agent&file=%E5%9C%88%E5%9C%88_v6.3_x64.AppImage&sha256=3bd50ee91fa157a2e11fb0fa5cf9b9fd68ef364bcdc182a26afdeb6de50f3e09&view=download"
ARG CIRCLE_SHA256="3bd50ee91fa157a2e11fb0fa5cf9b9fd68ef364bcdc182a26afdeb6de50f3e09"
ARG CIRCLE_VERSION="6.3"
# 仅用于手动强制重下（URL 是版本化的，通常不需要）；留空不破坏缓存
ARG CIRCLE_CACHE_BUST=""

# install chrome、 dbeaver、wps、vscode、apifox
COPY ./images/software/desktop/install_chrome.sh /tmp/install_chrome.sh
COPY ./images/software/desktop/install_dbeaver.sh /tmp/install_dbeaver.sh
COPY ./images/software/desktop/dbeaver_prefetch.py /tmp/dbeaver_prefetch.py
COPY ./images/software/desktop/install_wps.sh /tmp/install_wps.sh
COPY ./images/software/desktop/install_vscode.sh /tmp/install_vscode.sh
COPY ./images/software/desktop/install_apifox.sh /tmp/install_apifox.sh
COPY ./images/software/desktop/install_circle.sh /tmp/install_circle.sh

RUN set -eux; \
    /bin/bash /tmp/install_chrome.sh; \
    /bin/bash /tmp/install_wps.sh; \
    /bin/bash /tmp/install_vscode.sh; \
    /bin/bash /tmp/install_apifox.sh; \
    ldconfig;

# DBeaver 单独一层：DBEAVER_CACHE_BUST 变化（CI 传 run_id）只重建驱动预取，
# 不必连带重下 chrome/WPS/VS Code/Apifox
ARG DBEAVER_CACHE_BUST
RUN set -eux; \
    echo "dbeaver driver cache bust: ${DBEAVER_CACHE_BUST}"; \
    /bin/bash /tmp/install_dbeaver.sh; \
    ldconfig

# 圈圈单独一层：vendor AppImage 较大（约 678MB），解包后约 2GB；更新版本时只需
# 重下/重解包这一层，不影响 chrome/WPS/VS Code/Apifox/DBeaver 的缓存。
RUN set -eux; \
    echo "circle version: ${CIRCLE_VERSION}"; \
    echo "circle sha256: ${CIRCLE_SHA256}"; \
    echo "circle url: ${CIRCLE_APPIMAGE_URL}"; \
    echo "circle cache bust: ${CIRCLE_CACHE_BUST}"; \
    /bin/bash /tmp/install_circle.sh; \
    ldconfig

# 统一 ENV（避免分散定义导致 PATH/DISPLAY 互相覆盖）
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
    CIRCLE_HOME=/deployment/software/circle \
    DISPLAY=:1 \
    PATH=/deployment/software/dbeaver:/deployment/software/code-server/bin:/deployment/bin:$PATH


COPY --from=pydeps /deployment/software/python /deployment/software/python

COPY --from=codeserver /deployment/software/code-server /deployment/software/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/code-server /etc/s6-overlay/s6-rc.d/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/user/contents.d/code-server /etc/s6-overlay/s6-rc.d/user/contents.d/code-server

# 启用 sshd（s6-overlay v3 用空文件标记启用）
RUN : > /etc/s6-overlay/s6-rc.d/user/contents.d/sshd; \
    ln -s /deployment/software/code-server/bin/code-server /deployment/bin/code-server; \
    ln -s /deployment/software/python/bin/python${PYTHON_SERIES} /deployment/bin/python3; \
    ln -s /deployment/software/python/bin/pip${PYTHON_SERIES} /deployment/bin/pip3

ENTRYPOINT ["/init"]
