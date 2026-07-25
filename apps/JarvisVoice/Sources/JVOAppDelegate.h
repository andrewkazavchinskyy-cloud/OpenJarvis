#import <AppKit/AppKit.h>

@class JVOLoginItem;
@class JVOPermissions;

NS_ASSUME_NONNULL_BEGIN

typedef void (^JVOStopCurrentTaskHandler)(void);

@interface JVOAppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, copy) NSString *statusTitle;
@property(nonatomic, copy) NSArray<NSString *> *activeJobTitles;
@property(nonatomic, readonly, getter=isListeningEnabled) BOOL listeningEnabled;
@property(nonatomic) BOOL stopCurrentTaskEnabled;
@property(nonatomic, copy, nullable) JVOStopCurrentTaskHandler stopCurrentTaskHandler;
- (instancetype)init;
- (instancetype)initWithPermissions:(JVOPermissions *)permissions
                          loginItem:(JVOLoginItem *)loginItem NS_DESIGNATED_INITIALIZER;
- (void)requestStopCurrentTask;
@end

NS_ASSUME_NONNULL_END
