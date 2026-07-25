#import <Foundation/Foundation.h>
#import <unistd.h>

#import "JVOCodexBroker.h"
#import "JVOJobStore.h"

static int JVOFailureCount = 0;

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        JVOFailureCount++;
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
    }
}

static BOOL JVOIsTerminalState(JVOJobState state) {
    return state == JVOJobStateCompleted || state == JVOJobStateFailed || state == JVOJobStateCancelled;
}

@interface JVOEventCollector : NSObject
@property(nonatomic, strong) NSCondition *condition;
@property(nonatomic, strong) NSMutableArray<JVOJobEvent *> *events;
@end

@implementation JVOEventCollector

- (instancetype)init {
    self = [super init];
    if (self) {
        _condition = [[NSCondition alloc] init];
        _events = [NSMutableArray array];
    }
    return self;
}

- (void)recordEvent:(JVOJobEvent *)event {
    [self.condition lock];
    [self.events addObject:event];
    [self.condition broadcast];
    [self.condition unlock];
}

- (JVOJobEvent *)waitForTerminalEvent {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    [self.condition lock];
    while (YES) {
        for (JVOJobEvent *event in self.events) {
            if (JVOIsTerminalState(event.state)) {
                [self.condition unlock];
                return event;
            }
        }
        if (![self.condition waitUntilDate:deadline]) {
            [self.condition unlock];
            return nil;
        }
    }
}

- (NSArray<JVOJobEvent *> *)snapshot {
    [self.condition lock];
    NSArray<JVOJobEvent *> *snapshot = [self.events copy];
    [self.condition unlock];
    return snapshot;
}

@end

@interface JVOFakeCodexProcess : NSObject <JVOCodexProcess>
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardOutputHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardErrorHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessTerminationHandler terminationHandler;
@property(nonatomic, strong) NSURL *executableURL;
@property(nonatomic, copy) NSArray<NSString *> *arguments;
@property(nonatomic, strong) NSURL *workingDirectoryURL;
@property(nonatomic, copy) NSData *standardInputData;
@property(nonatomic) NSUInteger launchCount;
@property(nonatomic) NSUInteger cancellationCount;
@property(nonatomic, strong, nullable) NSError *launchError;
@end

@implementation JVOFakeCodexProcess

- (BOOL)launchExecutableURL:(NSURL *)executableURL
                  arguments:(NSArray<NSString *> *)arguments
        workingDirectoryURL:(NSURL *)workingDirectoryURL
          standardInputData:(NSData *)standardInputData
                      error:(NSError **)error {
    self.launchCount++;
    self.executableURL = executableURL;
    self.arguments = [arguments copy];
    self.workingDirectoryURL = workingDirectoryURL;
    self.standardInputData = [standardInputData copy];
    if (self.launchError != nil) {
        if (error != NULL) {
            *error = self.launchError;
        }
        return NO;
    }
    return YES;
}

- (void)cancelProcessGroup {
    self.cancellationCount++;
}

- (void)emitStandardOutput:(NSString *)text {
    JVOCodexProcessDataHandler handler = self.standardOutputHandler;
    if (handler != nil) {
        handler([text dataUsingEncoding:NSUTF8StringEncoding]);
    }
}

- (void)emitStandardErrorData:(NSData *)data {
    JVOCodexProcessDataHandler handler = self.standardErrorHandler;
    if (handler != nil) {
        handler(data);
    }
}

- (void)terminateWithStatus:(int)status {
    JVOCodexProcessTerminationHandler handler = self.terminationHandler;
    if (handler != nil) {
        handler(status);
    }
}

@end

static JVOJobStore *JVONewStore(NSUInteger maximumJobs, NSURL **fileURL) {
    NSURL *directoryURL = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"jvo-codex-%@", NSUUID.UUID.UUIDString]]
                                       isDirectory:YES];
    NSURL *URL = [directoryURL URLByAppendingPathComponent:@"jobs.json" isDirectory:NO];
    if (fileURL != NULL) {
        *fileURL = URL;
    }
    return [[JVOJobStore alloc] initWithFileURL:URL maximumJobs:maximumJobs];
}

static JVOCodexBroker *JVONewBroker(JVOFakeCodexProcess *process,
                                    JVOJobStore *store,
                                    NSUInteger *factoryCount) {
    return [[JVOCodexBroker alloc] initWithJobStore:store processFactory:^id<JVOCodexProcess>{
        (*factoryCount)++;
        return process;
    }];
}

static JVOCommandRequest *JVONewRequest(NSString *command) {
    return [[JVOCommandRequest alloc] initWithCommand:command
                                    workingDirectory:NSTemporaryDirectory()
                                        provider:JVOProviderCodex
                                               model:@"gpt-test"
                                     reasoningEffort:@"high"];
}

static NSUUID *JVOStart(JVOCodexBroker *broker, JVOCommandRequest *request, JVOEventCollector *collector) {
    NSError *error;
    NSUUID *jobID = [broker startRequest:request
                           eventHandler:^(__unused NSUUID *eventJobID, JVOJobEvent *event) {
        [collector recordEvent:event];
    }
                                  error:&error];
    JVOAssert(jobID != nil, [NSString stringWithFormat:@"startRequest failed: %@", error]);
    return jobID;
}

static void JVOTestInvocationAndPromptEnvelope(void) {
    JVOFakeCodexProcess *process = [[JVOFakeCodexProcess alloc] init];
    NSUInteger factoryCount = 0;
    JVOJobStore *store = JVONewStore(10, NULL);
    JVOCodexBroker *broker = JVONewBroker(process, store, &factoryCount);
    JVOEventCollector *collector = [[JVOEventCollector alloc] init];
    NSString *command = @"Click Save exactly; secret=SUPERSECRET";
    JVOStart(broker, JVONewRequest(command), collector);

    NSArray<NSString *> *expectedArguments = @[
        @"codex", @"-a", @"never", @"-s", @"workspace-write",
        @"-m", @"gpt-test", @"-c", @"model_reasoning_effort=\"high\"",
        @"exec", @"--json", @"--skip-git-repo-check", @"-C",
        NSTemporaryDirectory().stringByStandardizingPath, @"-",
    ];
    JVOAssert(factoryCount == 1, @"The process factory must be called exactly once.");
    JVOAssert([process.executableURL.path isEqualToString:@"/usr/bin/env"], @"Broker must execute /usr/bin/env.");
    JVOAssert([process.arguments isEqualToArray:expectedArguments], @"Codex argv order or value is incorrect.");
    JVOAssert(![process.arguments containsObject:@"danger-full-access"],
              @"Voice jobs must never request unrestricted host access.");
    JVOAssert(process.workingDirectoryURL.path.isAbsolutePath, @"Working directory must be absolute.");

    NSString *prompt = [[NSString alloc] initWithData:process.standardInputData encoding:NSUTF8StringEncoding];
    JVOAssert([prompt containsString:@"Do not ask for clarification"], @"Prompt must prohibit clarification.");
    JVOAssert([prompt containsString:@"Work only inside the provided Jarvis workspace"],
              @"Prompt must state the workspace-only execution boundary.");
    JVOAssert([prompt containsString:@"Refuse desktop UI"],
              @"Prompt must refuse effects that exceed the workspace boundary.");
    JVOAssert(![prompt containsString:@"orca computer"],
              @"Prompt must not instruct Codex to perform unrestricted desktop actions.");
    JVOAssert([prompt hasSuffix:command], @"Prompt must preserve the exact user command at the end.");
}

static void JVOTestIncrementalSuccessAndOnceOnlyCompletion(void) {
    JVOFakeCodexProcess *process = [[JVOFakeCodexProcess alloc] init];
    NSUInteger factoryCount = 0;
    JVOJobStore *store = JVONewStore(10, NULL);
    JVOCodexBroker *broker = JVONewBroker(process, store, &factoryCount);
    JVOEventCollector *collector = [[JVOEventCollector alloc] init];
    JVOStart(broker, JVONewRequest(@"finish"), collector);

    [process emitStandardOutput:@"{\"type\":\"thread.st"];
    [process emitStandardOutput:
        @"arted\",\"thread_id\":\"thread-123\"}\n"
         "{\"type\":\"turn.started\"}\n"
         "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"done\"}}\n"
         "{\"type\":\"turn.completed\"}\n"];
    JVOJobEvent *terminalEvent = [collector waitForTerminalEvent];
    JVOAssert(terminalEvent.state == JVOJobStateCompleted, @"turn.completed must complete the job.");
    JVOAssert([terminalEvent.threadID isEqualToString:@"thread-123"], @"thread.started ID must propagate.");
    JVOAssert([terminalEvent.message isEqualToString:@"done"], @"Final event must include the agent message.");

    [process emitStandardOutput:@"{\"type\":\"error\",\"message\":\"late\"}\n"];
    [process terminateWithStatus:1];
    usleep(100000);
    NSUInteger terminalCount = 0;
    for (JVOJobEvent *event in collector.snapshot) {
        if (JVOIsTerminalState(event.state)) {
            terminalCount++;
        }
    }
    JVOAssert(terminalCount == 1, @"Completion must be emitted exactly once.");
}

static void JVOTestTurnFailureDoesNotRetryAfterThreadStart(void) {
    JVOFakeCodexProcess *process = [[JVOFakeCodexProcess alloc] init];
    NSUInteger factoryCount = 0;
    JVOJobStore *store = JVONewStore(10, NULL);
    JVOCodexBroker *broker = JVONewBroker(process, store, &factoryCount);
    JVOEventCollector *collector = [[JVOEventCollector alloc] init];
    JVOStart(broker, JVONewRequest(@"fail"), collector);

    [process emitStandardOutput:
        @"{\"type\":\"thread.started\",\"thread_id\":\"thread-fail\"}\n"
         "{\"type\":\"turn.failed\",\"error\":{\"message\":\"bad turn\"}}\n"];
    JVOJobEvent *terminalEvent = [collector waitForTerminalEvent];
    [process terminateWithStatus:1];
    usleep(50000);
    JVOAssert(terminalEvent.state == JVOJobStateFailed, @"turn.failed must fail the job.");
    JVOAssert([terminalEvent.message isEqualToString:@"bad turn"], @"Nested turn failure message must propagate.");
    JVOAssert(factoryCount == 1 && process.launchCount == 1, @"Broker must not retry after thread.started.");
}

static void JVOTestErrorEventAndCancellation(void) {
    JVOFakeCodexProcess *errorProcess = [[JVOFakeCodexProcess alloc] init];
    NSUInteger errorFactoryCount = 0;
    JVOJobStore *store = JVONewStore(10, NULL);
    JVOCodexBroker *errorBroker = JVONewBroker(errorProcess, store, &errorFactoryCount);
    JVOEventCollector *errorCollector = [[JVOEventCollector alloc] init];
    JVOStart(errorBroker, JVONewRequest(@"error"), errorCollector);
    [errorProcess emitStandardOutput:@"{\"type\":\"error\",\"message\":\"network lost\"}\n"];
    JVOJobEvent *errorEvent = [errorCollector waitForTerminalEvent];
    JVOAssert(errorEvent.state == JVOJobStateFailed, @"error JSONL event must fail the job.");
    JVOAssert([errorEvent.message isEqualToString:@"network lost"], @"Top-level error message must propagate.");

    JVOFakeCodexProcess *cancelProcess = [[JVOFakeCodexProcess alloc] init];
    NSUInteger cancelFactoryCount = 0;
    JVOCodexBroker *cancelBroker = JVONewBroker(cancelProcess, store, &cancelFactoryCount);
    JVOEventCollector *cancelCollector = [[JVOEventCollector alloc] init];
    NSUUID *jobID = JVOStart(cancelBroker, JVONewRequest(@"cancel"), cancelCollector);
    [cancelBroker cancelJob:jobID];
    JVOJobEvent *cancelEvent = [cancelCollector waitForTerminalEvent];
    [cancelProcess emitStandardOutput:@"{\"type\":\"turn.completed\"}\n"];
    [cancelProcess terminateWithStatus:0];
    usleep(100000);
    JVOAssert(cancelEvent.state == JVOJobStateCancelled, @"Cancellation must emit cancelled state.");
    JVOAssert(cancelProcess.cancellationCount == 1, @"Cancellation must target the process group boundary once.");
    NSUInteger terminalCount = 0;
    for (JVOJobEvent *event in cancelCollector.snapshot) {
        if (JVOIsTerminalState(event.state)) {
            terminalCount++;
        }
    }
    JVOAssert(terminalCount == 1, @"Cancellation must suppress later completion.");
}

static void JVOTestBoundedStderrAndMetadataPersistence(void) {
    NSURL *fileURL;
    JVOJobStore *store = JVONewStore(2, &fileURL);
    JVOFakeCodexProcess *process = [[JVOFakeCodexProcess alloc] init];
    NSUInteger factoryCount = 0;
    JVOCodexBroker *broker = JVONewBroker(process, store, &factoryCount);
    JVOEventCollector *collector = [[JVOEventCollector alloc] init];
    JVOStart(broker, JVONewRequest(@"password=SUPERSECRET"), collector);

    NSMutableData *stderrData = [NSMutableData dataWithLength:70 * 1024];
    memset(stderrData.mutableBytes, 'x', stderrData.length);
    [process emitStandardErrorData:stderrData];
    [process terminateWithStatus:7];
    JVOJobEvent *terminalEvent = [collector waitForTerminalEvent];
    JVOAssert(terminalEvent.state == JVOJobStateFailed, @"Nonzero exit must fail an unterminated job.");
    JVOAssert(terminalEvent.message.length <= 64 * 1024, @"Captured stderr must remain bounded.");

    NSData *persistedData = [NSData dataWithContentsOfURL:fileURL];
    NSString *persisted = [[NSString alloc] initWithData:persistedData encoding:NSUTF8StringEncoding];
    JVOAssert(![persisted containsString:@"SUPERSECRET"], @"Persisted metadata must exclude command credentials.");
    JVOAssert(![persisted containsString:@"password"], @"Persisted metadata must exclude prompt text.");
    NSDictionary<NSFileAttributeKey, id> *fileAttributes =
        [NSFileManager.defaultManager attributesOfItemAtPath:fileURL.path error:nil];
    NSDictionary<NSFileAttributeKey, id> *directoryAttributes =
        [NSFileManager.defaultManager attributesOfItemAtPath:fileURL.URLByDeletingLastPathComponent.path
                                                       error:nil];
    JVOAssert([fileAttributes[NSFilePosixPermissions] unsignedShortValue] == 0600,
              @"Persisted job metadata must be mode 0600.");
    JVOAssert([directoryAttributes[NSFilePosixPermissions] unsignedShortValue] == 0700,
              @"The job metadata directory must be mode 0700.");

    NSDate *now = [NSDate date];
    [store recordJobID:NSUUID.UUID state:JVOJobStateCompleted threadID:@"two" timestamp:now];
    [store recordJobID:NSUUID.UUID state:JVOJobStateCompleted threadID:@"three" timestamp:now];
    JVOAssert(store.recentJobs.count == 2, @"Job metadata history must obey maximumJobs.");
    NSSet<NSString *> *allowedKeys = [NSSet setWithArray:@[@"jobID", @"state", @"createdAt", @"updatedAt", @"threadID"]];
    for (NSDictionary<NSString *, id> *record in store.recentJobs) {
        NSSet<NSString *> *keys = [NSSet setWithArray:record.allKeys];
        JVOAssert([keys isSubsetOfSet:allowedKeys], @"Store must persist metadata fields only.");
    }
}

int main(void) {
    @autoreleasepool {
        JVOTestInvocationAndPromptEnvelope();
        JVOTestIncrementalSuccessAndOnceOnlyCompletion();
        JVOTestTurnFailureDoesNotRetryAfterThreadStart();
        JVOTestErrorEventAndCancellation();
        JVOTestBoundedStderrAndMetadataPersistence();
    }
    if (JVOFailureCount == 0) {
        fprintf(stdout, "CodexTests: PASS\n");
    }
    return JVOFailureCount == 0 ? 0 : 1;
}
