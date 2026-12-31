#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/arm/thread_status.h>
#import <dlfcn.h>
#import <unistd.h>

// Sample only this process. Avoid suspending threads that might own malloc or dyld locks.
static void GBAppendPC(NSMutableString *text, uintptr_t pc) {
    Dl_info info = {0};
    if (pc && dladdr((void *)pc, &info) && info.dli_fname) {
        [text appendFormat:@"  %p %s+0x%llx %s\n", (void *)pc, info.dli_fname,
         (unsigned long long)(pc - (uintptr_t)info.dli_fbase), info.dli_sname ?: "?"];
    } else [text appendFormat:@"  %p\n", (void *)pc];
}

BOOL GBWriteWindowsStacks(NSString *path, NSString *context) {
    NSMutableString *report = [NSMutableString stringWithFormat:@"%@ pid=%d %@\n", NSDate.date, getpid(), context];
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) return NO;
    for (unsigned i = 0; i < count; ++i) {
        thread_t t = threads[i];
        arm_thread_state64_t regs = {0};
        mach_msg_type_number_t size = ARM_THREAD_STATE64_COUNT;
        [report appendFormat:@"thread %u\n", i];
        if (thread_get_state(t, ARM_THREAD_STATE64, (thread_state_t)&regs, &size) == KERN_SUCCESS) {
            GBAppendPC(report, arm_thread_state64_get_pc(regs));
            uintptr_t fp = arm_thread_state64_get_fp(regs);
            for (int j = 0; j < 48 && fp && !(fp & 15); ++j) {
                uintptr_t frame[2];
                vm_size_t copied = 0;
                if (vm_read_overwrite(mach_task_self(), fp, sizeof(frame), (vm_address_t)frame, &copied) != KERN_SUCCESS || copied != sizeof(frame)) break;
                uintptr_t pc = frame[1];
#if __has_feature(ptrauth_calls)
                pc = (uintptr_t)__builtin_ptrauth_strip((void *)pc, 0);
#else
                pc &= 0x0000ffffffffffffULL;
#endif
                GBAppendPC(report, pc);
                if (frame[0] <= fp || frame[0] - fp > 8 * 1024 * 1024) break;
                fp = frame[0];
            }
        } else [report appendString:@"  registers unavailable\n"];
        mach_port_deallocate(mach_task_self(), t);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(*threads));
    return [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
