#import "JVOCodexBroker.h"

#import "JVOJobStore.h"

#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

static NSString *const JVOCodexBrokerErrorDomain = @"org.openjarvis.JarvisVoice.CodexBroker";
static const NSUInteger JVOMaximumJSONLineBytes = 1024 * 1024;
static const NSUInteger JVOMaximumMessageCharacters = 64 * 1024;
static const NSUInteger JVOMaximumStandardErrorBytes = 64 * 1024;

static NSError *JVOMakeError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:JVOCodexBrokerErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static NSError *JVOPosixError(int code, NSString *operation) {
    NSString *description = [NSString stringWithFormat:@"%@ failed: %s", operation, strerror(code)];
    return JVOMakeError(code, description);
}

static NSString *JVOBoundedString(NSString *value, NSUInteger maximumLength) {
    if (value.length <= maximumLength) {
        return value;
    }
    return [value substringToIndex:maximumLength];
}

static NSURL *JVOResolveCodexExecutableURL(void) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSString *configuredPath = [NSUserDefaults.standardUserDefaults stringForKey:@"JVOCodexExecutablePath"];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (configuredPath.length > 0) {
        [candidates addObject:configuredPath.stringByExpandingTildeInPath];
    }
    NSString *environmentPath = NSProcessInfo.processInfo.environment[@"CODEX_EXECUTABLE"];
    if (environmentPath.length > 0) {
        [candidates addObject:environmentPath.stringByExpandingTildeInPath];
    }
    NSString *homeDirectory = NSHomeDirectory();
    [candidates addObjectsFromArray:@[
        [homeDirectory stringByAppendingPathComponent:@".local/bin/codex"],
        [homeDirectory stringByAppendingPathComponent:@".codex/bin/codex"],
        @"/opt/homebrew/bin/codex",
        @"/usr/local/bin/codex",
    ]];
    for (NSString *candidate in candidates) {
        NSString *path = candidate.stringByStandardizingPath;
        if ([fileManager isExecutableFileAtPath:path]) {
            return [NSURL fileURLWithPath:path isDirectory:NO];
        }
    }
    return nil;
}


@interface JVOSpawnedCodexProcess : NSObject <JVOCodexProcess>
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardOutputHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessDataHandler standardErrorHandler;
@property(nonatomic, copy, nullable) JVOCodexProcessTerminationHandler terminationHandler;
@property(nonatomic, strong) NSFileHandle *standardOutputHandle;
@property(nonatomic, strong) NSFileHandle *standardErrorHandle;
@property(nonatomic, strong) dispatch_queue_t callbackQueue;
@property(nonatomic) pid_t processIdentifier;
@property(nonatomic) BOOL standardOutputEnded;
@property(nonatomic) BOOL standardErrorEnded;
@property(nonatomic) BOOL waitEnded;
@property(nonatomic) BOOL terminationDelivered;
@property(nonatomic) int terminationStatus;
@end

@implementation JVOSpawnedCodexProcess

- (instancetype)init {
    self = [super init];
    if (self) {
        _callbackQueue = dispatch_queue_create("org.openjarvis.JarvisVoice.codex-process", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)launchExecutableURL:(NSURL *)executableURL
                  arguments:(NSArray<NSString *> *)arguments
        workingDirectoryURL:(NSURL *)workingDirectoryURL
          standardInputData:(NSData *)standardInputData
                      error:(NSError **)error {
    if (self.processIdentifier != 0) {
        if (error != NULL) {
            *error = JVOMakeError(EALREADY, @"Process instances may only be launched once.");
        }
        return NO;
    }

    int standardInputPipe[2] = {-1, -1};
    int standardOutputPipe[2] = {-1, -1};
    int standardErrorPipe[2] = {-1, -1};
    int result = pipe(standardInputPipe);
    if (result == 0) {
        result = pipe(standardOutputPipe);
    }
    if (result == 0) {
        result = pipe(standardErrorPipe);
    }
    if (result != 0) {
        int savedErrno = errno;
        [self closePipe:standardInputPipe];
        [self closePipe:standardOutputPipe];
        [self closePipe:standardErrorPipe];
        if (error != NULL) {
            *error = JVOPosixError(savedErrno, @"pipe");
        }
        return NO;
    }

    posix_spawn_file_actions_t fileActions;
    posix_spawnattr_t attributes;
    int setupError = posix_spawn_file_actions_init(&fileActions);
    BOOL fileActionsInitialized = setupError == 0;
    if (setupError == 0) {
        setupError = posix_spawnattr_init(&attributes);
    }
    BOOL attributesInitialized = setupError == 0;
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_adddup2(&fileActions, standardInputPipe[0], STDIN_FILENO);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_adddup2(&fileActions, standardOutputPipe[1], STDOUT_FILENO);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_adddup2(&fileActions, standardErrorPipe[1], STDERR_FILENO);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardInputPipe[0]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardOutputPipe[1]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardErrorPipe[1]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardInputPipe[1]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardOutputPipe[0]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addclose(&fileActions, standardErrorPipe[0]);
    }
    if (setupError == 0) {
        setupError = posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectoryURL.path.fileSystemRepresentation);
    }
    if (setupError == 0) {
        setupError = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP);
    }
    if (setupError == 0) {
        setupError = posix_spawnattr_setpgroup(&attributes, 0);
    }

    NSUInteger argumentCount = arguments.count + 1;
    char **argv = calloc(argumentCount + 1, sizeof(char *));
    if (argv == NULL && setupError == 0) {
        setupError = ENOMEM;
    }
    if (setupError == 0) {
        argv[0] = strdup(executableURL.path.fileSystemRepresentation);
        if (argv[0] == NULL) {
            setupError = ENOMEM;
        }
    }
    for (NSUInteger index = 0; setupError == 0 && index < arguments.count; index++) {
        argv[index + 1] = strdup(arguments[index].UTF8String);
        if (argv[index + 1] == NULL) {
            setupError = ENOMEM;
        }
    }

    pid_t childPID = 0;
    if (setupError == 0) {
        setupError = posix_spawn(&childPID,
                                 executableURL.path.fileSystemRepresentation,
                                 &fileActions,
                                 &attributes,
                                 argv,
                                 environ);
    }

    if (attributesInitialized) {
        posix_spawnattr_destroy(&attributes);
    }
    if (fileActionsInitialized) {
        posix_spawn_file_actions_destroy(&fileActions);
    }
    if (argv != NULL) {
        for (NSUInteger index = 0; index < argumentCount; index++) {
            free(argv[index]);
        }
        free(argv);
    }

    close(standardInputPipe[0]);
    close(standardOutputPipe[1]);
    close(standardErrorPipe[1]);
    standardInputPipe[0] = -1;
    standardOutputPipe[1] = -1;
    standardErrorPipe[1] = -1;

    if (setupError != 0) {
        [self closePipe:standardInputPipe];
        [self closePipe:standardOutputPipe];
        [self closePipe:standardErrorPipe];
        if (error != NULL) {
            *error = JVOPosixError(setupError, @"posix_spawn");
        }
        return NO;
    }

    self.processIdentifier = childPID;
    fcntl(standardInputPipe[1], F_SETNOSIGPIPE, 1);
    NSFileHandle *standardInputHandle = [[NSFileHandle alloc] initWithFileDescriptor:standardInputPipe[1]
                                                                      closeOnDealloc:YES];
    standardInputPipe[1] = -1;
    self.standardOutputHandle = [[NSFileHandle alloc] initWithFileDescriptor:standardOutputPipe[0]
                                                               closeOnDealloc:YES];
    standardOutputPipe[0] = -1;
    self.standardErrorHandle = [[NSFileHandle alloc] initWithFileDescriptor:standardErrorPipe[0]
                                                              closeOnDealloc:YES];
    standardErrorPipe[0] = -1;

    [self beginReadingHandle:self.standardOutputHandle standardOutput:YES];
    [self beginReadingHandle:self.standardErrorHandle standardOutput:NO];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @try {
            [standardInputHandle writeData:standardInputData];
        } @catch (__unused NSException *exception) {
        }
        [standardInputHandle closeFile];
    });

    dispatch_queue_t callbackQueue = self.callbackQueue;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int waitStatus = 0;
        pid_t waitResult;
        do {
            waitResult = waitpid(childPID, &waitStatus, 0);
        } while (waitResult < 0 && errno == EINTR);

        int status = waitResult < 0 ? 255 :
            (WIFEXITED(waitStatus) ? WEXITSTATUS(waitStatus) : 128 + WTERMSIG(waitStatus));
        dispatch_async(callbackQueue, ^{
            JVOSpawnedCodexProcess *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            strongSelf.waitEnded = YES;
            strongSelf.terminationStatus = status;
            [strongSelf deliverTerminationIfReady];
        });
    });
    return YES;
}

- (void)beginReadingHandle:(NSFileHandle *)handle standardOutput:(BOOL)standardOutput {
    __weak typeof(self) weakSelf = self;
    __weak NSFileHandle *weakHandle = handle;
    dispatch_queue_t callbackQueue = self.callbackQueue;
    handle.readabilityHandler = ^(NSFileHandle *readableHandle) {
        NSData *data = readableHandle.availableData;
        dispatch_async(callbackQueue, ^{
            JVOSpawnedCodexProcess *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            if (data.length > 0) {
                JVOCodexProcessDataHandler handler = standardOutput
                    ? strongSelf.standardOutputHandler
                    : strongSelf.standardErrorHandler;
                if (handler != nil) {
                    handler(data);
                }
                return;
            }

            weakHandle.readabilityHandler = nil;
            JVOCodexProcessDataHandler handler = standardOutput
                ? strongSelf.standardOutputHandler
                : strongSelf.standardErrorHandler;
            if (handler != nil) {
                handler(nil);
            }
            if (standardOutput) {
                strongSelf.standardOutputEnded = YES;
            } else {
                strongSelf.standardErrorEnded = YES;
            }
            [strongSelf deliverTerminationIfReady];
        });
    };
}

- (void)deliverTerminationIfReady {
    if (self.terminationDelivered || !self.waitEnded ||
        !self.standardOutputEnded || !self.standardErrorEnded) {
        return;
    }
    self.terminationDelivered = YES;
    JVOCodexProcessTerminationHandler handler = self.terminationHandler;
    if (handler != nil) {
        handler(self.terminationStatus);
    }
    self.standardOutputHandle = nil;
    self.standardErrorHandle = nil;
}

- (void)cancelProcessGroup {
    pid_t processIdentifier = self.processIdentifier;
    if (processIdentifier <= 0) {
        return;
    }

    dispatch_queue_t callbackQueue = self.callbackQueue;
    __weak typeof(self) weakSelf = self;
    dispatch_async(callbackQueue, ^{
        JVOSpawnedCodexProcess *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.waitEnded ||
            strongSelf.processIdentifier != processIdentifier) {
            return;
        }
        kill(-processIdentifier, SIGTERM);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            dispatch_async(callbackQueue, ^{
                JVOSpawnedCodexProcess *currentSelf = weakSelf;
                if (currentSelf != nil && !currentSelf.waitEnded &&
                    currentSelf.processIdentifier == processIdentifier) {
                    kill(-processIdentifier, SIGKILL);
                }
            });
        });
    });
}

- (void)closePipe:(int [2])pipeDescriptors {
    for (NSUInteger index = 0; index < 2; index++) {
        if (pipeDescriptors[index] >= 0) {
            close(pipeDescriptors[index]);
            pipeDescriptors[index] = -1;
        }
    }
}

@end

@interface JVOCodexJobContext : NSObject
@property(nonatomic, strong) NSUUID *jobID;
@property(nonatomic, strong) id<JVOCodexProcess> process;
@property(nonatomic, copy) JVOJobEventHandler eventHandler;
@property(nonatomic, strong) NSMutableData *standardOutputBuffer;
@property(nonatomic, strong) NSMutableData *standardErrorBuffer;
@property(nonatomic, copy, nullable) NSString *threadID;
@property(nonatomic, copy, nullable) NSString *lastAgentMessage;
@property(nonatomic) BOOL threadStarted;
@property(nonatomic) BOOL terminal;
@end

@implementation JVOCodexJobContext
@end

@interface JVOCodexBroker ()
@property(nonatomic, strong) JVOJobStore *jobStore;
@property(nonatomic, copy) JVOCodexProcessFactory processFactory;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVOCodexJobContext *> *jobs;
@property(nonatomic, strong, nullable) NSURL *codexExecutableURL;
@property(nonatomic, copy) NSArray<NSString *> *codexArgumentPrefix;
@end

@implementation JVOCodexBroker

- (instancetype)init {
    self = [self initWithJobStore:JVOJobStore.defaultStore processFactory:^id<JVOCodexProcess>{
        return [[JVOSpawnedCodexProcess alloc] init];
    }];
    if (self) {
        _codexExecutableURL = JVOResolveCodexExecutableURL();
        _codexArgumentPrefix = @[];
    }
    return self;
}

- (instancetype)initWithJobStore:(JVOJobStore *)jobStore
                  processFactory:(JVOCodexProcessFactory)processFactory {
    self = [super init];
    if (self) {
        _jobStore = jobStore;
        _processFactory = [processFactory copy];
        _queue = dispatch_queue_create("org.openjarvis.JarvisVoice.codex-broker", DISPATCH_QUEUE_SERIAL);
        _eventQueue = dispatch_queue_create("org.openjarvis.JarvisVoice.codex-events", DISPATCH_QUEUE_SERIAL);
        _jobs = [NSMutableDictionary dictionary];
        _codexExecutableURL = [NSURL fileURLWithPath:@"/usr/bin/env" isDirectory:NO];
        _codexArgumentPrefix = @[@"codex"];
    }
    return self;
}

- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    NSError *validationError;
    NSURL *workingDirectoryURL = [self workingDirectoryURLForRequest:request error:&validationError];
    if (workingDirectoryURL == nil) {
        if (error != NULL) {
            *error = validationError;
        }
        return nil;
    }
    if (request.command.length == 0 || request.model.length == 0 || request.reasoningEffort.length == 0) {
        if (error != NULL) {
            *error = JVOMakeError(EINVAL, @"Command, model, and reasoning effort are required.");
        }
        return nil;
    }
    if (self.codexExecutableURL == nil) {
        if (error != NULL) {
            *error = JVOMakeError(ENOENT,
                                  @"Codex executable not found. Set JVOCodexExecutablePath in user defaults.");
        }
        return nil;
    }

    NSUUID *jobID = [NSUUID UUID];
    id<JVOCodexProcess> process = self.processFactory();
    if (process == nil) {
        if (error != NULL) {
            *error = JVOMakeError(EINVAL, @"The Codex process factory returned no process.");
        }
        return nil;
    }

    JVOCodexJobContext *context = [[JVOCodexJobContext alloc] init];
    context.jobID = jobID;
    context.process = process;
    context.eventHandler = eventHandler;
    context.standardOutputBuffer = [NSMutableData data];
    context.standardErrorBuffer = [NSMutableData data];

    NSMutableArray<NSString *> *arguments = [self.codexArgumentPrefix mutableCopy];
    [arguments addObjectsFromArray:@[
        @"-a", @"never",
        @"-s", @"workspace-write",
        @"-m", request.model,
        @"-c", [NSString stringWithFormat:@"model_reasoning_effort=%@",
                  [self TOMLQuotedString:request.reasoningEffort]],
        @"exec", @"--json", @"--skip-git-repo-check",
        @"-C", workingDirectoryURL.path,
        @"-",
    ]];
    NSData *promptData = [[self promptEnvelopeForCommand:request.command] dataUsingEncoding:NSUTF8StringEncoding];

    dispatch_queue_t brokerQueue = self.queue;
    __weak typeof(self) weakSelf = self;
    process.standardOutputHandler = ^(NSData *data) {
        dispatch_async(brokerQueue, ^{
            [weakSelf consumeStandardOutputData:data forJobID:jobID];
        });
    };
    process.standardErrorHandler = ^(NSData *data) {
        dispatch_async(brokerQueue, ^{
            [weakSelf consumeStandardErrorData:data forJobID:jobID];
        });
    };
    process.terminationHandler = ^(int terminationStatus) {
        dispatch_async(brokerQueue, ^{
            [weakSelf processDidTerminateForJobID:jobID status:terminationStatus];
        });
    };

    __block NSError *launchError;
    dispatch_sync(self.queue, ^{
        self.jobs[jobID] = context;
        BOOL launched = [process launchExecutableURL:self.codexExecutableURL
                                          arguments:arguments
                                workingDirectoryURL:workingDirectoryURL
                                  standardInputData:promptData
                                              error:&launchError];
        if (!launched) {
            [self.jobs removeObjectForKey:jobID];
            process.standardOutputHandler = nil;
            process.standardErrorHandler = nil;
            process.terminationHandler = nil;
            return;
        }
        [self emitState:JVOJobStateStarting message:nil forContext:context terminal:NO];
    });

    if (launchError != nil) {
        if (error != NULL) {
            *error = launchError;
        }
        return nil;
    }
    return jobID;
}

- (void)cancelJob:(NSUUID *)jobID {
    __block id<JVOCodexProcess> process;
    dispatch_sync(self.queue, ^{
        JVOCodexJobContext *context = self.jobs[jobID];
        if (context == nil || context.terminal) {
            return;
        }
        process = context.process;
        [self emitState:JVOJobStateCancelled message:nil forContext:context terminal:YES];
    });
    [process cancelProcessGroup];
}

- (NSURL *)workingDirectoryURLForRequest:(JVOCommandRequest *)request error:(NSError **)error {
    NSString *path = request.workingDirectory.stringByExpandingTildeInPath;
    if (!path.isAbsolutePath) {
        path = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:path];
    }
    path = path.stringByStandardizingPath;
    NSURL *URL = [NSURL fileURLWithPath:path isDirectory:YES];
    NSNumber *isDirectory;
    NSError *resourceError;
    BOOL reachable = [URL getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:&resourceError];
    if (!reachable || !isDirectory.boolValue) {
        if (error != NULL) {
            NSString *description = resourceError.localizedDescription ?: @"Working directory does not exist.";
            *error = JVOMakeError(ENOENT, description);
        }
        return nil;
    }
    return URL;
}

- (NSString *)TOMLQuotedString:(NSString *)value {
    NSString *escaped = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\t" withString:@"\\t"];
    return [NSString stringWithFormat:@"\"%@\"", escaped];
}

- (NSString *)promptEnvelopeForCommand:(NSString *)command {
    return [NSString stringWithFormat:
        @"Execute the exact user command below autonomously.\n"
         "Do not ask for clarification; make the safest reasonable choice and finish the task.\n"
         "Do not paraphrase, expand, or replace the user's command.\n"
         "Work only inside the provided Jarvis workspace.\n"
         "Refuse desktop UI, application, account, credential, system-setting, installation, "
         "or out-of-workspace filesystem actions.\n"
         "\nExact user command:\n%@", command];
}

- (void)consumeStandardOutputData:(NSData *)data forJobID:(NSUUID *)jobID {
    JVOCodexJobContext *context = self.jobs[jobID];
    if (context == nil || context.terminal) {
        return;
    }
    if (data != nil) {
        if (context.standardOutputBuffer.length + data.length > JVOMaximumJSONLineBytes) {
            [self emitState:JVOJobStateFailed
                    message:@"Codex emitted an oversized JSONL record."
                 forContext:context
                   terminal:YES];
            return;
        }
        [context.standardOutputBuffer appendData:data];
    }

    const uint8_t newline = '\n';
    NSData *delimiter = [NSData dataWithBytes:&newline length:1];
    while (!context.terminal) {
        NSRange range = [context.standardOutputBuffer rangeOfData:delimiter
                                                          options:0
                                                            range:NSMakeRange(0, context.standardOutputBuffer.length)];
        if (range.location == NSNotFound) {
            break;
        }
        NSData *line = [context.standardOutputBuffer subdataWithRange:NSMakeRange(0, range.location)];
        [context.standardOutputBuffer replaceBytesInRange:NSMakeRange(0, NSMaxRange(range))
                                                withBytes:NULL
                                                   length:0];
        [self consumeJSONLine:line forContext:context];
    }

    if (data == nil && !context.terminal && context.standardOutputBuffer.length > 0) {
        NSData *line = [context.standardOutputBuffer copy];
        [context.standardOutputBuffer setLength:0];
        [self consumeJSONLine:line forContext:context];
    }
}

- (void)consumeStandardErrorData:(NSData *)data forJobID:(NSUUID *)jobID {
    JVOCodexJobContext *context = self.jobs[jobID];
    if (context == nil || context.terminal || data.length == 0) {
        return;
    }

    if (data.length >= JVOMaximumStandardErrorBytes) {
        NSData *tail = [data subdataWithRange:NSMakeRange(data.length - JVOMaximumStandardErrorBytes,
                                                          JVOMaximumStandardErrorBytes)];
        [context.standardErrorBuffer setData:tail];
        return;
    }
    NSUInteger overflow = context.standardErrorBuffer.length + data.length > JVOMaximumStandardErrorBytes
        ? context.standardErrorBuffer.length + data.length - JVOMaximumStandardErrorBytes
        : 0;
    if (overflow > 0) {
        [context.standardErrorBuffer replaceBytesInRange:NSMakeRange(0, overflow) withBytes:NULL length:0];
    }
    [context.standardErrorBuffer appendData:data];
}

- (void)consumeJSONLine:(NSData *)line forContext:(JVOCodexJobContext *)context {
    if (line.length == 0) {
        return;
    }
    if (((const uint8_t *)line.bytes)[line.length - 1] == '\r') {
        line = [line subdataWithRange:NSMakeRange(0, line.length - 1)];
    }
    NSError *JSONError;
    id object = [NSJSONSerialization JSONObjectWithData:line options:0 error:&JSONError];
    if (![object isKindOfClass:NSDictionary.class]) {
        NSString *message = JSONError.localizedDescription ?: @"Codex emitted an invalid JSONL record.";
        [self emitState:JVOJobStateFailed message:message forContext:context terminal:YES];
        return;
    }

    NSDictionary *event = object;
    NSString *type = [event[@"type"] isKindOfClass:NSString.class] ? event[@"type"] : nil;
    if ([type isEqualToString:@"thread.started"]) {
        NSString *threadID = [event[@"thread_id"] isKindOfClass:NSString.class] ? event[@"thread_id"] : nil;
        context.threadStarted = YES;
        context.threadID = threadID.length > 0 ? JVOBoundedString(threadID, 256) : nil;
        [self emitState:JVOJobStateStarting message:nil forContext:context terminal:NO];
        return;
    }
    if ([type isEqualToString:@"turn.started"]) {
        [self emitState:JVOJobStateRunning message:nil forContext:context terminal:NO];
        return;
    }
    if ([type isEqualToString:@"item.completed"]) {
        NSDictionary *item = [event[@"item"] isKindOfClass:NSDictionary.class] ? event[@"item"] : nil;
        NSString *itemType = [item[@"type"] isKindOfClass:NSString.class] ? item[@"type"] : nil;
        NSString *text = [item[@"text"] isKindOfClass:NSString.class] ? item[@"text"] : nil;
        if ([itemType isEqualToString:@"agent_message"] && text.length > 0) {
            context.lastAgentMessage = JVOBoundedString(text, JVOMaximumMessageCharacters);
            [self emitState:JVOJobStateRunning
                    message:context.lastAgentMessage
                 forContext:context
                   terminal:NO];
        }
        return;
    }
    if ([type isEqualToString:@"turn.completed"]) {
        [self emitState:JVOJobStateCompleted
                message:context.lastAgentMessage
             forContext:context
               terminal:YES];
        return;
    }
    if ([type isEqualToString:@"turn.failed"] || [type isEqualToString:@"error"]) {
        NSString *message = [self errorMessageFromEvent:event] ?: @"Codex reported an error.";
        [self emitState:JVOJobStateFailed
                message:JVOBoundedString(message, JVOMaximumMessageCharacters)
             forContext:context
               terminal:YES];
    }
}

- (NSString *)errorMessageFromEvent:(NSDictionary *)event {
    if ([event[@"message"] isKindOfClass:NSString.class]) {
        return event[@"message"];
    }
    id error = event[@"error"];
    if ([error isKindOfClass:NSString.class]) {
        return error;
    }
    if ([error isKindOfClass:NSDictionary.class] && [error[@"message"] isKindOfClass:NSString.class]) {
        return error[@"message"];
    }
    return nil;
}

- (void)processDidTerminateForJobID:(NSUUID *)jobID status:(int)status {
    JVOCodexJobContext *context = self.jobs[jobID];
    if (context == nil || context.terminal) {
        return;
    }

    NSString *standardError = [[NSString alloc] initWithData:context.standardErrorBuffer
                                                    encoding:NSUTF8StringEncoding];
    standardError = [standardError stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *message;
    if (standardError.length > 0) {
        message = JVOBoundedString(standardError, JVOMaximumMessageCharacters);
    } else if (status == 0) {
        message = @"Codex exited without a turn.completed event.";
    } else {
        message = [NSString stringWithFormat:@"Codex exited with status %d.", status];
    }
    [self emitState:JVOJobStateFailed message:message forContext:context terminal:YES];
}

- (void)emitState:(JVOJobState)state
          message:(NSString *)message
       forContext:(JVOCodexJobContext *)context
         terminal:(BOOL)terminal {
    if (context.terminal) {
        return;
    }
    if (terminal) {
        context.terminal = YES;
    }

    NSDate *timestamp = [NSDate date];
    [self.jobStore recordJobID:context.jobID
                         state:state
                      threadID:context.threadID
                     timestamp:timestamp];
    JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:state
                                                  threadID:context.threadID
                                                   message:message
                                                 timestamp:timestamp];
    JVOJobEventHandler handler = context.eventHandler;
    NSUUID *jobID = context.jobID;
    dispatch_async(self.eventQueue, ^{
        handler(jobID, event);
    });

    if (terminal) {
        [self.jobs removeObjectForKey:context.jobID];
    }
}

@end
