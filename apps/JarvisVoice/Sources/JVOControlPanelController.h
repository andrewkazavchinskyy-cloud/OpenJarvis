#import <AppKit/AppKit.h>

@class JVOAppDelegate;
@class JVOConversationStore;
@class JVOVoiceCoordinator;

NS_ASSUME_NONNULL_BEGIN

@interface JVOControlPanelController : NSWindowController
- (instancetype)initWithAppDelegate:(JVOAppDelegate *)appDelegate
                        coordinator:(JVOVoiceCoordinator *)coordinator
                  conversationStore:(JVOConversationStore *)conversationStore
    NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithWindow:(nullable NSWindow *)window NS_UNAVAILABLE;
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (void)showPanel;
@end

NS_ASSUME_NONNULL_END
