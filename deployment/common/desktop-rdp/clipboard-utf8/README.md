# RDP 剪贴板中文修复（GRD 50.2）

gnome-remote-desktop 50.2 的 headless 剪贴板把非 ASCII 字符转成字面量
`\uXXXX`：客户端发来的 `CF_UNICODETEXT` 是正确的，但 GRD 用 winpr 的
`text/plain` 格式读出时走了 ASCII 转义分支，桌面应用粘贴中文就会看到
`中文...`。

`clipboard-utf8.c` 是一个很小的 `LD_PRELOAD` 垫片：拦截
`ClipboardGetData`，把对 `text/plain` 的读取重定向到
`text/plain;charset=utf-8`，让 winpr 走 UTF-8 转换。

接入方式（见 `python-extension-pack/Dockerfile`）：

1. 在 builder 阶段用 gcc 编译成 `clipboard-utf8.so`；
2. 拷贝到 `/deployment/lib/clipboard-utf8.so`；
3. 在 `/etc/s6-overlay/s6-rc.d/rdp/start.sh` 开头加一行
   `export LD_PRELOAD=/deployment/lib/clipboard-utf8.so`。

只对 RDP 会话进程生效，code-server、sshd 等不受影响；服务端到客户端方向
（复制中文到本机）不受影响。上游修复后可以删除这个目录和 Dockerfile 里
对应的三行。
