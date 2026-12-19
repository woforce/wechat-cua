#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static void (*orig_setSharingType)(id self, SEL _cmd, NSWindowSharingType type);

static void hook_setSharingType(id self, SEL _cmd, NSWindowSharingType type) {
    if (type == NSWindowSharingNone) {
        type = NSWindowSharingReadWrite;
    }
    orig_setSharingType(self, _cmd, type);
}

__attribute__((constructor))
static void wechat_sharing_hook_init(void) {
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidFinishLaunchingNotification
        object:nil queue:[NSOperationQueue mainQueue]
        usingBlock:^(NSNotification *note) {
            Method m = class_getInstanceMethod([NSWindow class], @selector(setSharingType:));
            orig_setSharingType = (void (*)(id, SEL, NSWindowSharingType))method_getImplementation(m);
            method_setImplementation(m, (IMP)hook_setSharingType);
            NSLog(@"[WeChatSharingHook] setSharingType: swizzled");
        }];
}
