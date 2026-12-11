#!/bin/bash
###
# Install 圈圈 (Circle desktop client) from the vendor AppImage.
# Layer layout (COPY-friendly):
#   /deployment/software/circle/          # AppImage 解包后的 squashfs-root 内容
#   /deployment/bin/circle                # launcher (sets APPDIR/WebKit env)
#   /usr/share/applications/circle.desktop
#   /etc/xdg/autostart/circle.desktop     # 默认自启动
#
# Upstream: https://circle-dev.datagrand.com（x64 AppImage；当前 v6.3）
#   URL 里带 version/sha256 查询参数；构建时再对下载文件做一次 sha256 校验。
#
# 构建期解包 squashfs（unsquashfs），运行期不需要 FUSE，也不执行 AppImage
# runtime；AppImage 文件在同一个 RUN 内删除，不会进入镜像层。
#
# 更新方式：改 CIRCLE_APPIMAGE_URL / CIRCLE_SHA256 / CIRCLE_VERSION 后重建
# 桌面的 python-extension-pack 镜像；应用内自动更新不会替换镜像里的解包目录。
###
source /deployment/scripts/common.sh

setEnv(){
  case "$(uname -m)" in
    x86_64|amd64) ;;
    *)
      echo "圈圈只提供 x64 AppImage，当前架构 $(uname -m)，跳过安装"
      exit 0
      ;;
  esac

  export DEBIAN_FRONTEND=noninteractive
  export INSTALL_PATH=/deployment/software/circle
  export CIRCLE_VERSION="${CIRCLE_VERSION:-6.3}"
  export CIRCLE_SHA256="${CIRCLE_SHA256:?CIRCLE_SHA256 is required}"
  export CIRCLE_APPIMAGE_URL="${CIRCLE_APPIMAGE_URL:?CIRCLE_APPIMAGE_URL is required}"
}

installDeps(){
  # base-desktop 已有 GTK/Xfce；这里补齐 AppImage 解包和 WebKit/GTK 运行期依赖。
  pkg_update || return 1
  pkg_install \
    ca-certificates wget curl squashfs-tools \
    libgtk-3-0 libx11-6 libxcb1 libxtst6 \
    libnss3 libnspr4 libgbm1 libasound2t64 \
    libatk-bridge2.0-0 libatspi2.0-0 \
    libcups2 libdrm2 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 \
    libxkbcommon0 libpango-1.0-0 libcairo2 libexpat1 \
    libsecret-1-0 libnotify4 libdbus-1-3 libsoup-3.0-0 xdg-utils \
    || return 1
  pkg_clean
}

downloadAppImage(){
  local dest="$1" actual
  rm -f "${dest}"
  echo "Downloading 圈圈 v${CIRCLE_VERSION} from ${CIRCLE_APPIMAGE_URL}"
  if ! curl -fL --max-time 600 -o "${dest}" "${CIRCLE_APPIMAGE_URL}"; then
    echo "圈圈 AppImage 下载失败" >&2
    return 1
  fi
  actual="$(sha256sum "${dest}" | awk '{print $1}')"
  if [ "${actual}" != "${CIRCLE_SHA256}" ]; then
    echo "圈圈 AppImage sha256 不匹配：期望 ${CIRCLE_SHA256}，实际 ${actual}" >&2
    rm -f "${dest}"
    return 1
  fi
}

extractAppImage(){
  local appimage="$1" dest="$2" offset

  # 不执行 AppImage runtime：type-2 AppImage 的 ELF 头带 "AI\x02" 标记，
  # qemu-user 会拒绝；unsquashfs 直接读 squashfs，与构建架构无关。
  if command -v unsquashfs >/dev/null 2>&1; then
    while IFS= read -r offset; do
      [ -n "${offset}" ] || continue
      rm -rf "${dest}"
      if unsquashfs -q -o "${offset}" -d "${dest}" "${appimage}" >/dev/null 2>&1; then
        return 0
      fi
      echo "unsquashfs 在偏移 ${offset} 处未找到 squashfs superblock，尝试下一个" >&2
    done < <(grep -abo 'hsqs' "${appimage}" 2>/dev/null | cut -d: -f1)
  fi

  # 回退：x86_64 原生架构下让 AppImage runtime 自己解包
  echo "unsquashfs 不可用或解包失败，回退到 --appimage-extract" >&2
  rm -rf "${dest}"
  local dir
  dir="$(dirname "${dest}")"
  ( cd "${dir}" && "${appimage}" --appimage-extract >/dev/null ) || return 1
  [ -d "${dest}" ]
}

installCircle(){
  local work="/tmp/circle-extract"
  local appimage="/tmp/circle.AppImage"
  local root="${work}/squashfs-root"

  mkdir -p /deployment/software /deployment/bin
  rm -rf "${work}" "${INSTALL_PATH}"
  mkdir -p "${work}"

  downloadAppImage "${appimage}" || return 1
  chmod +x "${appimage}"
  extractAppImage "${appimage}" "${root}" || {
    echo "圈圈 AppImage 解包失败" >&2
    return 1
  }

  if [ ! -x "${root}/AppRun" ] || [ ! -x "${root}/usr/bin/circle-paseo" ]; then
    echo "圈圈 AppImage 目录结构不符合预期" >&2
    ls -la "${root}" >&2
    return 1
  fi

  mkdir -p "${INSTALL_PATH}"
  cp -a "${root}/." "${INSTALL_PATH}/"
  rm -rf "${work}" "${appimage}"

  write_cont_env CIRCLE_VERSION "${CIRCLE_VERSION}"
  write_cont_env CIRCLE_HOME "${INSTALL_PATH}"
  echo "圈圈 ${CIRCLE_VERSION} installed to ${INSTALL_PATH}"
}

initConfig(){
  local launcher="${INSTALL_PATH}/circle.sh"
  local autostart_sh="${INSTALL_PATH}/autostart.sh"
  local icon="${INSTALL_PATH}/圈圈.png"

  cat > "${launcher}" <<'CIRCLE_LAUNCHER'
#!/bin/bash
export CIRCLE_HOME="${CIRCLE_HOME:-/deployment/software/circle}"
# AppRun 会把 APPDIR 当成应用根目录；显式导出避免从其他 cwd 启动时探测失败。
export APPDIR="${CIRCLE_HOME}"
# VNC/无 GPU 环境：WebKit 合成器走软件渲染，避免 EGL/DRI 报错和黑屏。
export WEBKIT_DISABLE_COMPOSITING_MODE="${WEBKIT_DISABLE_COMPOSITING_MODE:-1}"
export GDK_BACKEND=x11
exec "${CIRCLE_HOME}/AppRun" "$@"
CIRCLE_LAUNCHER
  chmod +x "${launcher}"
  ln -sfn "${launcher}" /deployment/bin/circle

  # 等 Xfce/D-Bus 会话就绪再拉起；直接 exec 避免多一层常驻进程。
  cat > "${autostart_sh}" <<'CIRCLE_AUTOSTART'
#!/bin/bash
sleep 3
exec /deployment/bin/circle
CIRCLE_AUTOSTART
  chmod +x "${autostart_sh}"

  mkdir -p /usr/share/applications /etc/xdg/autostart
  cat > /usr/share/applications/circle.desktop <<CIRCLE_MENU
[Desktop Entry]
Version=1.0
Type=Application
Name=圈圈
Comment=连接圈子与智能体，打开本机协作工作区
Exec=/deployment/bin/circle
Icon=${icon}
Terminal=false
Categories=Network;
StartupWMClass=circle-paseo
MimeType=x-scheme-handler/circle-paseo;
CIRCLE_MENU

  cat > /etc/xdg/autostart/circle.desktop <<CIRCLE_XDG
[Desktop Entry]
Type=Application
Name=圈圈
Comment=圈圈桌面客户端（默认自启动）
Exec=${autostart_sh}
Terminal=false
Icon=${icon}
X-GNOME-Autostart-enabled=true
CIRCLE_XDG

  cat > "${INSTALL_PATH}/README.md" <<CIRCLE_README
# 圈圈 (Circle) layer

Installed from the vendor x64 AppImage, version **${CIRCLE_VERSION}**, at build time.
The AppImage is unpacked with \`unsquashfs\`; no FUSE is needed at runtime.

- Launcher: \`/deployment/bin/circle\`
- Desktop menu: \`/usr/share/applications/circle.desktop\`
- Auto-start: \`/etc/xdg/autostart/circle.desktop\` (runs after the Xfce session starts)
- User data: \`~/.local/share/com.datagrand.circle.paseo\` (persist \`/deployment/accounts/sam\`)
- Environment: \`CIRCLE_HOME\`, \`CIRCLE_VERSION\`

## 更新

镜像里的版本是构建期固定的。有新版本时：

1. 取新的 x64 AppImage URL 和 sha256；
2. 更新 \`deployment/common/desktop/python-extension-pack/Dockerfile\` 里的
   \`CIRCLE_APPIMAGE_URL\`、\`CIRCLE_SHA256\`、\`CIRCLE_VERSION\`（或在 CI 里传
   \`--build-arg\` 覆盖）；
3. 重建 \`deployment:<os>-desktop-python<series>-extension-pack\` 镜像。

应用内的自动更新不会替换这份解包目录；容器内建议以镜像为准。
CIRCLE_README

  echo "圈圈 launcher/desktop/autostart configured"
}

autoExecuteFunc setEnv installDeps installCircle initConfig
