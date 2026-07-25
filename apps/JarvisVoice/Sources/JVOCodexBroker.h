#import <Foundation/Foundation.h>

#import "JVOContracts.h"

@class JVOJobStore;

NS_ASSUME_NONNULL_BEGIN

typedef void (^JVOCodexProcessDataHandler)(NSData * _Nullable data);
typedef void (^JVOCodexProcessTerminationHandler)(int terminationStatus);

/// Minimal process boundary used to keep tests fully offline.
@protocol JVOCodexProcess <NSObject>
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardOutputHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardErrorHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessTerminationHandler terminationHandler;

- (BOOL)launchExecutableURL:(NSURL *)executableURL
                  arguments:(NSArray<NSString *> *)arguments
        workingDirectoryURL:(NSURL *)workingDirectoryURL
          standardInputData:(NSData *)standardInputData
                      error:(NSError **)error;
- (void)cancelProcessGroup;
@end

typedef id<JVOCodexProcess> _Nonnull (^JVOCodexProcessFactory)(void);

@interface JVOCodexBroker : NSObject <JVOCodexRunning>

- (instancetype)initWithJobStore:(JVOJobStore *)jobStore
                  processFactory:(JVOCodexProcessFactory)processFactory NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

@end

NS_ASSUME_NONNULL_END
