#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/vm_region.h>
#import <mach/arm/thread_status.h>
#import <dlfcn.h>
#import <unistd.h>

// Sample only this process. Avoid suspending threads that might own malloc or dyld locks.
static BOOL GBAppendPC(NSMutableString *text, uintptr_t pc) {
    vm_address_t region = (vm_address_t)pc;
    vm_size_t length = 0;
    vm_region_basic_info_data_64_t memory = {0};
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &region, &length, VM_REGION_BASIC_INFO_64,
        (vm_region_info_t)&memory, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (!pc || kr != KERN_SUCCESS || region > pc || pc - region >= length || !(memory.protection & VM_PROT_EXECUTE)) {
        [text appendFormat:@"  %p (not executable; unwind stopped)\n",(void *)pc];
        return NO;
    }
    Dl_info info = {0};
    if (pc && dladdr((void *)pc, &info) && info.dli_fname) {
        [text appendFormat:@"  %p %s+0x%llx %s\n", (void *)pc, info.dli_fname,
         (unsigned long long)(pc - (uintptr_t)info.dli_fbase), info.dli_sname ?: "?"];
    } else [text appendFormat:@"  %p (executable mapping)\n", (void *)pc];
    return YES;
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
        thread_identifier_info_data_t identity = {0};
        mach_msg_type_number_t identitySize = THREAD_IDENTIFIER_INFO_COUNT;
        kern_return_t idResult = thread_info(t, THREAD_IDENTIFIER_INFO, (thread_info_t)&identity, &identitySize);
        [report appendFormat:@"thread %u id=%llu\n", i,
            idResult == KERN_SUCCESS ? (unsigned long long)identity.thread_id : 0ULL];
        if (thread_get_state(t, ARM_THREAD_STATE64, (thread_state_t)&regs, &size) == KERN_SUCCESS) {
            BOOL valid = GBAppendPC(report, arm_thread_state64_get_pc(regs));
            uintptr_t fp = arm_thread_state64_get_fp(regs);
            for (int j = 0; valid && j < 48 && fp && !(fp & 15); ++j) {
                uintptr_t frame[2];
                vm_size_t copied = 0;
                if (vm_read_overwrite(mach_task_self(), fp, sizeof(frame), (vm_address_t)frame, &copied) != KERN_SUCCESS || copied != sizeof(frame)) break;
                uintptr_t pc = frame[1];
#if __has_feature(ptrauth_calls)
                pc = (uintptr_t)__builtin_ptrauth_strip((void *)pc, 0);
#else
                pc &= 0x0000ffffffffffffULL;
#endif
                if (!GBAppendPC(report, pc)) break;
                if (frame[0] <= fp || frame[0] - fp > 8 * 1024 * 1024) break;
                fp = frame[0];
            }
        } else [report appendString:@"  registers unavailable\n"];
        mach_port_deallocate(mach_task_self(), t);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(*threads));
    return [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
