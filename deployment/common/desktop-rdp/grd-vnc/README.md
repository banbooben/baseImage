# VNC 后端（自编译 gnome-remote-desktop）

`desktop-rdp` 镜像的 `DESKTOP_MODE=vnc` 需要 headless VNC。Ubuntu 的
`gnome-remote-desktop` 包按上游默认 `-Dvnc=false` 构建：二进制里有
`--vnc-port` 选项，但 D-Bus 上只导出 `Rdp`/`Headless` 节点，没有 VncServer，
VNC 永远起不来。因此扩展镜像在构建时单独编一份 **只带 VNC 后端** 的守护进程
（RDP 继续用发行版包），放在：

| 路径 | 用途 |
| --- | --- |
| `/deployment/libexec/grd-vnc/gnome-remote-desktop-daemon` | VNC 模式的守护进程 |
| `/deployment/libexec/grd-vnc/grdctl` | 同版本的 `grdctl`，写 VNC 密码用 |

两处都写绝对路径，避免 `/usr/local/bin/grdctl` 之类遮蔽系统 `grdctl`
（系统版本才带 RDP 凭据管理）。

## 版本与兼容性

- 用上游 **51.1**。50.2 的 VNC 后端在会话断开后会让监听 socket 静默失效
  （客户端断开一次后端口还在、但再也不回 RFB banner）；51.1 重写了 VNC
  会话/节流器的生命周期，实测可以反复连接。
- 51.1 与 resolute 的 GNOME 50.2 通过 Mutter 的
  `org.gnome.Mutter.RemoteDesktop` / `ScreenCast` D-Bus 接口通信，这两个接口
  在 GNOME 50 内是稳定的；本目录的构建参数已实测可用。
- 只编 VNC（`-Drdp=false -Dvnc=true`），所以不需要 FreeRDP、VAAPI 等
  RDP 依赖，构建量小。
- 版本和源码校验和固定在 `images/base/Dockerfile-desktop-rdp` 的
  `GRD_VERSION` / `GRD_MAJOR` / `GRD_SHA256`。升级时同时更新这三个值并重跑
  构建。构建在 base 镜像里完成，`deployment` 扩展包直接继承这两个二进制和
  websockify/noVNC。

## 补丁：fd 0 初始化

`fd-init.patch` 修两处 `g_new0` 后 fd 字段默认是 `0`、而 `g_clear_fd()`
只跳过 `-1` 的问题：

1. `grd-egl-thread.c`：EGL 初始化失败（无 GPU 的容器里必然失败）时
   `g_clear_fd(&impl.drm_render_node_fd)` 会 `close(0)`。
2. `grd-vnc-pipewire-stream.c`：每个 PipeWire buffer 释放时
   `g_clear_fd(&acquire/release_syncobj_fd)` 也会 `close(0)`。

单独看只是关掉 stdin，但在 s6 容器里 fd 0 被 close 后会**被下一个 socket
复用**：实测监听 5900 的 socket 拿到 fd 0，第一个客户端断开后 buffer 释放又
把它 close 掉，GSocketService 从此在已关闭的 fd 上疯狂 `accept`
（日志刷 `Error accepting connection: Socket operation on non-socket`），
VNC 端口再也不接受连接。补丁把这两个字段初始化为 `-1`，并让会话脚本用
`</dev/null` 保持 fd 0 有效。

补丁对上游 51.1 的原始 tarball 可干净应用（`patch -p1`）。

## 构建顺序

VNC 后端编译在 **base** 镜像 `base:<os>-desktop-rdp` 的构建阶段里，deployment
扩展包直接继承。改了本目录或 GRD 版本后，CI 需要按顺序重建：

1. `build-base-images.yml`（base → base:resolute-desktop-rdp）
2. `build-deployment-images.yml`（desktop-rdp extension pack）

只跑第二步会继续用 registry 里的旧 base，`DESKTOP_MODE=vnc` 时找不到
`/deployment/libexec/grd-vnc`。

## 运行方式

`images/base/install_desktop_rdp.sh` 生成的 `session.sh`：

1. 同一套 headless `gnome-shell` + pipewire/wireplumber 会话；
2. `gsettings` 打开 `org.gnome.desktop.remote-desktop.vnc.headless`；
3. `grdctl --headless vnc set-password "$RDP_PASSWORD"` 写 VNC 凭据；
4. 后台 `websockify --web /usr/share/novnc 6080 127.0.0.1:5900`；
5. `exec` 自编译守护进程 `--headless --vnc-port 5900`。

VNC 画面来自 GRD 的 headless 虚拟显示器，`rdp-primary-monitor` 会把它切成
主显示器，和 RDP 模式的桌面完全一致。

## 注意

- **VNC 密码只有 8 字节**：RFB 的 VNC 认证基于 DES，
  `rfbEncryptBytes()` 只取密码前 8 个字符。`RDP_PASSWORD` 超过 8 位时，
  noVNC 输入前 8 位即可。
- **明文传输**：VNC 认证和 noVNC 的 HTTP/WebSocket 都不加密。只适合内网；
  对外时在前面加 HTTPS 反向代理，或给 websockify 配 `--cert`/`--key`。
- **单会话**：和 RDP 一样，同一时间只服务一个客户端；断开后可以立刻重连。
- **上游状态**：VNC 后端在 GRD 里仍是较新的功能，升级 GRD 前先在测试容器里
  用 `vncdo`/noVNC 连续连接、断开几次验证。
