#import <Foundation/Foundation.h>

#import "JVOContracts.h"

NS_ASSUME_NONNULL_BEGIN

@interface JVORoutedAgentRunner : NSObject <JVOCodexRunning>
- (instancetype)initWithCodexRunner:(id<JVOCodexRunning>)codexRunner
                       geminiRunner:(id<JVOCodexRunning>)geminiRunner
                           xaiRunner:(id<JVOCodexRunning>)xaiRunner
                    openRouterRunner:(id<JVOCodexRunning>)openRouterRunner
    NS_DESIGNATED_INITIALIZER;
- (instancetype)init;
@end

NS_ASSUME_NONNULL_END
