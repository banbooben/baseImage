#!/bin/bash
#
# install-circle.sh — 安装/更新圈圈（Circle）AppImage，并在 GNOME/RDP 会话中启动。
#
# 适用场景：headless GNOME + RDP 的容器。脚本会：
#   1. 从挂载路径（CIRCLE_APPIMAGE）或常见目录查找 AppImage；
#   2. 用 AppImage 自带的 --appimage-extract 解包，按哈希判断是否需要更新；
#   3. 修复本镜像特有的两个问题：
#      - AppImage 自带旧版 libwayland-client，Mesa libEGL 加载失败 → 窗口空白；
#      - AppImage 的 GTK hook 强制 GDK_BACKEND=x11，XWayland 下 WebKit 输入不可用
#        → 页面可见但输入框点不动；
#   4. 写入启动器 / 桌面入口 / 自启动入口；
#   5. 等 GNOME 会话就绪后，以桌面用户身份启动圈圈。
#
# 可以放在 s6 的 /etc/cont-init.d/ 里后台执行（见 09-circle），也可以在
# 容器启动后手动执行：
#
#   /deployment/bin/install-circle --appimage /opt/circle/quanquan.AppImage
#
# 参数：
#   --appimage PATH     指定 AppImage（默认读 CIRCLE_APPIMAGE，或自动查找）
#   --user NAME         桌面用户（默认 sam）
#   --install-dir DIR   安装目录（默认 /deployment/software/circle）
#   --start             兼容旧脚本（默认行为，可不传）
#   --no-start          只安装，不启动
#   --no-links          不写 /deployment/bin、桌面和自启动入口（测试用）
#   --wait SECONDS      等待 GNOME 会话的秒数（默认 180）
#   --force             即使 AppImage 哈希未变也重新解包
#   -h, --help          显示帮助
#
# 环境变量等价项：CIRCLE_APPIMAGE、CIRCLE_USER、CIRCLE_INSTALL_DIR、
# CIRCLE_START（0/1）、CIRCLE_LINKS（0/1）、CIRCLE_WAIT。
#
set -euo pipefail

TARGET_USER="${CIRCLE_USER:-sam}"
INSTALL_DIR="${CIRCLE_INSTALL_DIR:-/deployment/software/circle}"
APPIMAGE="${CIRCLE_APPIMAGE:-}"
DO_START="${CIRCLE_START:-1}"
DO_LINKS="${CIRCLE_LINKS:-1}"
WAIT_SECONDS="${CIRCLE_WAIT:-180}"
FORCE=0
LOG=""

usage() {
  sed -n '2,45p' "$0" | sed 's/^# \{0,1\}//'
}

log() {
  local msg
  msg="[$(date '+%F %T')] $*"
  printf '%s\n' "$msg" >&2
  if [ -n "$LOG" ]; then
    printf '%s\n' "$msg" >>"$LOG" 2>/dev/null || true
  fi
}

die() {
  log "ERROR: $*"
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --appimage)    APPIMAGE="${2:?--appimage 需要路径}"; shift 2 ;;
    --user)        TARGET_USER="${2:?--user 需要用户名}"; shift 2 ;;
    --install-dir) INSTALL_DIR="${2:?--install-dir 需要路径}"; shift 2 ;;
    --wait)        WAIT_SECONDS="${2:?--wait 需要秒数}"; shift 2 ;;
    --start)       DO_START=1; shift ;;
    --no-start)    DO_START=0; shift ;;
    --no-links)    DO_LINKS=0; shift ;;
    --force)       FORCE=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "未知参数: $1" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "请以 root 运行（需要写 /deployment/bin、/usr/share/applications 等）"
id -u "$TARGET_USER" >/dev/null 2>&1 || die "用户不存在: $TARGET_USER"

HOME_DIR="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
GROUP="$(id -gn "$TARGET_USER")"
UID_NUM="$(id -u "$TARGET_USER")"
STATE_DIR="$HOME_DIR/.local/state"
RUNTIME_DIR="/run/user/$UID_NUM"

mkdir -p "$STATE_DIR"
chown "$TARGET_USER:$GROUP" "$STATE_DIR" 2>/dev/null || true
LOG="$STATE_DIR/circle-bootstrap.log"
touch "$LOG"
chown "$TARGET_USER:$GROUP" "$LOG" 2>/dev/null || true

# 防止 s6 重复触发或手动执行时并发安装
exec 200>"$STATE_DIR/circle-bootstrap.lock"
flock -n 200 || { log "已有安装进程在运行，退出"; exit 0; }
chown "$TARGET_USER:$GROUP" "$STATE_DIR/circle-bootstrap.lock" 2>/dev/null || true

installed_bin() { printf '%s\n' "$INSTALL_DIR/usr/bin/circle-paseo"; }

# 从 gnome-shell 的 /proc/<pid>/environ 读取会话环境
session_env() {
  local pid="$1" key="$2"
  [ -r "/proc/$pid/environ" ] || return 0
  # cont-init 以 root 运行，但部分宿主机（hidepid / ptrace_scope）下 root 也
  # 读不到其他用户的 environ；改用目标用户读自己的 /proc。
  runuser -u "$TARGET_USER" -- /bin/cat "/proc/$pid/environ" 2>/dev/null \
    | tr '\0' '\n' 2>/dev/null \
    | sed -n "s/^${key}=//p" | head -n1 || true
}

elf_machine() {
  local f="$1" m
  if command -v readelf >/dev/null 2>&1; then
    readelf -h "$f" 2>/dev/null | sed -n 's/.*Machine:[[:space:]]*//p' | head -n1
  else
    m="$(od -An -tx1 -j18 -N2 "$f" 2>/dev/null | tr -d ' \n')"
    case "$m" in
      3e00) printf '%s\n' "Advanced Micro Devices X86-64" ;;
      b700) printf '%s\n' "AArch64" ;;
      *)    printf '%s\n' "unknown($m)" ;;
    esac
  fi
}

find_appimage() {
  if [ -n "$APPIMAGE" ]; then
    [ -r "$APPIMAGE" ] || die "AppImage 不可读: $APPIMAGE"
    printf '%s\n' "$APPIMAGE"
    return 0
  fi
  local dirs=("$HOME_DIR/Desktop" "$INSTALL_DIR" "/opt/circle" "/mnt/circle")
  local best="" best_t=0 d f t
  for d in "${dirs[@]}"; do
    [ -d "$d" ] || continue
    while IFS= read -r -d '' f; do
      t="$(stat -c %Y "$f" 2>/dev/null || printf '0')"
      if [ "$t" -gt "$best_t" ]; then
        best="$f"
        best_t="$t"
      fi
    done < <(find "$d" -maxdepth 2 -type f -iname '*.AppImage' \
               \( -iname '*quanquan*' -o -iname '*circle*' \) -print0 2>/dev/null)
  done
  [ -n "$best" ] && printf '%s\n' "$best"
}

fix_tree() {
  local root="$1" hook wl d
  hook="$root/apprun-hooks/linuxdeploy-plugin-gtk.sh"
  if [ -f "$hook" ] && grep -q 'GDK_BACKEND=x11' "$hook"; then
    sed -i 's|export GDK_BACKEND=x11|export GDK_BACKEND="${GDK_BACKEND:-x11}"|' "$hook"
    log "已修正 AppImage GTK hook：GDK_BACKEND 允许由环境覆盖"
  fi
  for d in "$root/usr/lib" "$root/usr/lib/"*-linux-gnu; do
    [ -d "$d" ] || continue
    wl="$d/libwayland-client.so.0"
    if [ -e "$wl" ]; then
      mv "$wl" "$wl.bundled"
      log "已禁用 AppImage 旧版 libwayland-client: $wl"
    fi
  done
}

stop_circle() {
  pgrep -u "$TARGET_USER" -x circle-paseo >/dev/null 2>&1 || return 0
  log "停止正在运行的圈圈..."
  pkill -u "$TARGET_USER" -x circle-paseo 2>/dev/null || true
  local i
  for i in $(seq 1 20); do
    pgrep -u "$TARGET_USER" -x circle-paseo >/dev/null 2>&1 || return 0
    sleep 0.5
  done
  pkill -9 -u "$TARGET_USER" -x circle-paseo 2>/dev/null || true
  sleep 0.5
}

install_appimage() {
  local app="$1" sha="$2" live=0 tmp src machine rc=0 bak="" app_rel=""
  local inst_abs app_abs
  [ "$INSTALL_DIR" = "/deployment/software/circle" ] && live=1
  # AppImage 本身放在安装目录里时，替换目录会把它一起挪进备份；记下相对路径，
  # 装好后硬链接（或复制）回新目录，避免下次启动找不到包。
  inst_abs="$(readlink -f -- "$INSTALL_DIR" 2>/dev/null || printf '%s' "$INSTALL_DIR")"
  app_abs="$(readlink -f -- "$app" 2>/dev/null || printf '%s' "$app")"
  case "$app_abs" in
    "$inst_abs"/*) app_rel="${app_abs#"$inst_abs"/}" ;;
  esac
  log "准备安装: $app"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/circle-install.XXXXXX")"
  chmod 0700 "$tmp"
  chown "$TARGET_USER:$GROUP" "$tmp"
  cp -f --reflink=auto "$app" "$tmp/app.AppImage" 2>/dev/null || cp -f "$app" "$tmp/app.AppImage"
  chmod 0755 "$tmp/app.AppImage"
  chown "$TARGET_USER:$GROUP" "$tmp/app.AppImage"
  log "解包 AppImage（可能需要几十秒）..."
  runuser -u "$TARGET_USER" -- env HOME="$HOME_DIR" XDG_RUNTIME_DIR="$RUNTIME_DIR" \
    bash -c 'cd "$1" && ./app.AppImage --appimage-extract' _ "$tmp" >>"$LOG" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -d "$tmp/squashfs-root" ]; then
    rm -rf "$tmp"
    die "AppImage 解包失败，详见 $LOG"
  fi
  src="$tmp/squashfs-root"
  [ -x "$src/usr/bin/circle-paseo" ] || { rm -rf "$tmp"; die "解包后找不到 usr/bin/circle-paseo"; }
  machine="$(elf_machine "$src/usr/bin/circle-paseo")"
  case "$(uname -m)" in
    x86_64)  case "$machine" in *X86-64*)  ;; *) rm -rf "$tmp"; die "架构不匹配：$machine（需要 x86-64）" ;; esac ;;
    aarch64) case "$machine" in *AArch64*) ;; *) rm -rf "$tmp"; die "架构不匹配：$machine（需要 AArch64）" ;; esac ;;
    *)       log "警告：未验证的主机架构 $(uname -m)，继续" ;;
  esac
  fix_tree "$src"

  # 替换前再停一次，避免自启动在解包期间把旧版本拉起来
  if [ "$live" = 1 ]; then
    stop_circle
  fi
  mkdir -p "$(dirname "$INSTALL_DIR")"

  # Docker 命名卷是挂载点，不能对挂载点本身 mv（EBUSY）。这种情况下改为
  # “备份目录内容 → 清空 → 把新树复制进去”；非挂载目录仍用整目录 rename。
  local is_mount=0
  if command -v mountpoint >/dev/null 2>&1; then
    mountpoint -q "$INSTALL_DIR" 2>/dev/null && is_mount=1
  elif [ "$(stat -c %d "$INSTALL_DIR" 2>/dev/null)" != "$(stat -c %d "$(dirname "$INSTALL_DIR")" 2>/dev/null)" ]; then
    is_mount=1
  fi

  if [ "$is_mount" = 1 ]; then
    mkdir -p "$INSTALL_DIR"
    if [ -n "$(find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
      bak="${INSTALL_DIR}.bak-$(date +%Y%m%d-%H%M%S)"
      mkdir -p "$bak"
      find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -exec mv -t "$bak" -- {} +
      log "旧版本内容已备份: $bak"
    fi
    cp -a --reflink=auto "$src/." "$INSTALL_DIR/" 2>/dev/null \
      || cp -a "$src/." "$INSTALL_DIR/"
    rm -rf "$src"
  else
    if [ -e "$INSTALL_DIR" ] || [ -L "$INSTALL_DIR" ]; then
      bak="${INSTALL_DIR}.bak-$(date +%Y%m%d-%H%M%S)"
      if mv "$INSTALL_DIR" "$bak" 2>/dev/null; then
        log "旧版本已备份: $bak"
      else
        # 非 mountpoint 但仍被占用：退化为内容替换
        mkdir -p "$bak"
        find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -exec mv -t "$bak" -- {} +
        log "旧版本内容已备份: $bak"
      fi
    fi
    mv "$src" "$INSTALL_DIR"
  fi

  if [ -n "${bak:-}" ]; then
    ls -1dt "${INSTALL_DIR}.bak-"* 2>/dev/null | tail -n +2 | while IFS= read -r old; do
      rm -rf -- "$old"
    done || true
  fi
  if [ -n "$app_rel" ] && [ -f "$bak/$app_rel" ]; then
    mkdir -p "$(dirname "$INSTALL_DIR/$app_rel")"
    ln -f -- "$bak/$app_rel" "$INSTALL_DIR/$app_rel" 2>/dev/null \
      || cp -f -- "$bak/$app_rel" "$INSTALL_DIR/$app_rel"
    log "已保留安装目录内的 AppImage: $INSTALL_DIR/$app_rel"
  fi
  printf '%s\n' "$sha" >"$INSTALL_DIR/.appimage-sha256"
  printf '%s\n' "$app" >"$INSTALL_DIR/.appimage-source"
  chown -R "$TARGET_USER:$GROUP" "$INSTALL_DIR"
  rm -rf "$tmp"
  log "安装完成: $INSTALL_DIR"
}

write_launcher() {
  cat >"$INSTALL_DIR/circle.sh" <<'LAUNCHER_EOF'
#!/bin/bash
# 圈圈启动器：Wayland 优先、libwayland 兼容修复、单实例。
CIRCLE_HOME="${CIRCLE_HOME:-$(cd -- "$(dirname -- "$(readlink -f -- "$0")")" && pwd)}"
export CIRCLE_HOME APPDIR="$CIRCLE_HOME"

# AppImage 自带 libwayland-client 过旧，Mesa libEGL 加载失败会导致窗口空白。
for _d in "$CIRCLE_HOME/usr/lib" "$CIRCLE_HOME/usr/lib/"*-linux-gnu; do
  [ -d "$_d" ] || continue
  _wl="$_d/libwayland-client.so.0"
  if [ -e "$_wl" ]; then
    mv "$_wl" "$_wl.bundled" 2>/dev/null || true
  fi
done

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi

# 同一用户只保留一个圈圈（自启动和 bootstrap 可能同时触发）。
if command -v flock >/dev/null 2>&1; then
  _lock="$XDG_RUNTIME_DIR/circle-launch.lock"
  if ( : >>"$_lock" ) 2>/dev/null; then
    exec 9>>"$_lock"
    flock -n 9 || exit 0
  fi
fi
if pgrep -u "$(id -u)" -x circle-paseo >/dev/null 2>&1; then
  exit 0
fi

# headless GNOME + RDP：XWayland 下 WebKit 输入不可用，优先 Wayland。
if [ -n "${WAYLAND_DISPLAY:-}" ] || [ -S "$XDG_RUNTIME_DIR/wayland-0" ]; then
  export GDK_BACKEND=wayland
else
  export GDK_BACKEND="${GDK_BACKEND:-x11}"
fi

# 无 GPU 的 RDP 会话：禁用 DMABUF/合成，走 CPU/Skia 渲染。
export WEBKIT_DISABLE_COMPOSITING_MODE=1
export WEBKIT_DISABLE_DMABUF_RENDERER=1
export WEBKIT_DMABUF_RENDERER_FORCE_SHM=1
export WEBKIT_DMABUF_RENDERER_DISABLE_GBM=1
export WEBKIT_SKIA_ENABLE_CPU_RENDERING=1
export WEBKIT_GST_DISABLE_GL_SINK=1
export WEBKIT_GST_DMABUF_SINK_DISABLED=1
export LIBGL_ALWAYS_SOFTWARE=1
export GALLIUM_DRIVER=llvmpipe
export GDK_GL=disable

# AppImage 自带 GLib，系统 GIO 模块符号不匹配，改用自带模块。
GIO_MODULE_DIR=""
for _g in "$CIRCLE_HOME/usr/lib/"*-linux-gnu/gio/modules; do
  [ -d "$_g" ] && GIO_MODULE_DIR="$_g" && break
done
[ -n "$GIO_MODULE_DIR" ] && export GIO_MODULE_DIR
export GIO_USE_VFS=local
export GSETTINGS_BACKEND=memory
export NO_AT_BRIDGE=1

exec "$CIRCLE_HOME/AppRun" "$@"
LAUNCHER_EOF
  chmod 0755 "$INSTALL_DIR/circle.sh"
  chown "$TARGET_USER:$GROUP" "$INSTALL_DIR/circle.sh"
}

write_links() {
  [ "$DO_LINKS" = 1 ] || return 0
  local icon="$INSTALL_DIR/圈圈.png"
  if [ ! -e "$icon" ]; then
    icon="$(find "$INSTALL_DIR/usr/share/icons" -type f -name '*.png' 2>/dev/null | sort -V | tail -n1 || true)"
  fi
  [ -n "$icon" ] || icon="application-x-executable"

  mkdir -p /deployment/bin /usr/share/applications /etc/xdg/autostart
  ln -sfn "$INSTALL_DIR/circle.sh" /deployment/bin/circle

  cat >/usr/share/applications/circle.desktop <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=圈圈
Comment=连接圈子与智能体，打开本机协作工作区
Exec=/deployment/bin/circle
Icon=$icon
Terminal=false
Categories=Network;
StartupWMClass=circle-paseo
MimeType=x-scheme-handler/circle-paseo;
EOF

  cat >/etc/xdg/autostart/circle.desktop <<EOF
[Desktop Entry]
Type=Application
Name=圈圈
Comment=圈圈桌面客户端（默认自启动）
Exec=/deployment/bin/circle
Terminal=false
Icon=$icon
X-GNOME-Autostart-enabled=true
EOF

  install -d -o "$TARGET_USER" -g "$GROUP" "$HOME_DIR/Desktop"
  cat >"$HOME_DIR/Desktop/圈圈.desktop" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=圈圈
Comment=连接圈子与智能体，打开本机协作工作区
Exec=/deployment/bin/circle
Icon=$icon
Terminal=false
Categories=Network;
StartupWMClass=circle-paseo
MimeType=x-scheme-handler/circle-paseo;
EOF
  chmod 0755 "$HOME_DIR/Desktop/圈圈.desktop" /usr/share/applications/circle.desktop /etc/xdg/autostart/circle.desktop
  chown "$TARGET_USER:$GROUP" "$HOME_DIR/Desktop/圈圈.desktop" 2>/dev/null || true
  if command -v gio >/dev/null 2>&1; then
    runuser -u "$TARGET_USER" -- gio set "$HOME_DIR/Desktop/圈圈.desktop" metadata::trusted true >/dev/null 2>&1 || true
  fi
}

wait_for_session() {
  local deadline=$((SECONDS + WAIT_SECONDS)) pid="" dbus runtime wl
  while [ "$SECONDS" -lt "$deadline" ]; do
    pid="$(pgrep -u "$TARGET_USER" -x gnome-shell 2>/dev/null | head -n1 || true)"
    [ -n "$pid" ] && break
    sleep 1
  done
  [ -n "$pid" ] || { log "等待 GNOME 会话超时（${WAIT_SECONDS}s）"; return 1; }
  while [ "$SECONDS" -lt "$deadline" ]; do
    dbus="$(session_env "$pid" DBUS_SESSION_BUS_ADDRESS)"
    runtime="$(session_env "$pid" XDG_RUNTIME_DIR)"
    wl="$(session_env "$pid" WAYLAND_DISPLAY)"
    [ -n "$dbus" ] && [ -n "$runtime" ] && break
    sleep 1
  done
  if [ -z "$dbus" ] && [ -n "$runtime" ] && [ -S "$runtime/bus" ]; then
    dbus="unix:path=$runtime/bus"
  fi
  if [ -z "$wl" ] && [ -n "$runtime" ] && [ -S "$runtime/wayland-0" ]; then
    wl="wayland-0"
  fi
  [ -n "$dbus" ] || { log "未找到 GNOME session bus"; return 1; }
  printf '%s\n%s\n%s\n%s\n%s\n' "$dbus" "$runtime" "$wl" \
    "$(session_env "$pid" DISPLAY)" "$(session_env "$pid" XAUTHORITY)"
}

start_app() {
  if pgrep -u "$TARGET_USER" -x circle-paseo >/dev/null 2>&1; then
    log "圈圈已在运行"
    return 0
  fi
  log "等待 GNOME/RDP 会话..."
  local info dbus runtime wl disp xauth launch applog
  info="$(wait_for_session)" || {
    log "会话未就绪，跳过启动（登录后 autostart 会启动）"
    return 1
  }
  dbus="$(printf '%s\n' "$info" | sed -n '1p')"
  runtime="$(printf '%s\n' "$info" | sed -n '2p')"
  wl="$(printf '%s\n' "$info" | sed -n '3p')"
  disp="$(printf '%s\n' "$info" | sed -n '4p')"
  xauth="$(printf '%s\n' "$info" | sed -n '5p')"
  [ -n "$runtime" ] || runtime="$RUNTIME_DIR"
  launch="$INSTALL_DIR/circle.sh"
  [ -L /deployment/bin/circle ] && launch=/deployment/bin/circle
  applog="$STATE_DIR/circle-app.log"
  : >"$applog"
  chown "$TARGET_USER:$GROUP" "$applog" 2>/dev/null || true

  log "启动圈圈: $launch"
  runuser -u "$TARGET_USER" -- env \
    HOME="$HOME_DIR" USER="$TARGET_USER" LOGNAME="$TARGET_USER" \
    PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    XDG_RUNTIME_DIR="$runtime" XDG_SESSION_TYPE=wayland \
    XDG_CURRENT_DESKTOP=ubuntu:GNOME \
    WAYLAND_DISPLAY="$wl" DISPLAY="$disp" XAUTHORITY="$xauth" \
    DBUS_SESSION_BUS_ADDRESS="$dbus" \
    setsid "$launch" >>"$applog" 2>&1 </dev/null &
  sleep 5
  if pgrep -u "$TARGET_USER" -x circle-paseo >/dev/null 2>&1; then
    log "圈圈已启动"
    return 0
  fi
  log "圈圈启动失败，见 $applog"
  return 1
}

main() {
  log "=== 圈圈安装/启动开始（user=$TARGET_USER install=$INSTALL_DIR）==="
  local app sha old bin
  bin="$(installed_bin)"
  app="$(find_appimage || true)"
  if [ -n "$app" ]; then
    log "AppImage: $app ($(basename "$app"))"
    sha="$(sha256sum "$app" | awk '{print $1}')"
    old="$(cat "$INSTALL_DIR/.appimage-sha256" 2>/dev/null || true)"
    if [ "$FORCE" = 1 ] || [ "$sha" != "$old" ] || [ ! -x "$bin" ]; then
      install_appimage "$app" "$sha"
    else
      log "版本未变（$sha），跳过解包"
      fix_tree "$INSTALL_DIR"
    fi
  else
    log "未找到 AppImage，使用已安装版本"
    [ -x "$bin" ] || die "未找到 AppImage，且 $INSTALL_DIR 未安装"
    fix_tree "$INSTALL_DIR"
  fi
  write_launcher
  write_links
  if [ "$DO_START" = 1 ]; then
    start_app || true
  fi
  log "=== 完成 ==="
}

main
