#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const JVOConversationHistoryEnabledDefaultsKey;
FOUNDATION_EXPORT NSNotificationName const JVOConversationStoreDidChangeNotification;

@interface JVOConversationStore : NSObject
+ (instancetype)defaultStore;
- (instancetype)initWithFileURL:(NSURL *)fileURL
                 maximumRecords:(NSUInteger)maximumRecords;
- (instancetype)initWithFileURL:(NSURL *)fileURL
                 maximumRecords:(NSUInteger)maximumRecords
                   userDefaults:(NSUserDefaults *)userDefaults NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (void)recordRequestID:(NSUUID *)requestID
                command:(NSString *)command
                   kind:(NSString *)kind
               provider:(NSString *)provider
                  model:(NSString *)model
              timestamp:(NSDate *)timestamp;
- (void)setHistoryEnabled:(BOOL)enabled;
- (void)recordEvent:(JVOJobEvent *)event requestID:(NSUUID *)requestID;
- (NSArray<NSDictionary<NSString *, id> *> *)recentRecords;
- (void)clearHistory;
@end

NS_ASSUME_NONNULL_END
