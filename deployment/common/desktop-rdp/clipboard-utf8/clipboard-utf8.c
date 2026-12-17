/*
 * gnome-remote-desktop 50.2（Ubuntu 26.04 / resolute）headless RDP 的剪贴板
 * 会把非 ASCII 变成字面量 "\uXXXX"：
 *
 *   - RDP 客户端发来的是 CF_UNICODETEXT（winpr 格式 13），内容正确；
 *   - GRD 在把剪贴板暴露给桌面会话时，按 "text/plain"（winpr 格式 49154）
 *     读取；winpr 从 Unicode 合成 text/plain 时用 "\u%04x" 转义非 ASCII；
 *   - 桌面应用拿到的就是 "中文..."，粘贴中文看起来像乱码。
 *
 * 这里只拦截 ClipboardGetData：把对 "text/plain" 的读取改走
 * "text/plain;charset=utf-8"（格式 49152），winpr 会走正确的 UTF-8 转换。
 * 只在 rdp 服务的 start.sh 里 LD_PRELOAD，不影响容器内其它服务；上游修复后
 * 可以整个目录删掉。
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stddef.h>
#include <stdint.h>

typedef void *(*get_data_fn)(void *, uint32_t, uint32_t *);
typedef uint32_t (*get_format_id_fn)(void *, const char *);

static get_format_id_fn get_format_id(void)
{
    static get_format_id_fn fn;
    if (!fn)
        fn = (get_format_id_fn)dlsym(RTLD_NEXT, "ClipboardGetFormatId");
    return fn;
}

void *ClipboardGetData(void *clipboard, uint32_t format, uint32_t *size)
{
    static get_data_fn real;
    if (!real)
        real = (get_data_fn)dlsym(RTLD_NEXT, "ClipboardGetData");
    if (!real)
        return NULL;

    get_format_id_fn fmt_id = get_format_id();
    if (clipboard && fmt_id && size) {
        uint32_t plain = fmt_id(clipboard, "text/plain");
        uint32_t utf8 = fmt_id(clipboard, "text/plain;charset=utf-8");
        if (plain && utf8 && format == plain) {
            void *data = real(clipboard, utf8, size);
            if (data)
                return data;
        }
    }
    return real(clipboard, format, size);
}
