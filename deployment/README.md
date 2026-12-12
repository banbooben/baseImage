# Deployment — 场景化开发镜像

在分层镜像基础上，组合多个软件为**开箱即用**的场景镜像。Dockerfile 位于 `deployment/common/` 下，构建上下文为仓库根目录。

> 目录名是 `common/` 而不是某个发行版代号：这些 Dockerfile 本身发行版中性，靠
> `--build-arg OS_TAG=<os>` 分出 Ubuntu / openEuler 两套镜像。下文 tag 里的
> **`<os>`** 取 `noble`（Ubuntu 24.04）或 `openeuler-24.03`，详见
> [主 README 的 openEuler 支持](../README.md#openeuler-支持)。

## 镜像列表

### 桌面开发环境

基于 `base:<os>-desktop`，含 Xfce 桌面 + VNC/noVNC + 中文输入法。

| 镜像 | Dockerfile | 包含组件 |
| --- | --- | --- |
| `deployment:<os>-desktop-python3.14-extension-pack` | [desktop/python-extension-pack/Dockerfile](common/desktop/python-extension-pack/Dockerfile)（`PYTHON_SERIES=3.14`） | Python 3.14 + code-server + SSH + Chrome + DBeaver + WPS + VS Code + Apifox |

### 服务器开发环境

基于 `base:<os>`，纯命令行环境。

| 镜像 | Dockerfile | 包含组件 |
| --- | --- | --- |
| `deployment:<os>-server-python3.14-extension-pack` | [server/python-extension-pack/Dockerfile](common/server/python-extension-pack/Dockerfile)（`PYTHON_SERIES=3.14`） | Python 3.14 + code-server + SSH |
| `deployment:<os>-server-nginx-code` | [server/nginx-code/openresty-nginx](common/server/nginx-code/openresty-nginx) | OpenResty + code-server |

## 构建

下列命令里的 `<os>` 自行替换为 `noble` 或 `openeuler-24.03`；派生层不必传
`BASE_OS_IMAGE`，`OS_TAG` 会逐层透传。

```bash
export REGISTRY=registry.cn-hangzhou.aliyuncs.com NAMESPACE=sarmn

# Desktop + Python 3.14
docker build \
  -f deployment/common/desktop/python-extension-pack/Dockerfile \
  -t $REGISTRY/$NAMESPACE/deployment:<os>-desktop-python3.14-extension-pack \
  --build-arg REGISTRY=$REGISTRY --build-arg NAMESPACE=$NAMESPACE \
  --build-arg OS_TAG=<os> --build-arg PYTHON_SERIES=3.14 .

# Server + Python 3.14
docker build \
  -f deployment/common/server/python-extension-pack/Dockerfile \
  -t $REGISTRY/$NAMESPACE/deployment:<os>-server-python3.14-extension-pack \
  --build-arg REGISTRY=$REGISTRY --build-arg NAMESPACE=$NAMESPACE \
  --build-arg OS_TAG=<os> --build-arg PYTHON_SERIES=3.14 .

```

## 使用

### 桌面环境

```bash
docker run -d --name dev-desktop \
  -p 6080:6080 -p 8080:8080 -p 2222:22 \
  -v $(pwd)/workspace:/deployment/workspace \
  -v $(pwd)/sam-home:/deployment/accounts/sam \
  $REGISTRY/$NAMESPACE/deployment:<os>-desktop-python3.14-extension-pack
# → http://localhost:6080 noVNC 桌面
# → http://localhost:8080 code-server（需 -e PASSWORD=...）
# → ssh sam@localhost -p 2222（仅密钥登录）
#
# 默认 VNC 密码为 Sam.5H8g，可直接访问；生产环境用 -e VNC_PASSWORD=... 覆盖。
# 也可以挂载密码文件（优先级更高，文件需 0600）：
#   mkdir -p sam-home/.vnc
#   printf '你的密码' | vncpasswd -f > sam-home/.vnc/passwd
#   chmod 600 sam-home/.vnc/passwd
# 需要 sam 密码登录时加 -e SAM_PASSWORD=...（同时开启 SSH 密码登录、sudo 需密码）。
```

### 服务器环境

```bash
docker run -d --name dev-server \
  -p 8080:8080 -p 2222:22 \
  -v $(pwd)/workspace:/deployment/workspace \
  $REGISTRY/$NAMESPACE/deployment:<os>-server-python3.14-extension-pack
# → http://localhost:8080 code-server（需 -e PASSWORD=...）
# → ssh sam@localhost -p 2222（仅密钥登录）
```

### OpenResty + code-server

```bash
docker run -d --name nginx-code \
  -p 80:80 -p 8080:8080 \
  $REGISTRY/$NAMESPACE/deployment:<os>-server-nginx-code
# → http://localhost:80   OpenResty
# → http://localhost:8080 code-server
```

## 持久化挂载

桌面开发环境里需要持久化的不止 `workspace`：VNC/SSH 凭据、code-server 用户配置、
圈圈的登录密钥和本机 Agent 数据都在 `sam` 家目录；Chrome/DBeaver/VS Code/Apifox 也有
各自的 profile。容器重建后这些目录会回到镜像初始状态，所以建议按下面的清单挂载。

### 路径清单

| 容器路径 | 内容 | 是否必须 | 推荐挂载方式 |
|---|---|---|---|
| `/deployment/accounts/sam` | VNC 密码、SSH 密钥、code-server 用户配置、各应用 XDG 配置、**圈圈登录密钥和 local-agent 数据** | 必须 | 命名卷 `sam-home` |
| `/deployment/workspace` | 代码/工作区 | 必须 | 命名卷或 bind mount |
| `/deployment/software/code-server/extensions` | code-server 已安装扩展（镜像已预置） | 建议 | 命名卷 `code-server-extensions` |
| `/deployment/software/chrome/data` | Chrome 用户目录 | 可选 | 命名卷 |
| `/deployment/software/dbeaver/data` | DBeaver 配置 + 构建期预取的 JDBC 驱动 | 可选 | 命名卷（保留预取驱动） |
| `/deployment/software/vscode/data` | VS Code 用户数据 | 可选 | 命名卷 |
| `/deployment/software/vscode/extensions` | VS Code 预装扩展 | 可选 | 命名卷（保留预装扩展） |
| `/deployment/software/apifox/data` | Apifox 用户数据 | 可选 | 命名卷 |

圈圈的路径可以直接记成：

- 数据：`~/.local/share/com.datagrand.circle.paseo`
- 配置/更新计划：`~/.config/com.datagrand.circle.paseo`

它们都在 `/deployment/accounts/sam` 里，挂好 `sam-home` 就够了，**不需要**单独挂圈圈目录。

### 不要挂载

| 路径 | 原因 |
|---|---|
| `/deployment/software/circle` | 圈圈 AppImage 解包目录，属于镜像版本；挂卷会锁死旧版本，升级镜像不生效 |
| `/deployment/software/python` | 运行时由镜像管理 |
| `/deployment/software` 整体 | 会把所有软件版本一起锁死；只挂上面具体的 `*/data` |
| `/deployment/logs` | 已从 base 镜像移除；RDP 日志在 sam 家目录的 `~/.local/state/rdp` |

### compose 示例

```yaml
name: desktop-extension-pack

services:
  desktop:
    # 本地刚构建的镜像：IMAGE=local-test/deployment:noble-desktop-python3.14-extension-pack
    image: ${IMAGE:-registry.cn-hangzhou.aliyuncs.com/sarmn/deployment:noble-desktop-python3.14-extension-pack}
    container_name: dev-desktop
    hostname: dev-desktop
    restart: unless-stopped
    shm_size: "2gb"

    ports:
      # 默认只监听本机；其它服务器访问设 BIND_ADDR=0.0.0.0
      - "${BIND_ADDR:-127.0.0.1}:6080:6080"   # noVNC 网页桌面
      - "${BIND_ADDR:-127.0.0.1}:8080:8080"   # code-server
      # - "${BIND_ADDR:-127.0.0.1}:2222:22"   # SSH，需要时再开

    environment:
      TZ: "${TZ:-Asia/Shanghai}"
      PUID: "${PUID:-1000}"                  # 与宿主机目录属主对齐
      PGID: "${PGID:-1000}"
      RESOLUTION: "${RESOLUTION:-1920x1080}"
      VNC_PASSWORD: "${VNC_PASSWORD:-Sam.5H8g}"     # TigerVNC 只取前 8 个字符
      PASSWORD: "${CODE_SERVER_PASSWORD:-Sam.5H8g}" # code-server 必需
      # SAM_PASSWORD: "..."                  # 设置后 sam 可密码登录 SSH，且 sudo 要密码

    volumes:
      - sam-home:/deployment/accounts/sam
      - workspace:/deployment/workspace

      # 可选应用数据（命名卷首次挂载会自动复制镜像里的初始内容）
      - code-server-extensions:/deployment/software/code-server/extensions
      - chrome-data:/deployment/software/chrome/data
      - dbeaver-data:/deployment/software/dbeaver/data
      - vscode-data:/deployment/software/vscode/data
      - vscode-extensions:/deployment/software/vscode/extensions
      - apifox-data:/deployment/software/apifox/data

volumes:
  sam-home:
  workspace:
  code-server-extensions:
  chrome-data:
  dbeaver-data:
  vscode-data:
  vscode-extensions:
  apifox-data:
```

### 命名卷与 bind mount

优先用**命名卷**。Docker 在新命名卷第一次挂载时会把镜像里对应目录的内容复制进去，
所以 `sam/.vnc/xstartup`、code-server 扩展、DBeaver 预取驱动、VS Code 预装扩展都会带过去。

不要用**空的宿主机目录** bind mount `/deployment/accounts/sam`：那会把镜像里的
`.vnc/xstartup` 遮掉，VNC 会话起不来。确实要用 bind mount 时，先 seed：

```bash
docker create --name seed $REGISTRY/$NAMESPACE/deployment:<os>-desktop-python3.14-extension-pack
mkdir -p /srv/dev-desktop/sam-home
docker cp seed:/deployment/accounts/sam/. /srv/dev-desktop/sam-home/
docker rm seed
chown -R 1000:1000 /srv/dev-desktop/sam-home   # 与 PUID/PGID 对齐
```

同理，bind mount 空的 `dbeaver/data`、`vscode/extensions` 会丢掉镜像预置内容。

### 两个运行时细节

- **VNC 密码优先级**：持久化的 `sam/.vnc/passwd` 优先于 `VNC_PASSWORD`。如果卷里已有
  密码文件，改环境变量不会生效；要换密码，先删掉 `sam-home` 里的 `.vnc/passwd`。
- **升级镜像**：只替换镜像/容器，保留 `sam-home`、`workspace` 和各 `*/data` 卷。圈圈的
  新版本通过重建镜像进入，登录状态和 Agent 数据都在 `sam-home` 里，不会丢。

## 目录结构

```text
deployment/common/
├── desktop/
│   └── python-extension-pack/
│       └── Dockerfile                # PYTHON_SERIES 必填（3.14）
└── server/
    ├── nginx-code/
    │   └── openresty-nginx
    └── python-extension-pack/
        └── Dockerfile                # PYTHON_SERIES 必填（3.14）
```

## 依赖关系

`<os>` 目前只有 `noble`（openEuler 24.03 已停用，2026-11），走这张图：

```text
<os> 上游镜像 ──► base:<os> ──► base:<os>-desktop
                     │                    │
                     ▼                    ▼
          language:<os>-python-3.1x   software:<os>-code-server
                     │           software:<os>-chrome
                     │           software:<os>-dbeaver
                     │           software:<os>-wps
                     │           software:<os>-vscode
                     │                    │
                     ▼                    ▼
                deployment ── (COPY --from 各层)
```

> **钉钉数字同事**：桌面版的 `-dingtalk-hermes` 变体已移除，只保留 server 版
> `software:resolute-dingtalk-hermes`（`FROM base:resolute`，Ubuntu 26.04），由独立的
> `build-dingtalk-hermes-images.yml` 单独构建。运行期由 s6 常驻两个服务：hermes gateway
> 与 dingtalk-bridge 群桥。

