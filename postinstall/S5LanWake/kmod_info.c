#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *, void *);
extern kern_return_t _stop(kmod_info_t *, void *);
extern kern_return_t S5LanWake_kern_start(kmod_info_t *, void *);
extern kern_return_t S5LanWake_kern_stop(kmod_info_t *, void *);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(com.acer.S5LanWake, "1.0.0", _start, _stop)
__attribute__((visibility("hidden"))) kmod_start_func_t *_realmain = S5LanWake_kern_start;
__attribute__((visibility("hidden"))) kmod_stop_func_t *_antimain = S5LanWake_kern_stop;
__attribute__((visibility("hidden"))) int _kext_apple_cc = __APPLE_CC__;
