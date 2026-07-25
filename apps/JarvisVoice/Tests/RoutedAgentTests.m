#import <Foundation/Foundation.h>

#import "JVORoutedAgentRunner.h"

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static BOOL JVOWaitUntil(BOOL (^condition)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition() && deadline.timeIntervalSinceNow > 0.0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}

@interface JVOFakeAgentRunner : NSObject <JVOCodexRunning>
@property(nonatomic) BOOL failStart;
@property(nonatomic) NSUInteger startCount;
@property(nonatomic) NSUInteger cancelCount;
@property(nonatomic, strong, nullable) JVOCommandRequest *lastRequest;
@property(nonatomic, copy, nullable) JVOJobEventHandler eventHandler;
@property(nonatomic, strong, nullable) NSUUID *jobID;
@end

@implementation JVOFakeAgentRunner
- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    self.startCount += 1;
    self.lastRequest = request;
    if (self.failStart) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"test" code:1 userInfo:nil];
        }
        return nil;
    }
    self.jobID = NSUUID.UUID;
    self.eventHandler = eventHandler;
    return self.jobID;
}
- (void)cancelJob:(NSUUID *)jobID {
    if ([jobID isEqual:self.jobID]) {
        self.cancelCount += 1;
    }
}
- (void)emitState:(JVOJobState)state message:(NSString *)message {
    JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:state
                                                  threadID:nil
                                                   message:message
                                                 timestamp:NSDate.date];
    self.eventHandler(self.jobID, event);
}
@end

static JVOCommandRequest *JVORequest(NSString *provider, NSString *model) {
    return [[JVOCommandRequest alloc] initWithCommand:@"What time is it?"
                                     workingDirectory:NSTemporaryDirectory()
                                             provider:provider
                                                model:model
                                      reasoningEffort:@"low"];
}

static JVORoutedAgentRunner *JVORouter(JVOFakeAgentRunner *codex,
                                        JVOFakeAgentRunner *gemini,
                                        JVOFakeAgentRunner *xai,
                                        JVOFakeAgentRunner *openRouter) {
    return [[JVORoutedAgentRunner alloc]
        initWithCodexRunner:codex
        geminiRunner:gemini
        xaiRunner:xai
        openRouterRunner:openRouter];
}

static void TestCodexOnlyRequiresExplicitCloudOptIn(void) {
    JVOFakeAgentRunner *codex = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *gemini = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *xai = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *openRouter = [[JVOFakeAgentRunner alloc] init];
    JVORoutedAgentRunner *router = JVORouter(codex, gemini, xai, openRouter);
    NSUUID *outerJobID = [router startRequest:JVORequest(JVOProviderCodex, @"gpt-5.6-luna")
                                 eventHandler:^(NSUUID *jobID, JVOJobEvent *event) {
        (void)jobID;
        (void)event;
    } error:nil];
    JVOAssert(outerJobID != nil && codex.startCount == 1 &&
                  gemini.startCount == 0 && xai.startCount == 0 &&
                  openRouter.startCount == 0,
              @"Codex-only mode must not send a question to cloud providers.");
    [router cancelJob:outerJobID];
    JVOAssert(codex.cancelCount == 1, @"Cancellation must reach the selected provider.");
}

static void TestExplicitGeminiFailureDoesNotFallback(void) {
    JVOFakeAgentRunner *codex = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *gemini = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *xai = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *openRouter = [[JVOFakeAgentRunner alloc] init];
    JVORoutedAgentRunner *router = JVORouter(codex, gemini, xai, openRouter);
    __block NSUInteger failureCount = 0;
    __block JVOJobEvent *receivedEvent = nil;
    NSUUID *jobID = [router startRequest:JVORequest(JVOProviderGemini, @"gemini-3.6-flash")
                             eventHandler:^(NSUUID *eventJobID, JVOJobEvent *event) {
        (void)eventJobID;
        if (event.state == JVOJobStateFailed) {
            failureCount += 1;
            receivedEvent = event;
        }
    } error:nil];
    JVOAssert(jobID != nil && gemini.startCount == 1 && codex.startCount == 0,
              @"An explicit Gemini test must use only Gemini.");
    [gemini emitState:JVOJobStateFailed message:@"provider failed"];
    JVOAssert(JVOWaitUntil(^BOOL { return failureCount == 1; }, 1.0) &&
                  codex.startCount == 0,
              @"Explicit provider failures must remain visible instead of falling back.");
    JVOAssert([receivedEvent.provider isEqualToString:JVOProviderGemini] &&
                  [receivedEvent.model isEqualToString:@"gemini-3.6-flash"],
              @"Routed events must identify the provider and model that actually ran.");
}

static void TestAutomaticFallbackChain(void) {
    JVOFakeAgentRunner *codex = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *gemini = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *xai = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *openRouter = [[JVOFakeAgentRunner alloc] init];
    JVORoutedAgentRunner *router = JVORouter(codex, gemini, xai, openRouter);
    __block NSUInteger completedCount = 0;
    __block JVOJobEvent *completedEvent = nil;
    NSUUID *outerJobID = [router startRequest:JVORequest(JVOProviderAutomatic, @"grok-4.5")
                                 eventHandler:^(NSUUID *jobID, JVOJobEvent *event) {
        (void)jobID;
        if (event.state == JVOJobStateCompleted) {
            completedCount += 1;
            completedEvent = event;
        }
    } error:nil];
    JVOAssert(outerJobID != nil && xai.startCount == 1 &&
                  gemini.startCount == 0 && codex.startCount == 0,
              @"Automatic mode must try Grok first.");
    [xai emitState:JVOJobStateFailed message:@"xAI failed"];
    JVOAssert(JVOWaitUntil(^BOOL { return gemini.startCount == 1; }, 1.0),
              @"Automatic mode must try Gemini after Grok.");
    [xai emitState:JVOJobStateCompleted message:@"late Grok answer"];
    [gemini emitState:JVOJobStateFailed message:@"Gemini failed"];
    JVOAssert(JVOWaitUntil(^BOOL { return codex.startCount == 1; }, 1.0),
              @"Automatic mode must reach contained Codex.");
    [gemini emitState:JVOJobStateCompleted message:@"late Gemini answer"];
    [codex emitState:JVOJobStateCompleted message:@"Codex fallback answer"];
    JVOAssert(JVOWaitUntil(^BOOL { return completedCount == 1; }, 1.0) &&
                  [completedEvent.message isEqualToString:@"Codex fallback answer"],
              @"Automatic fallback must complete exactly once.");
    JVOAssert([completedEvent.provider isEqualToString:JVOProviderCodex] &&
                  [completedEvent.model isEqualToString:@"gpt-5.6-luna"],
              @"Fallback events must report the provider and model that answered.");
}

static void TestOpenRouterSelectionPreservesModel(void) {
    JVOFakeAgentRunner *codex = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *gemini = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *xai = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *openRouter = [[JVOFakeAgentRunner alloc] init];
    JVORoutedAgentRunner *router = JVORouter(codex, gemini, xai, openRouter);
    __block JVOJobEvent *completedEvent = nil;
    NSString *model = @"anthropic/claude-opus-5-fast";
    NSUUID *jobID = [router startRequest:JVORequest(JVOProviderOpenRouter, model)
                             eventHandler:^(NSUUID *eventJobID, JVOJobEvent *event) {
        (void)eventJobID;
        if (event.state == JVOJobStateCompleted) {
            completedEvent = event;
        }
    } error:nil];
    JVOAssert(jobID != nil && openRouter.startCount == 1 &&
                  [openRouter.lastRequest.model isEqualToString:model] &&
                  codex.startCount == 0,
              @"OpenRouter must receive the exact model selected by the user.");
    [openRouter emitState:JVOJobStateCompleted message:@"selected model answer"];
    JVOAssert(JVOWaitUntil(^BOOL { return completedEvent != nil; }, 1.0) &&
                  [completedEvent.provider isEqualToString:JVOProviderOpenRouter] &&
                  [completedEvent.model isEqualToString:model],
              @"OpenRouter completion metadata must remain visible.");
}

static void TestExplicitProviderStartupFailureIsVisible(void) {
    JVOFakeAgentRunner *codex = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *gemini = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *xai = [[JVOFakeAgentRunner alloc] init];
    JVOFakeAgentRunner *openRouter = [[JVOFakeAgentRunner alloc] init];
    openRouter.failStart = YES;
    JVORoutedAgentRunner *router = JVORouter(codex, gemini, xai, openRouter);
    NSError *error = nil;
    NSUUID *jobID = [router startRequest:JVORequest(
        JVOProviderOpenRouter, @"openrouter/auto")
                             eventHandler:^(NSUUID *eventJobID, JVOJobEvent *event) {
        (void)eventJobID;
        (void)event;
    } error:&error];
    JVOAssert(jobID == nil && error != nil && codex.startCount == 0,
              @"An unavailable explicitly selected provider must not hide behind Codex.");
}

int main(void) {
    @autoreleasepool {
        TestCodexOnlyRequiresExplicitCloudOptIn();
        TestExplicitGeminiFailureDoesNotFallback();
        TestAutomaticFallbackChain();
        TestOpenRouterSelectionPreservesModel();
        TestExplicitProviderStartupFailureIsVisible();
        puts("RoutedAgentTests: PASS");
    }
    return 0;
}
