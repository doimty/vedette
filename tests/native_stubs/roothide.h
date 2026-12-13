#pragma once
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
NSString *VDTTestJbroot(NSString *path);
#ifdef __cplusplus
}
#endif
#define jbroot(path) VDTTestJbroot(path)
#define VDT_TEST_STATE_DIRECTORY(name) [jbroot(@"/var/tmp/vedette-state") stringByAppendingPathComponent:(name)]
