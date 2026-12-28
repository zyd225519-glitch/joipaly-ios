#import <Foundation/Foundation.h>
#import <malloc/malloc.h>
#import <mach/mach.h>
#import <os/proc.h>
#import <notify.h>
#import <objc/message.h>
#import <objc/runtime.h>

static void GBInvokeVoidSelector(id target, NSString *selectorName) {
    if (!target || selectorName.length == 0) return;
    SEL selector = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:selector]) return;
    @try {
        ((void (*)(id, SEL))objc_msgSend)(target, selector);
    } @catch (__unused NSException *exception) {
    }
}

/// Ask WebKit's own MemoryPressureHandler to release memory in its processes.
/// These Darwin notification names are registered by WebKit:
/// org.WebKit.memoryWarning and org.WebKit.lowMemory.
int gb_webkit_memory_pressure(int deep) {
    return notify_post(deep ? "org.WebKit.lowMemory" : "org.WebKit.memoryWarning");
}

/// Ask WKWebView / WKProcessPool to drop caches through private selectors.
/// Every selector is guarded by respondsToSelector so unsupported OS versions are no-ops.
void gb_webkit_trim_caches(id webView, id processPool, int clearBackForward) {
    if (clearBackForward) {
        GBInvokeVoidSelector(webView, @"_clearBackForwardCache");
    }
    GBInvokeVoidSelector(processPool, @"_clearWebProcessCache");
    GBInvokeVoidSelector(processPool, @"_garbageCollectJavaScriptObjectsForTesting");
}

/// The host process footprint is distinct from WebContent's memory.
uint64_t gb_host_memory_footprint(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t rc = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return rc == KERN_SUCCESS ? info.phys_footprint : 0;
}

uint64_t gb_host_available_memory(void) {
    return os_proc_available_memory();
}

/// Release caches owned by the GameBox host process itself.
void gb_host_release_memory(void) {
    @try {
        [[NSURLCache sharedURLCache] removeAllCachedResponses];
    } @catch (__unused NSException *exception) {
    }
    malloc_zone_pressure_relief(NULL, 0);
}
