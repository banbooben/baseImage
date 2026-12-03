ARG REGISTRY=registry.cn-hangzhou.aliyuncs.com
ARG NAMESPACE=sarmn
# OS_TAG     产物标签后缀：base:<OS_TAG> / language:<OS_TAG>-python-<PYTHON_SERIES>[-ft] …
# BASE_IMAGE 上游 base 镜像（桌面链为 base:<OS_TAG>-desktop）。Ubuntu 与 openEuler
#            的差异只在这里，安装脚本靠 /etc/os-release 自行分派（见 images/common.sh）
ARG OS_TAG=noble
ARG BASE_IMAGE=${REGISTRY}/${NAMESPACE}/base:${OS_TAG}
# 安装阶段从 python-build-standalone 下载预编译包（uv 管理），不再源码编译；
# 最终产物仍只用 runtime 档，不携带 gcc / -dev 头文件。
ARG RUNTIME_IMAGE=${REGISTRY}/${NAMESPACE}/base:${OS_TAG}-runtime
FROM ${BASE_IMAGE} AS builder

# PYTHON_SERIES 必填（如 3.12）；free-threaded 构建（tag 后缀 -ft）加 PYTHON_DISABLE_GIL=true
ARG PYTHON_SERIES
ARG PYTHON_DISABLE_GIL=false
# 期望的 patch 版本（CI 从 python.org 解析后传入）。uv 的可用清单里没有这个
# patch 时会回落到该系列最新可安装版本；需要严格锁定就确保 uv 版本足够新。
ARG PYTHON_PIN_VERSION
# python-build-standalone 下载源镜像；留空走 uv 默认源（releases.astral.sh）。
# 格式要求与 uv 的 --mirror 一致，可以是 file:///path 指向本地目录。
ARG PYTHON_INSTALL_MIRROR=""

COPY ./images/common.sh /deployment/scripts/common.sh
COPY ./images/languages/python/install_python.sh /tmp/install_python.sh

RUN set -eux ;\
    PYTHON_INSTALL_MIRROR="${PYTHON_INSTALL_MIRROR}" /bin/bash /tmp/install_python.sh ;\
    echo 'source /deployment/scripts/common.sh' >> /etc/bash.bashrc

FROM ${RUNTIME_IMAGE}
LABEL authors="sarmn"

ARG PYTHON_SERIES

# uv-python 里只剩一条指向 python 的兼容软链：python-build-standalone 的
# _sysconfigdata 记录的是安装时路径，保留它 LIBDIR/INCLUDEPY 才有效。
COPY --from=builder /deployment/software/uv-python /deployment/software/uv-python
COPY --from=builder /deployment/software/python /deployment/software/python
COPY --from=builder /etc/cont-env.d/PYTHON_VERSION /etc/cont-env.d/PYTHON_VERSION
COPY --from=builder /etc/cont-env.d/PYTHON_SERIES /etc/cont-env.d/PYTHON_SERIES
ENV PATH="/deployment/software/python/bin:$PATH" \
    PYTHONPATH="/deployment/software/python/lib/python${PYTHON_SERIES}/site-packages" \
    PYTHON_SERIES=${PYTHON_SERIES}

ENTRYPOINT ["/init"]
CMD ["python3"]
