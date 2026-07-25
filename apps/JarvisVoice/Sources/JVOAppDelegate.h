#import <AppKit/AppKit.h>

@class JVOLoginItem;
@class JVOPermissions;

NS_ASSUME_NONNULL_BEGIN

typedef void (^JVOStopCurrentTaskHandler)(void);
typedef void (^JVOListeningChangedHandler)(BOOL enabled);
typedef void (^JVOOpenControlPanelHandler)(void);

@interface JVOAppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, copy) NSString *statusTitle;
@property(nonatomic, copy) NSArray<NSString *> *activeJobTitles;
@property(nonatomic, readonly, getter=isListeningEnabled) BOOL listeningEnabled;
@property(nonatomic) BOOL stopCurrentTaskEnabled;
@property(nonatomic, copy, nullable) JVOStopCurrentTaskHandler stopCurrentTaskHandler;
@property(nonatomic, copy, nullable) JVOListeningChangedHandler listeningChangedHandler;
@property(nonatomic, copy, nullable) JVOOpenControlPanelHandler openControlPanelHandler;
- (instancetype)init;
- (instancetype)initWithPermissions:(JVOPermissions *)permissions
                          loginItem:(JVOLoginItem *)loginItem NS_DESIGNATED_INITIALIZER;
- (void)requestStopCurrentTask;
- (void)showNotificationWithTitle:(NSString *)title body:(NSString *)body;
@end

NS_ASSUME_NONNULL_END
