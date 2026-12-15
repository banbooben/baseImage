#!/bin/bash
# RDP/GNOME Wayland 会话：WPS 是 Qt/X11 应用，需要 XWayland。
# GNOME 菜单启动时通常会带 DISPLAY/XAUTHORITY；从裸 shell/终端启动时用
# XWayland :0 + 最新的 mutter auth 文件兜底。
if [ -z "${DISPLAY:-}" ]; then
  export DISPLAY=:0
fi
if [ -z "${XAUTHORITY:-}" ] || [ ! -r "${XAUTHORITY}" ]; then
  for _xauth in $(ls -1t "/run/user/$(id -u)"/.mutter-Xwaylandauth.* 2>/dev/null); do
    if [ -r "${_xauth}" ]; then
      export XAUTHORITY="${_xauth}"
      break
    fi
  done
fi
exec /deployment/software/wps/wps.sh "$@"
