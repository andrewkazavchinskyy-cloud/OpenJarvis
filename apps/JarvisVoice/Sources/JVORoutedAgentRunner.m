#import "JVORoutedAgentRunner.h"

#import "JVOCodexBroker.h"
#import "JVOGeminiClient.h"
#import "JVOOpenRouterClient.h"
#import "JVOXAIClient.h"

static NSString *const JVORoutedAgentErrorDomain = @"com.andrej.jarvisvoice.RoutedAgent";

typedef NS_ENUM(NSInteger, JVOAgentProvider) {
    JVOAgentProviderCodex,
    JVOAgentProviderGemini,
    JVOAgentProviderXAI,
    JVOAgentProviderOpenRouter,
};

@interface JVORoutedJob : NSObject
@property(nonatomic, strong) NSUUID *outerJobID;
@property(nonatomic, strong) JVOCommandRequest *request;
@property(nonatomic, copy) JVOJobEventHandler eventHandler;
@property(nonatomic, strong, nullable) NSUUID *innerJobID;
@property(nonatomic, strong, nullable) id<JVOCodexRunning> activeRunner;
@property(nonatomic) JVOAgentProvider provider;
@property(nonatomic, copy, nullable) NSString *activeProviderIdentifier;
@property(nonatomic, copy, nullable) NSString *activeModel;
@property(nonatomic) BOOL terminal;
@end
@implementation JVORoutedJob
@end

@interface JVORoutedAgentRunner ()
@property(nonatomic, strong) id<JVOCodexRunning> codexRunner;
@property(nonatomic, strong) id<JVOCodexRunning> geminiRunner;
@property(nonatomic, strong) id<JVOCodexRunning> xaiRunner;
@property(nonatomic, strong) id<JVOCodexRunning> openRouterRunner;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVORoutedJob *> *jobs;
@end

@implementation JVORoutedAgentRunner

- (instancetype)init {
    return [self initWithCodexRunner:[[JVOCodexBroker alloc] init]
                       geminiRunner:[[JVOGeminiClient alloc] init]
                           xaiRunner:[[JVOXAIClient alloc] init]
                    openRouterRunner:[[JVOOpenRouterClient alloc] init]];
}

- (instancetype)initWithCodexRunner:(id<JVOCodexRunning>)codexRunner
                       geminiRunner:(id<JVOCodexRunning>)geminiRunner
                           xaiRunner:(id<JVOCodexRunning>)xaiRunner
                    openRouterRunner:(id<JVOCodexRunning>)openRouterRunner {
    NSParameterAssert(codexRunner != nil);
    NSParameterAssert(geminiRunner != nil);
    NSParameterAssert(xaiRunner != nil);
    NSParameterAssert(openRouterRunner != nil);
    self = [super init];
    if (self) {
        _codexRunner = codexRunner;
        _geminiRunner = geminiRunner;
        _xaiRunner = xaiRunner;
        _openRouterRunner = openRouterRunner;
        _queue = dispatch_queue_create("com.andrej.jarvisvoice.agent-router",
                                       DISPATCH_QUEUE_SERIAL);
        _jobs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    NSUUID *outerJobID = [NSUUID UUID];
    JVORoutedJob *job = [[JVORoutedJob alloc] init];
    job.outerJobID = outerJobID;
    job.request = request;
    job.eventHandler = eventHandler;
    __block NSError *startError = nil;
    __block BOOL started = NO;
    dispatch_sync(self.queue, ^{
        self.jobs[outerJobID] = job;
        if ([request.provider isEqualToString:JVOProviderAutomatic]) {
            started = [self startXAIForJob:job error:&startError];
            if (!started) {
                started = [self startGeminiForJob:job error:&startError];
            }
        } else if ([request.provider isEqualToString:JVOProviderXAI]) {
            started = [self startXAIForJob:job error:&startError];
        } else if ([request.provider isEqualToString:JVOProviderGemini]) {
            started = [self startGeminiForJob:job error:&startError];
        } else if ([request.provider isEqualToString:JVOProviderOpenRouter]) {
            started = [self startOpenRouterForJob:job error:&startError];
        }
        BOOL mayUseCodex = [request.provider isEqualToString:JVOProviderAutomatic] ||
            [request.provider isEqualToString:JVOProviderCodex];
        if (!started && mayUseCodex) {
            started = [self startCodexFallbackForJob:job error:&startError];
        }
        if (!started) {
            [self.jobs removeObjectForKey:outerJobID];
        }
    });
    if (!started) {
        if (error != NULL) {
            *error = startError ?: [NSError errorWithDomain:JVORoutedAgentErrorDomain
                                                        code:1
                                                    userInfo:@{
                NSLocalizedDescriptionKey : @"No agent provider could start."
            }];
        }
        return nil;
    }
    return outerJobID;
}

- (void)cancelJob:(NSUUID *)jobID {
    __block id<JVOCodexRunning> runner = nil;
    __block NSUUID *innerJobID = nil;
    dispatch_sync(self.queue, ^{
        JVORoutedJob *job = self.jobs[jobID];
        if (job == nil || job.terminal) {
            return;
        }
        runner = job.activeRunner;
        innerJobID = job.innerJobID;
    });
    if (runner != nil && innerJobID != nil) {
        [runner cancelJob:innerJobID];
    }
}

- (BOOL)startXAIForJob:(JVORoutedJob *)job error:(NSError **)error {
    JVOCommandRequest *request = [[JVOCommandRequest alloc]
        initWithCommand:job.request.command
        workingDirectory:job.request.workingDirectory
        provider:JVOProviderXAI
        model:@"grok-4.5"
        reasoningEffort:@"low"];
    return [self startRunner:self.xaiRunner
                     request:request
                      forJob:job
                    provider:JVOAgentProviderXAI
                       error:error];
}

- (BOOL)startGeminiForJob:(JVORoutedJob *)job error:(NSError **)error {
    JVOCommandRequest *request = [[JVOCommandRequest alloc]
        initWithCommand:job.request.command
        workingDirectory:job.request.workingDirectory
        provider:JVOProviderGemini
        model:@"gemini-3.6-flash"
        reasoningEffort:@"low"];
    return [self startRunner:self.geminiRunner
                     request:request
                      forJob:job
                    provider:JVOAgentProviderGemini
                       error:error];
}

- (BOOL)startOpenRouterForJob:(JVORoutedJob *)job error:(NSError **)error {
    JVOCommandRequest *request = [[JVOCommandRequest alloc]
        initWithCommand:job.request.command
        workingDirectory:job.request.workingDirectory
        provider:JVOProviderOpenRouter
        model:job.request.model
        reasoningEffort:job.request.reasoningEffort];
    return [self startRunner:self.openRouterRunner
                     request:request
                      forJob:job
                    provider:JVOAgentProviderOpenRouter
                       error:error];
}

- (BOOL)startCodexFallbackForJob:(JVORoutedJob *)job error:(NSError **)error {
    BOOL cloudRequest = ![job.request.provider isEqualToString:JVOProviderCodex];
    NSString *model = cloudRequest ? @"gpt-5.6-luna" : job.request.model;
    NSString *effort = cloudRequest ? @"low" : job.request.reasoningEffort;
    JVOCommandRequest *fallbackRequest = [[JVOCommandRequest alloc]
        initWithCommand:job.request.command
        workingDirectory:job.request.workingDirectory
        provider:JVOProviderCodex
        model:model
        reasoningEffort:effort];
    return [self startRunner:self.codexRunner
                     request:fallbackRequest
                      forJob:job
                    provider:JVOAgentProviderCodex
                       error:error];
}

- (BOOL)startRunner:(id<JVOCodexRunning>)runner
             request:(JVOCommandRequest *)request
              forJob:(JVORoutedJob *)job
         provider:(JVOAgentProvider)provider
            error:(NSError **)error {
    job.activeRunner = runner;
    job.provider = provider;
    job.activeProviderIdentifier = request.provider;
    job.activeModel = request.model;
    __weak typeof(self) weakSelf = self;
    NSUUID *outerJobID = job.outerJobID;
    NSUUID *innerJobID = [runner startRequest:request
        eventHandler:^(NSUUID *eventJobID, JVOJobEvent *event) {
        dispatch_queue_t routeQueue = weakSelf.queue;
        if (routeQueue == nil) {
            return;
        }
        dispatch_async(routeQueue, ^{
            [weakSelf handleEvent:event innerJobID:eventJobID outerJobID:outerJobID];
        });
    } error:error];
    if (innerJobID == nil) {
        job.activeRunner = nil;
        job.innerJobID = nil;
        return NO;
    }
    job.innerJobID = innerJobID;
    return YES;
}

- (void)handleEvent:(JVOJobEvent *)event
         innerJobID:(NSUUID *)innerJobID
         outerJobID:(NSUUID *)outerJobID {
    JVORoutedJob *job = self.jobs[outerJobID];
    if (job == nil || job.terminal || ![job.innerJobID isEqual:innerJobID]) {
        return;
    }
    if (event.state == JVOJobStateFailed) {
        NSError *fallbackError = nil;
        if (job.provider == JVOAgentProviderXAI &&
            [job.request.provider isEqualToString:JVOProviderAutomatic] &&
            [self startGeminiForJob:job error:&fallbackError]) {
            return;
        }
        if ([job.request.provider isEqualToString:JVOProviderAutomatic] &&
            job.provider != JVOAgentProviderCodex &&
            [self startCodexFallbackForJob:job error:&fallbackError]) {
            return;
        }
    }
    BOOL terminal = event.state == JVOJobStateCompleted ||
        event.state == JVOJobStateFailed || event.state == JVOJobStateCancelled;
    if (terminal) {
        job.terminal = YES;
    }
    JVOJobEvent *routedEvent = [[JVOJobEvent alloc]
        initWithState:event.state
        threadID:event.threadID
        message:event.message
        provider:job.activeProviderIdentifier
        model:job.activeModel
        timestamp:event.timestamp];
    JVOJobEventHandler handler = job.eventHandler;
    handler(outerJobID, routedEvent);
    if (terminal) {
        [self.jobs removeObjectForKey:outerJobID];
    }
}

@end
