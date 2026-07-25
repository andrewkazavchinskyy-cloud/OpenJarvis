#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

/// Persists only bounded execution metadata. Prompts, output, stderr, environment,
/// and request configuration are deliberately never accepted by this API.
@interface JVOJobStore : NSObject

+ (instancetype)defaultStore;

- (instancetype)initWithFileURL:(NSURL *)fileURL
                    maximumJobs:(NSUInteger)maximumJobs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)recordJobID:(NSUUID *)jobID
              state:(JVOJobState)state
           threadID:(nullable NSString *)threadID
          timestamp:(NSDate *)timestamp;

/// Newest records first. Each dictionary contains jobID, state, createdAt,
/// updatedAt, and optionally threadID.
- (NSArray<NSDictionary<NSString *, id> *> *)recentJobs;

@end

NS_ASSUME_NONNULL_END
