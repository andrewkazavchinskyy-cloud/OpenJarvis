#import <AppKit/AppKit.h>

#import "JVOAppDelegate.h"

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        JVOAppDelegate *delegate = [[JVOAppDelegate alloc] init];
        application.delegate = delegate;
        [application run];
    }
    return 0;
}
