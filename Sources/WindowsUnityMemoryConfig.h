#import <Foundation/Foundation.h>

// Apply a temporary memory profile only to the imported Unity game copy.
// The original configuration is journaled before any write and is restored
// on normal exit or on the next GameBox launch after an interrupted session.
BOOL gb_windows_apply_unity_memory_config(NSString *documents, NSString *executable, BOOL *applied, NSError **error);
BOOL gb_windows_restore_unity_memory_config(NSString *documents, NSError **error);
