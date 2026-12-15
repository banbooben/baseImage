# 圈圈（Circle）运行时安装 / 启动

用于 **headless GNOME + gnome-remote-desktop（RDP）** 容器：把新版本的圈圈 AppImage
挂载进容器，容器启动时自动解包、应用本镜像所需的兼容修复，并在桌面用户 `sam` 的
会话里把圈圈拉起来。镜像本身不内置圈圈，AppImage 和脚本都可以在运行期挂载。

## 目录内容

| 文件 | 作用 |
| --- | --- |
| `install-circle.sh` | 安装器 / 启动器生成器。查找 AppImage、按 SHA-256 判断更新、解包、修复、写桌面入口、等会话就绪后启动。可以开机自动跑，也可以手动执行。 |
| `09-circle` | s6 `cont-init` 入口。后台调用 `/deployment/bin/install-circle --start`，不阻塞容器启动。 |

## 它做的修复

AppImage 是 linuxdeploy 打的包，直接在本镜像里跑会有两个问题，脚本都会自动处理：

1. **窗口空白 / EGL 报错**：AppImage 自带旧版 `libwayland-client.so.0`，缺少
   `wl_fixes_interface`，系统 Mesa 的 `libEGL_mesa.so.0` 加载失败。安装时把自带的
   `usr/lib/**/libwayland-client.so.0` 重命名为 `.bundled`，改用系统 libwayland。
2. **页面能显示但输入框点不动**：AppImage 的 `apprun-hooks/linuxdeploy-plugin-gtk.sh`
   写死了 `export GDK_BACKEND=x11`，会覆盖外部环境变量；XWayland 下 WebKitGTK 的
   输入事件到不了 WebView。安装时把它改成 `${GDK_BACKEND:-x11}`，启动器再在
   Wayland 会话里显式设置 `GDK_BACKEND=wayland`。

启动器还会设置无 GPU 环境所需的软件渲染变量（`WEBKIT_DISABLE_*`、
`LIBGL_ALWAYS_SOFTWARE=1` 等）、GIO 模块路径，并用 `flock` + `pgrep` 保证同一用户
只跑一个圈圈。

## 接入方式 A：运行时挂载（不重建镜像，推荐）

宿主机准备一个目录，放入脚本和 AppImage：

```bash
mkdir -p /srv/circle
install -m 0755 install-circle.sh /srv/circle/install-circle.sh
install -m 0755 09-circle        /srv/circle/09-circle
cp /path/to/quanquan_vX.Y_x64.AppImage /srv/circle/quanquan.AppImage
```

`compose.yaml` / `docker run` 里挂载：

```yaml
services:
  rdp:
    image: <rdp-image>
    environment:
      CIRCLE_APPIMAGE: /opt/circle/quanquan.AppImage
    volumes:
      # 安装器与 cont-init 入口（必须可执行）
      - /srv/circle/install-circle.sh:/deployment/bin/install-circle:ro
      - /srv/circle/09-circle:/etc/cont-init.d/09-circle:ro
      # AppImage：挂目录而不是单文件，宿主换包后容器里能看到新文件
      - /srv/circle:/opt/circle:ro
      # 桌面用户数据（登录态、配置）
      - /srv/data/sam-home:/deployment/accounts/sam
      # 安装目录：持久化后升级只解包一次；不挂也可以，每次启动重新解包
      - /srv/data/circle:/deployment/software/circle
```

对应的 `docker run` 片段：

```bash
docker run -d --name rdp \
  -e CIRCLE_APPIMAGE=/opt/circle/quanquan.AppImage \
  -v /srv/circle/install-circle.sh:/deployment/bin/install-circle:ro \
  -v /srv/circle/09-circle:/etc/cont-init.d/09-circle:ro \
  -v /srv/circle:/opt/circle:ro \
  -v /srv/data/sam-home:/deployment/accounts/sam \
  -v /srv/data/circle:/deployment/software/circle \
  -p 3389:3389 <rdp-image>
```

注意：

- `09-circle` 和 `install-circle.sh` 在宿主机上要有执行位；只读挂载不影响执行。
- AppImage 挂在 `noexec` 文件系统上没关系（脚本会先复制到 `$TMPDIR` 再解包），
  但 `$TMPDIR`（默认 `/tmp`）必须允许执行；否则用 `-e TMPDIR=/var/tmp`。
- 换新版本：覆盖 `/srv/circle/quanquan.AppImage`，然后**重启容器**（或手动执行
  下面的安装命令）。挂单文件时宿主用 `mv` 原子替换，容器仍指向旧 inode，只有重启
  才会看到新文件，所以这里建议挂目录。

## 接入方式 B：构建进镜像

如果希望镜像里自带安装器（AppImage 仍然运行期挂载），在 extension-pack 的
`Dockerfile` 里加：

```dockerfile
COPY ./deployment/common/desktop-rdp/circle/install-circle.sh /deployment/bin/install-circle
COPY ./deployment/common/desktop-rdp/circle/09-circle /etc/cont-init.d/09-circle
RUN chmod 0755 /deployment/bin/install-circle /etc/cont-init.d/09-circle
```

构建上下文是仓库根目录，所以路径以 `./deployment/...` 开头。是否内置圈圈由使用方
决定；默认的扩展镜像不包含它。

## 启动流程

1. s6 执行 `/etc/cont-init.d/09-circle`，它用 `setsid ... &` 后台启动安装器后立即返回，
   不拖慢容器启动。
2. 安装器确定 AppImage：`--appimage` / `CIRCLE_APPIMAGE`，否则在 `~/Desktop`、
   安装目录、`/opt/circle`、`/mnt/circle` 里找 `*quanquan*`/`*circle*` 的
   `*.AppImage`，取 mtime 最新的一个。
3. 计算 SHA-256，与安装目录里的 `.appimage-sha256` 比较：一致就跳过解包，只重新
   应用修复；不一致（或首次、或 `--force`）就以 `sam` 身份执行
   `--appimage-extract`，替换安装目录（旧目录改名为 `.bak-<时间戳>`，只保留最近
   一份备份）。如果 AppImage 本身就放在安装目录里，升级后会硬链接回新目录，不会
   随备份一起被清掉。
4. 修复 GTK hook 与自带的 libwayland，生成启动器 `circle.sh`，写入口：
   `/deployment/bin/circle`、`/usr/share/applications/circle.desktop`、
   `/etc/xdg/autostart/circle.desktop`、`~/Desktop/圈圈.desktop`。
5. 等 `sam` 的 `gnome-shell` 出现（默认最多 180 秒），从它的 `/proc/<pid>/environ`
   取出 `DBUS_SESSION_BUS_ADDRESS`、`XDG_RUNTIME_DIR`、`WAYLAND_DISPLAY`、`DISPLAY`、
   `XAUTHORITY`，以 `sam` 身份启动圈圈。
6. 会话迟迟没就绪时只记录日志；桌面登录后 `/etc/xdg/autostart` 里的入口会再拉起。

## 手动执行 / 调试

```bash
# 正常安装并启动（容器内 root）
docker exec -u root rdp /deployment/bin/install-circle \
  --appimage /opt/circle/quanquan.AppImage

# 只安装，不启动；不写桌面/自启动入口（适合试装到临时目录）
docker exec -u root rdp /deployment/bin/install-circle \
  --appimage /opt/circle/quanquan.AppImage \
  --install-dir /tmp/circle-test --no-start --no-links

# 版本没变也强制重新解包
docker exec -u root rdp /deployment/bin/install-circle --force
```

常用检查：

```bash
pgrep -u sam -x circle-paseo          # 进程是否在
cat /var/log/circle-bootstrap.log     # 开机安装日志
tail -n 50 ~sam/.local/state/circle-bootstrap.log
tail -n 50 ~sam/.local/state/circle-app.log
```

## 环境变量与参数

| 变量 | 对应参数 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `CIRCLE_APPIMAGE` | `--appimage PATH` | 自动查找 | 挂载进来的 AppImage 路径 |
| `CIRCLE_USER` | `--user NAME` | `sam` | 运行圈圈的桌面用户 |
| `CIRCLE_INSTALL_DIR` | `--install-dir DIR` | `/deployment/software/circle` | 解包后的安装目录 |
| `CIRCLE_START` | `--no-start`（置 0） | `1` | 是否等会话就绪后启动 |
| `CIRCLE_LINKS` | `--no-links`（置 0） | `1` | 是否写 `/deployment/bin`、桌面和自启动入口 |
| `CIRCLE_WAIT` | `--wait SECONDS` | `180` | 等 GNOME 会话的最长秒数 |
| `TMPDIR` | — | `/tmp` | 解包临时目录；该位置需要可执行 |

## 数据与持久化

- `/deployment/accounts/sam`：桌面用户家目录，圈圈的登录态在
  `~/.circle`、`~/.config/com.datagrand.circle.paseo`、
  `~/.local/share/com.datagrand.circle.paseo`。不持久化的话每次重建容器都要重新登录。
- `/deployment/software/circle`：解包后的程序与 `.appimage-sha256` 版本标记。
  持久化可以避免每次启动重新解包；删掉也只是下次启动重装。

## 注意事项

- 只支持 x86_64 的圈圈 AppImage；安装器会检查 ELF 架构并拒绝不匹配的包。
- AppImage 来自外部，按不可信输入对待：只在容器内解包/运行，不要把它放到宿主机
  上直接执行。
- 圈圈跑在原生 Wayland 会话里；如果换成纯 X11 的桌面镜像，输入问题需要另行处理。
- 安装器需要 root（写 `/deployment/bin`、`/usr/share/applications`、`/etc/xdg/autostart`）；
  `09-circle` 在 s6 的 cont-init 阶段本来就是 root。

## 常见问题：圈圈没有启动 / 日志为空

按顺序检查：

1. **宿主脚本必须有执行位**。只读 bind mount 不会帮你补 `+x`：

   ```bash
   chmod 0755 data/circle/install-circle.sh data/circle/09-circle
   ls -l data/circle/install-circle.sh data/circle/09-circle
   # 期望 -rwxr-xr-x
   ```

2. **`09-circle` 要用当前版本**。旧版本会传 `--start`，而旧安装器只认
   `--no-start`，会报 `未知参数: --start`。当前版本默认就启动；新安装器也
   兼容 `--start`，但建议把 `09-circle` 一起更新。

3. **容器内确认挂载后的模式**：

   ```bash
   docker exec -u root <container> \
     ls -l /etc/cont-init.d/09-circle /deployment/bin/install-circle
   ```

   不是 `-rwxr-xr-x` 就回到第 1 步（修改的是宿主机上的文件）。

4. **手动执行一次，看真实报错**：

   ```bash
   docker exec -u root <container> bash /deployment/bin/install-circle
   tail -n 100 /deployment/accounts/sam/.local/state/circle-bootstrap.log
   ls -l /deployment/software/circle
   pgrep -a -u sam -x circle-paseo
   ```

   安装器默认会安装并启动；只想安装时加 `--no-start`，测试时可加
   `--install-dir /tmp/circle-test --no-links`。

## Docker 卷作为安装目录

`INSTALL_DIR` 可以是 Docker 命名卷（compose 把 `sym-circle` 挂到
`/deployment/software/circle`）。挂载点本身不能 `mv`（会报
`Device or resource busy`），安装器会检测 mountpoint，改为“备份目录内容 →
把新树复制进去”。

另外，compose 里 `install-circle.sh` / `09-circle` 是**单文件 bind mount**，
绑定的是 inode。宿主上用 `cp` / `install` 覆盖文件不会进入正在运行的容器，
更新脚本后必须重建容器：

```bash
docker compose up -d --force-recreate
```

AppImage 挂的是目录（`/opt/circle`），覆盖文件后重启容器即可，不受 inode 影响。
