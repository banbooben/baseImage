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


FROM ${REGISTRY}/${NAMESPACE}/base:${OS_TAG}

LABEL authors="sarmn"

ARG PYTHON_SERIES
# 运行期 uv 的默认源（用户进容器后 uv pip install 用）；清华源在部分网络会 403
ARG UV_DEFAULT_INDEX=https://mirrors.aliyun.com/pypi/simple
ENV UV_DEFAULT_INDEX=${UV_DEFAULT_INDEX}
ENV UV_LINK_MODE=copy


# 统一 ENV（避免分散定义导致 PATH/DISPLAY 互相覆盖）
ENV PATH=/deployment/software/code-server/bin:/deployment/bin:$PATH


COPY --from=pydeps /deployment/software/python /deployment/software/python

COPY --from=codeserver /deployment/software/code-server /deployment/software/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/code-server /etc/s6-overlay/s6-rc.d/code-server
COPY --from=codeserver /etc/s6-overlay/s6-rc.d/user/contents.d/code-server /etc/s6-overlay/s6-rc.d/user/contents.d/code-server

# 启用 sshd（s6-overlay v3 用空文件标记启用）
RUN mkdir -p /deployment/bin; \
    : > /etc/s6-overlay/s6-rc.d/user/contents.d/sshd; \
    ln -s /deployment/software/code-server/bin/code-server /deployment/bin/code-server; \
    ln -s /deployment/software/python/bin/python${PYTHON_SERIES} /deployment/bin/python3; \
    ln -s /deployment/software/python/bin/pip${PYTHON_SERIES} /deployment/bin/pip3

ENTRYPOINT ["/init"]
