#import <Foundation/Foundation.h>

// Only the JIT handoff is resumable. A failed or completed game launch never
// leaves a marker that can repeatedly boot the native Windows engine.
NSTimeInterval gb_windows_jit_pending_deadline(NSString *documents);
BOOL gb_windows_record_jit_handoff(NSString *documents);
void gb_windows_clear_jit_handoff(NSString *documents);
