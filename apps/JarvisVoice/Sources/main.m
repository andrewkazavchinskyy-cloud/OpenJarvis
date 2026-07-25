#import <AppKit/AppKit.h>

#import "JVOAppDelegate.h"
#import "JVOVoiceCoordinator.h"

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        JVOAppDelegate *delegate = [[JVOAppDelegate alloc] init];
        JVOVoiceCoordinator *coordinator = [[JVOVoiceCoordinator alloc]
            initWithAppDelegate:delegate];
        delegate.listeningChangedHandler = ^(BOOL enabled) {
            [coordinator setListeningEnabled:enabled];
        };
        delegate.stopCurrentTaskHandler = ^{
            [coordinator stopCurrentJob];
        };
        application.delegate = delegate;
        [application run];
        [coordinator stop];
    }
    return 0;
}
