// 诊断用 LD_PRELOAD：只把 libwebrtc Text2Pcap 每字节一次的 " %02x" 格式化换成手写快速路径，其余照常转给 glibc。
#define _GNU_SOURCE
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <dlfcn.h>
int __vsnprintf_chk(char *s, size_t maxlen, int flag, size_t slen, const char *fmt, va_list ap) {
    static int (*real)(char*, size_t, int, size_t, const char*, va_list);
    if (fmt && fmt[0]==' ' && fmt[1]=='%' && fmt[2]=='0' && fmt[3]=='2' && fmt[4]=='x' && fmt[5]==0 && maxlen >= 4) {
        static const char hx[] = "0123456789abcdef";
        unsigned v = va_arg(ap, unsigned) & 0xff;
        s[0]=' '; s[1]=hx[v>>4]; s[2]=hx[v&15]; s[3]=0; return 3;
    }
    if (!real) real = dlsym(RTLD_NEXT, "__vsnprintf_chk");
    return real(s, maxlen, flag, slen, fmt, ap);
}
