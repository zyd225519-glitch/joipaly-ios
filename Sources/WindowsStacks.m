#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/vm_region.h>
#import <mach-o/loader.h>
#import <mach/arm/thread_status.h>
#import <dlfcn.h>
#import <unistd.h>
#include <string.h>

// Sample only this process. Avoid suspending threads that might own malloc or dyld locks.
static BOOL GBIsImageCode(uintptr_t pc, const Dl_info *info) {
    const struct mach_header_64 *header = info->dli_fbase;
    if (!header || header->magic != MH_MAGIC_64) return NO;
    const uint8_t *cursor = (const uint8_t *)(header + 1);
    const uint8_t *end = cursor + header->sizeofcmds;
    uint64_t textAddress = 0;
    BOOL foundText = NO;
    for (unsigned i=0; i<header->ncmds && cursor+sizeof(struct load_command)<=end; ++i) {
        const struct load_command *command=(const struct load_command *)cursor;
        if (command->cmdsize<sizeof(*command) || command->cmdsize>end-cursor) break;
        if (command->cmd==LC_SEGMENT_64 && command->cmdsize>=sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment=(const struct segment_command_64 *)command;
            if (!strncmp(segment->segname,"__TEXT",16)) { textAddress=segment->vmaddr; foundText=YES; break; }
        }
        cursor+=command->cmdsize;
    }
    if (!foundText) return NO;
    cursor=(const uint8_t *)(header+1);
    uint64_t address=(uint64_t)(pc-(uintptr_t)header)+textAddress;
    for (unsigned i=0; i<header->ncmds && cursor+sizeof(struct load_command)<=end; ++i) {
        const struct load_command *command=(const struct load_command *)cursor;
        if (command->cmdsize<sizeof(*command) || command->cmdsize>end-cursor) break;
        if (command->cmd==LC_SEGMENT_64 && command->cmdsize>=sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment=(const struct segment_command_64 *)command;
            if (address>=segment->vmaddr && address-segment->vmaddr<segment->vmsize)
                return (segment->initprot & VM_PROT_EXECUTE)!=0;
        }
        cursor+=command->cmdsize;
    }
    return NO;
}

static BOOL GBAppendPC(NSMutableString *text, uintptr_t pc) {
    Dl_info info = {0};
    if (pc && dladdr((void *)pc,&info) && info.dli_fname) {
        if (!GBIsImageCode(pc,&info)) {
            [text appendFormat:@"  %p (outside executable image segments; unwind stopped)\n",(void *)pc];
            return NO;
        }
        [text appendFormat:@"  %p %s+0x%llx %s\n",(void *)pc,info.dli_fname,
            (unsigned long long)(pc-(uintptr_t)info.dli_fbase),info.dli_sname ?: "?"];
        return YES;
    }
    // Anonymous executable memory (such as the FEX JIT pool).
    vm_address_t region=(vm_address_t)pc;
    vm_size_t length=0;
    vm_region_basic_info_data_64_t memory={0};
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object=MACH_PORT_NULL;
    kern_return_t kr=vm_region_64(mach_task_self(),&region,&length,VM_REGION_BASIC_INFO_64,
        (vm_region_info_t)&memory,&count,&object);
    if (object!=MACH_PORT_NULL) mach_port_deallocate(mach_task_self(),object);
    if (pc && kr==KERN_SUCCESS && region<=pc && pc-region<length && (memory.protection & VM_PROT_EXECUTE)) {
        [text appendFormat:@"  %p (anonymous executable mapping)\n",(void *)pc];
        return YES;
    }
    [text appendFormat:@"  %p (executable mapping not verified; unwind stopped)\n",(void *)pc];
    return NO;
}

BOOL GBWriteWindowsStacks(NSString *path, NSString *context) {
    NSMutableString *report = [NSMutableString stringWithFormat:@"epoch=%.3f pid=%d %@\n", NSDate.date.timeIntervalSince1970, getpid(), context];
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
