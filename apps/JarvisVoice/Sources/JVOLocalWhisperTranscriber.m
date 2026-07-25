#import "JVOLocalWhisperTranscriber.h"

#import <AVFoundation/AVFoundation.h>
#import <arpa/inet.h>
#import <errno.h>
#import <netinet/in.h>
#import <libproc.h>
#import <os/log.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <unistd.h>

NSErrorDomain const JVOLocalWhisperErrorDomain = @"com.andrej.jarvisvoice.LocalWhisper";

static NSString *const JVOWhisperExecutableDefaultsKey = @"JVOLocalWhisperExecutablePath";
static NSString *const JVOWhisperModelDefaultsKey = @"JVOLocalWhisperModelPath";
static const NSTimeInterval JVODefaultPreRollSeconds = 6.0;
static const NSTimeInterval JVOWhisperStartupTimeoutSeconds = 6.0;
static const NSTimeInterval JVOWhisperRequestTimeoutSeconds = 15.0;
static const NSTimeInterval JVOWhisperIdleTimeoutSeconds = 180.0;
static const NSUInteger JVOWhisperMaximumAudioBytes = 16 * 1024 * 1024;
static const NSUInteger JVOWhisperMaximumResponseBytes = 64 * 1024;

static os_log_t JVOLocalWhisperLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.andrej.jarvisvoice", "local-whisper");
    });
    return log;
}

static NSError *JVOLocalWhisperErrorMake(JVOLocalWhisperError code, NSString *description) {
    return [NSError errorWithDomain:JVOLocalWhisperErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static AVAudioPCMBuffer *JVOCopyWhisperPCMBuffer(AVAudioPCMBuffer *source) {
    AVAudioPCMBuffer *copy = [[AVAudioPCMBuffer alloc] initWithPCMFormat:source.format
                                                         frameCapacity:source.frameLength];
    if (copy == nil) {
        return nil;
    }
    copy.frameLength = source.frameLength;
    const AudioBufferList *sourceBuffers = source.audioBufferList;
    AudioBufferList *destinationBuffers = copy.mutableAudioBufferList;
    UInt32 count = MIN(sourceBuffers->mNumberBuffers, destinationBuffers->mNumberBuffers);
    for (UInt32 index = 0; index < count; index++) {
        UInt32 byteCount = MIN(sourceBuffers->mBuffers[index].mDataByteSize,
                               destinationBuffers->mBuffers[index].mDataByteSize);
        if (byteCount > 0) {
            memcpy(destinationBuffers->mBuffers[index].mData,
                   sourceBuffers->mBuffers[index].mData, byteCount);
            destinationBuffers->mBuffers[index].mDataByteSize = byteCount;
        }
    }
    return copy;
}

static NSString *JVOFirstExistingExecutable(NSArray<NSString *> *candidates) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    for (NSString *candidate in candidates) {
        if ([fileManager isExecutableFileAtPath:candidate]) {
            return candidate;
        }
    }
    return @"";
}

static NSString *JVOFirstExistingFile(NSArray<NSString *> *candidates) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    for (NSString *candidate in candidates) {
        BOOL isDirectory = NO;
        if ([fileManager fileExistsAtPath:candidate isDirectory:&isDirectory] && !isDirectory) {
            return candidate;
        }
    }
    return @"";
}

static uint16_t JVOAvailableLoopbackPort(void) {
    int socketDescriptor = socket(AF_INET, SOCK_STREAM, 0);
    if (socketDescriptor < 0) {
        return 0;
    }
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    if (bind(socketDescriptor, (const struct sockaddr *)&address, sizeof(address)) != 0) {
        close(socketDescriptor);
        return 0;
    }
    socklen_t length = sizeof(address);
    if (getsockname(socketDescriptor, (struct sockaddr *)&address, &length) != 0) {
        close(socketDescriptor);
        return 0;
    }
    uint16_t port = ntohs(address.sin_port);
    close(socketDescriptor);
    return port;
}

static BOOL JVOLoopbackPortAcceptsConnections(uint16_t port) {
    int socketDescriptor = socket(AF_INET, SOCK_STREAM, 0);
    if (socketDescriptor < 0) {
        return NO;
    }
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    BOOL connected = connect(socketDescriptor, (const struct sockaddr *)&address,
                             sizeof(address)) == 0;
    close(socketDescriptor);
    return connected;
}

static NSArray<NSString *> *JVOProcessArguments(pid_t processIdentifier) {
    int query[3] = {CTL_KERN, KERN_PROCARGS2, processIdentifier};
    size_t byteCount = 0;
    if (sysctl(query, 3, NULL, &byteCount, NULL, 0) != 0 || byteCount <= sizeof(int)) {
        return @[];
    }
    NSMutableData *storage = [NSMutableData dataWithLength:byteCount];
    if (sysctl(query, 3, storage.mutableBytes, &byteCount, NULL, 0) != 0 ||
        byteCount <= sizeof(int)) {
        return @[];
    }
    const char *cursor = (const char *)storage.bytes;
    const char *end = cursor + byteCount;
    int argumentCount = 0;
    memcpy(&argumentCount, cursor, sizeof(argumentCount));
    cursor += sizeof(argumentCount);
    while (cursor < end && *cursor != '\0') {
        cursor++;
    }
    while (cursor < end && *cursor == '\0') {
        cursor++;
    }
    NSMutableArray<NSString *> *arguments = [NSMutableArray array];
    for (int index = 0; index < argumentCount && cursor < end; index++) {
        size_t maximumLength = (size_t)(end - cursor);
        size_t length = strnlen(cursor, maximumLength);
        if (length == maximumLength) {
            break;
        }
        NSString *argument = [[NSString alloc] initWithBytes:cursor
                                                     length:length
                                                   encoding:NSUTF8StringEncoding];
        if (argument != nil) {
            [arguments addObject:argument];
        }
        cursor += length + 1;
    }
    return arguments;
}

static pid_t JVOJarvisOwnerPIDFromArguments(NSArray<NSString *> *arguments) {
    NSUInteger pathIndex = [arguments indexOfObject:@"--inference-path"];
    if (pathIndex == NSNotFound || pathIndex + 1 >= arguments.count) {
        return 0;
    }
    NSString *path = arguments[pathIndex + 1];
    NSString *prefix = @"/jarvisvoice-";
    if (![path hasPrefix:prefix]) {
        return 0;
    }
    NSString *suffix = [path substringFromIndex:prefix.length];
    NSScanner *scanner = [NSScanner scannerWithString:suffix];
    int owner = 0;
    if (![scanner scanInt:&owner] || owner <= 1 || ![scanner scanString:@"-" intoString:NULL]) {
        return 0;
    }
    return (pid_t)owner;
}

@interface JVOWhisperOperation : NSObject
@property(nonatomic, copy) JVOCommandAudioTranscriptionHandler completion;
@property(nonatomic, strong, nullable) NSURLSessionDataTask *dataTask;
@property(nonatomic) BOOL cancelled;
@property(nonatomic) BOOL completed;
@end

@implementation JVOWhisperOperation
@end

@interface JVOLocalWhisperTranscriber ()
@property(nonatomic, copy) NSString *executablePath;
@property(nonatomic, copy) NSString *modelPath;
@property(nonatomic) NSTimeInterval preRollSeconds;
@property(nonatomic) NSTimeInterval startupTimeout;
@property(nonatomic) NSTimeInterval requestTimeout;
@property(nonatomic) NSTimeInterval idleTimeout;
@property(nonatomic, strong) NSURL *temporaryDirectoryURL;
@property(nonatomic) NSTimeInterval retainedPreRollSeconds;
@property(nonatomic) BOOL recording;
@property(nonatomic) BOOL stopped;
@property(nonatomic) BOOL configurationAvailable;
@property(nonatomic, strong) NSMutableArray<AVAudioPCMBuffer *> *preRollBuffers;
@property(nonatomic, strong) NSMutableArray<AVAudioPCMBuffer *> *commandBuffers;
@property(nonatomic, strong) NSMutableSet<NSURLSessionDataTask *> *activeRequests;
@property(nonatomic, strong) NSMutableSet<JVOWhisperOperation *> *activeOperations;
@property(nonatomic, strong) dispatch_queue_t workQueue;
@property(nonatomic, strong) NSURLSession *URLSession;
@property(nonatomic, strong, nullable) NSTask *serverTask;
@property(nonatomic) uint16_t serverPort;
@property(nonatomic, copy) NSString *inferencePath;
@property(nonatomic) BOOL serverReady;
@property(nonatomic) NSUInteger serverUseGeneration;
@end

@implementation JVOLocalWhisperTranscriber

- (instancetype)init {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *configuredExecutable = [defaults stringForKey:JVOWhisperExecutableDefaultsKey];
    NSString *executablePath = configuredExecutable.length > 0
        ? configuredExecutable
        : JVOFirstExistingExecutable(@[@"/opt/homebrew/bin/whisper-server",
                                       @"/usr/local/bin/whisper-server"]);

    NSString *configuredModel = [defaults stringForKey:JVOWhisperModelDefaultsKey];
    NSString *modelsDirectory = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/ru.starmel.OpenSuperWhisper/whisper-models"];
    NSString *modelPath = configuredModel.length > 0
        ? configuredModel
        : JVOFirstExistingFile(@[
            [modelsDirectory stringByAppendingPathComponent:@"ggml-large-v3-turbo-q5_0.bin"],
            [modelsDirectory stringByAppendingPathComponent:@"ggml-large-v3-turbo.bin"],
        ]);
    return [self initWithExecutablePath:executablePath
                             modelPath:modelPath
                        preRollSeconds:JVODefaultPreRollSeconds];
}

- (instancetype)initWithExecutablePath:(NSString *)executablePath
                             modelPath:(NSString *)modelPath
                        preRollSeconds:(NSTimeInterval)preRollSeconds {
    NSURL *temporaryDirectoryURL = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"JarvisVoice"]
                                            isDirectory:YES];
    return [self initWithExecutablePath:executablePath
                              modelPath:modelPath
                         preRollSeconds:preRollSeconds
                         startupTimeout:JVOWhisperStartupTimeoutSeconds
                         requestTimeout:JVOWhisperRequestTimeoutSeconds
                            idleTimeout:JVOWhisperIdleTimeoutSeconds
                  temporaryDirectoryURL:temporaryDirectoryURL];
}

- (instancetype)initWithExecutablePath:(NSString *)executablePath
                             modelPath:(NSString *)modelPath
                        preRollSeconds:(NSTimeInterval)preRollSeconds
                        startupTimeout:(NSTimeInterval)startupTimeout
                        requestTimeout:(NSTimeInterval)requestTimeout
                           idleTimeout:(NSTimeInterval)idleTimeout
                 temporaryDirectoryURL:(NSURL *)temporaryDirectoryURL {
    NSParameterAssert(executablePath != nil);
    NSParameterAssert(modelPath != nil);
    NSParameterAssert(preRollSeconds >= 0.0);
    NSParameterAssert(startupTimeout > 0.0);
    NSParameterAssert(requestTimeout > 0.0);
    NSParameterAssert(idleTimeout >= 0.0);
    NSParameterAssert(temporaryDirectoryURL.isFileURL);
    self = [super init];
    if (self) {
        _executablePath = [executablePath copy];
        _modelPath = [modelPath copy];
        _preRollSeconds = preRollSeconds;
        _startupTimeout = startupTimeout;
        _requestTimeout = requestTimeout;
        _idleTimeout = idleTimeout;
        _temporaryDirectoryURL = [temporaryDirectoryURL copy];
        _preRollBuffers = [NSMutableArray array];
        _commandBuffers = [NSMutableArray array];
        _activeRequests = [NSMutableSet set];
        _activeOperations = [NSMutableSet set];
        _workQueue = dispatch_queue_create("com.andrej.jarvisvoice.local-whisper",
                                            DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = requestTimeout;
        configuration.timeoutIntervalForResource = requestTimeout;
        _URLSession = [NSURLSession sessionWithConfiguration:configuration];
        _configurationAvailable =
            [NSFileManager.defaultManager isExecutableFileAtPath:_executablePath] &&
            [NSFileManager.defaultManager fileExistsAtPath:_modelPath];
        [self cleanupStaleAudioFiles];
        [self cleanupOrphanedWhisperServers];
    }
    return self;
}

- (BOOL)isAvailable {
    return self.configurationAvailable;
}

- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer {
    if (!self.available || buffer.frameLength == 0) {
        return;
    }
    AVAudioPCMBuffer *copy = JVOCopyWhisperPCMBuffer(buffer);
    if (copy == nil) {
        return;
    }
    NSTimeInterval duration = copy.format.sampleRate > 0.0
        ? (NSTimeInterval)copy.frameLength / copy.format.sampleRate : 0.0;
    @synchronized (self) {
        if (self.stopped) {
            return;
        }
        [self.preRollBuffers addObject:copy];
        self.retainedPreRollSeconds += duration;
        while (self.retainedPreRollSeconds > self.preRollSeconds && self.preRollBuffers.count > 1) {
            AVAudioPCMBuffer *oldest = self.preRollBuffers.firstObject;
            NSTimeInterval oldestDuration = oldest.format.sampleRate > 0.0
                ? (NSTimeInterval)oldest.frameLength / oldest.format.sampleRate : 0.0;
            [self.preRollBuffers removeObjectAtIndex:0];
            self.retainedPreRollSeconds -= oldestDuration;
        }
        if (self.recording) {
            [self.commandBuffers addObject:copy];
        }
    }
}

- (void)beginCommand {
    if (!self.available) {
        return;
    }
    @synchronized (self) {
        if (self.stopped) {
            return;
        }
        self.commandBuffers = [self.preRollBuffers mutableCopy];
        self.recording = YES;
    }
    dispatch_async(self.workQueue, ^{
        NSError *error = nil;
        [self ensureServerReady:&error];
    });
}

- (void)finishCommandWithCompletion:(JVOCommandAudioTranscriptionHandler)completion {
    NSParameterAssert(completion != nil);
    JVOWhisperOperation *operation = [[JVOWhisperOperation alloc] init];
    operation.completion = completion;
    @synchronized (self) {
        [self.activeOperations addObject:operation];
    }
    if (!self.available) {
        [self completeOperation:operation
                     transcript:nil
                          error:JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorUnavailable,
                              @"Local Whisper is unavailable.")];
        return;
    }
    NSArray<AVAudioPCMBuffer *> *buffers = nil;
    @synchronized (self) {
        if (self.stopped) {
            operation.cancelled = YES;
        }
        buffers = [self.commandBuffers copy];
        [self.commandBuffers removeAllObjects];
        self.recording = NO;
    }
    if (operation.cancelled) {
        [self completeOperation:operation
                     transcript:nil
                          error:JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorCancelled,
                              @"Local Whisper was stopped.")];
        return;
    }
    if (buffers.count == 0) {
        [self completeOperation:operation
                     transcript:nil
                          error:JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorNoAudio,
                              @"No command audio was captured.")];
        return;
    }
    dispatch_async(self.workQueue, ^{
        [self transcribeBuffers:buffers operation:operation];
    });
}

- (void)cancelCommand {
    NSArray<NSURLSessionDataTask *> *requests = nil;
    NSArray<JVOWhisperOperation *> *operations = nil;
    NSTask *server = nil;
    @synchronized (self) {
        self.recording = NO;
        [self.preRollBuffers removeAllObjects];
        [self.commandBuffers removeAllObjects];
        self.retainedPreRollSeconds = 0.0;
        requests = self.activeRequests.allObjects;
        server = self.serverTask;
        self.serverReady = NO;
        self.serverTask = nil;
        self.serverUseGeneration += 1;
        operations = self.activeOperations.allObjects;
        for (JVOWhisperOperation *operation in operations) {
            operation.cancelled = YES;
        }
    }
    for (NSURLSessionDataTask *request in requests) {
        [request cancel];
    }
    if (server.isRunning) {
        [server terminate];
    }
    for (JVOWhisperOperation *operation in operations) {
        [self completeOperation:operation
                     transcript:nil
                          error:JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorCancelled,
                              @"Local Whisper was cancelled.")];
    }
}

- (void)stop {
    @synchronized (self) {
        self.stopped = YES;
    }
    [self cancelCommand];
    [self.URLSession invalidateAndCancel];
}

- (BOOL)operationIsActive:(JVOWhisperOperation *)operation {
    @synchronized (self) {
        return !operation.completed && !operation.cancelled && !self.stopped;
    }
}

- (void)completeOperation:(JVOWhisperOperation *)operation
               transcript:(nullable NSString *)transcript
                    error:(nullable NSError *)error {
    JVOCommandAudioTranscriptionHandler completion = nil;
    @synchronized (self) {
        if (operation.completed) {
            return;
        }
        if (operation.cancelled || self.stopped) {
            transcript = nil;
            error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorCancelled,
                                               @"Local Whisper was cancelled.");
        }
        operation.completed = YES;
        if (operation.dataTask != nil) {
            [self.activeRequests removeObject:operation.dataTask];
            operation.dataTask = nil;
        }
        [self.activeOperations removeObject:operation];
        completion = operation.completion;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(transcript, error);
    });
}

- (void)transcribeBuffers:(NSArray<AVAudioPCMBuffer *> *)buffers
                operation:(JVOWhisperOperation *)operation {
    if (![self operationIsActive:operation]) {
        [self completeOperation:operation transcript:nil error:nil];
        return;
    }
    NSError *serverError = nil;
    if (![self ensureServerReady:&serverError]) {
        [self completeOperation:operation transcript:nil error:serverError];
        return;
    }
    if (![self operationIsActive:operation]) {
        [self completeOperation:operation transcript:nil error:nil];
        return;
    }

    NSURL *audioURL = [self secureTemporaryAudioURLWithError:&serverError];
    if (audioURL == nil || ![self writeBuffers:buffers toURL:audioURL error:&serverError]) {
        if (audioURL != nil) {
            [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
        }
        [self completeOperation:operation
                     transcript:nil
                          error:serverError ?: JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorAudioWriteFailed,
                              @"Command audio could not be written.")];
        return;
    }
    [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions : @0600}
                                    ofItemAtPath:audioURL.path
                                           error:nil];
    NSData *audioData = [NSData dataWithContentsOfURL:audioURL
                                             options:NSDataReadingMappedIfSafe
                                               error:&serverError];
    [NSFileManager.defaultManager removeItemAtURL:audioURL error:nil];
    if (![self operationIsActive:operation]) {
        [self completeOperation:operation transcript:nil error:nil];
        return;
    }
    if (audioData.length == 0 || audioData.length > JVOWhisperMaximumAudioBytes) {
        [self completeOperation:operation
                     transcript:nil
                          error:JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorAudioWriteFailed,
                              @"Command audio exceeded the safe limit.")];
        return;
    }

    NSString *boundary = [NSString stringWithFormat:@"Jarvis-%@", NSUUID.UUID.UUIDString];
    NSMutableData *body = [NSMutableData data];
    [self appendString:[NSString stringWithFormat:
        @"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"command.wav\"\r\nContent-Type: audio/wav\r\n\r\n",
        boundary] toData:body];
    [body appendData:audioData];
    [self appendString:[NSString stringWithFormat:
        @"\r\n--%@\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n--%@--\r\n",
        boundary, boundary] toData:body];

    NSURL *URL = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%hu%@",
                                                            self.serverPort, self.inferencePath]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    [request setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary]
   forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = body;

    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *responseData = nil;
    __block NSError *requestError = nil;
    __block BOOL responseSettled = NO;
    __block NSURLSessionDataTask *dataTask = nil;
    dataTask = [self.URLSession dataTaskWithRequest:request
                                 completionHandler:^(NSData *data, NSURLResponse *response,
                                                     NSError *error) {
        NSHTTPURLResponse *HTTPResponse = (NSHTTPURLResponse *)response;
        @synchronized (operation) {
            if (!responseSettled) {
                responseSettled = YES;
                if (error != nil) {
                    requestError = error.code == NSURLErrorTimedOut
                        ? JVOLocalWhisperErrorMake(JVOLocalWhisperErrorTimedOut,
                                                   @"Local Whisper timed out.")
                        : JVOLocalWhisperErrorMake(
                              JVOLocalWhisperErrorTranscriptionFailed,
                              @"Local Whisper request failed.");
                } else if (![HTTPResponse isKindOfClass:NSHTTPURLResponse.class] ||
                           HTTPResponse.statusCode < 200 || HTTPResponse.statusCode >= 300) {
                    requestError = JVOLocalWhisperErrorMake(
                        JVOLocalWhisperErrorTranscriptionFailed,
                        @"Local Whisper returned an invalid response.");
                } else if (data.length > JVOWhisperMaximumResponseBytes) {
                    requestError = JVOLocalWhisperErrorMake(
                        JVOLocalWhisperErrorTranscriptionFailed,
                        @"Local Whisper returned too much data.");
                } else {
                    responseData = data;
                }
            }
        }
        @synchronized (self) {
            [self.activeRequests removeObject:dataTask];
            if (operation.dataTask == dataTask) {
                operation.dataTask = nil;
            }
        }
        dispatch_semaphore_signal(semaphore);
    }];
    BOOL shouldStart = NO;
    @synchronized (self) {
        if (!self.stopped && !operation.completed && !operation.cancelled) {
            operation.dataTask = dataTask;
            [self.activeRequests addObject:dataTask];
            shouldStart = YES;
        }
    }
    if (!shouldStart) {
        [dataTask cancel];
        [self completeOperation:operation transcript:nil error:nil];
        return;
    }
    [dataTask resume];
    long waitResult = dispatch_semaphore_wait(
        semaphore, dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(self.requestTimeout * NSEC_PER_SEC)));
    if (waitResult != 0) {
        [dataTask cancel];
        [self terminateServerAfterFailure];
        @synchronized (operation) {
            if (!responseSettled) {
                responseSettled = YES;
                requestError = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorTimedOut,
                                                         @"Local Whisper timed out.");
            }
        }
    }
    if (![self operationIsActive:operation]) {
        [self completeOperation:operation transcript:nil error:nil];
        return;
    }

    NSString *transcript = nil;
    if (requestError == nil && responseData.length > 0) {
        NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:responseData
                                                             options:0
                                                               error:&requestError];
        NSString *rawText = [JSON isKindOfClass:NSDictionary.class] ? JSON[@"text"] : nil;
        transcript = [self sanitizedTranscript:rawText ?: @""];
        if (transcript.length == 0) {
            requestError = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorTranscriptionFailed,
                                                      @"Local Whisper returned no speech.");
        }
    }
    [self scheduleIdleShutdown];
    os_log_info(JVOLocalWhisperLog(), "completed characters=%{public}lu error=%{public}ld",
                (unsigned long)transcript.length, (long)requestError.code);
    [self completeOperation:operation
                 transcript:requestError == nil ? transcript : nil
                      error:requestError];
}

- (BOOL)ensureServerReady:(NSError **)error {
    __block NSUInteger launchGeneration = 0;
    @synchronized (self) {
        if (self.stopped) {
            if (error != NULL) {
                *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorCancelled,
                                                   @"Local Whisper was stopped.");
            }
            return NO;
        }
        if (self.serverReady && self.serverTask.isRunning) {
            self.serverUseGeneration += 1;
            return YES;
        }
        launchGeneration = self.serverUseGeneration;
    }

    uint16_t port = JVOAvailableLoopbackPort();
    if (port == 0) {
        if (error != NULL) {
            *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorLaunchFailed,
                                               @"No local worker port was available.");
        }
        return NO;
    }
    NSString *path = [NSString stringWithFormat:@"/jarvisvoice-%d-%@",
                                                getpid(), NSUUID.UUID.UUIDString];
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:self.executablePath];
    task.arguments = @[@"-m", self.modelPath, @"--host", @"127.0.0.1", @"--port",
                       [NSString stringWithFormat:@"%hu", port], @"--inference-path", path,
                       @"-l", @"auto", @"-nt", @"-sns"];
    task.environment = [self whisperEnvironment];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;

    __weak typeof(self) weakSelf = self;
    task.terminationHandler = ^(NSTask *completedTask) {
        @synchronized (weakSelf) {
            if (weakSelf.serverTask == completedTask) {
                weakSelf.serverTask = nil;
                weakSelf.serverReady = NO;
            }
        }
    };
    NSError *launchError = nil;
    if (![task launchAndReturnError:&launchError]) {
        if (error != NULL) {
            *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorLaunchFailed,
                                               @"Local Whisper worker could not start.");
        }
        return NO;
    }
    BOOL launchCancelled = NO;
    @synchronized (self) {
        launchCancelled = self.stopped || self.serverUseGeneration != launchGeneration;
        if (!launchCancelled) {
            self.serverTask = task;
            self.serverPort = port;
            self.inferencePath = path;
            self.serverReady = NO;
            self.serverUseGeneration += 1;
        }
    }
    if (launchCancelled) {
        if (task.isRunning) {
            [task terminate];
        }
        if (error != NULL) {
            *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorCancelled,
                                               @"Local Whisper was cancelled.");
        }
        return NO;
    }

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:self.startupTimeout];
    while (task.isRunning && deadline.timeIntervalSinceNow > 0.0) {
        if (JVOLoopbackPortAcceptsConnections(port)) {
            @synchronized (self) {
                if (self.serverTask == task && !self.stopped) {
                    self.serverReady = YES;
                    os_log_info(JVOLocalWhisperLog(), "worker_ready");
                    return YES;
                }
            }
            break;
        }
        [NSThread sleepForTimeInterval:0.05];
    }
    if (task.isRunning) {
        [task terminate];
    }
    @synchronized (self) {
        if (self.serverTask == task) {
            self.serverTask = nil;
            self.serverReady = NO;
        }
    }
    if (error != NULL) {
        *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorLaunchFailed,
                                           @"Local Whisper worker did not become ready.");
    }
    return NO;
}

- (void)terminateServerAfterFailure {
    NSTask *server = nil;
    @synchronized (self) {
        server = self.serverTask;
        self.serverTask = nil;
        self.serverReady = NO;
        self.serverUseGeneration += 1;
    }
    if (server.isRunning) {
        [server terminate];
    }
}

- (void)scheduleIdleShutdown {
    NSUInteger generation = 0;
    @synchronized (self) {
        self.serverUseGeneration += 1;
        generation = self.serverUseGeneration;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(self.idleTimeout * NSEC_PER_SEC)),
                   self.workQueue, ^{
        NSTask *server = nil;
        @synchronized (self) {
            if (self.serverUseGeneration != generation || self.activeRequests.count > 0) {
                return;
            }
            server = self.serverTask;
            self.serverTask = nil;
            self.serverReady = NO;
            self.serverUseGeneration += 1;
        }
        if (server.isRunning) {
            [server terminate];
        }
    });
}

- (NSURL *)secureTemporaryAudioURLWithError:(NSError **)error {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSString *directoryPath = self.temporaryDirectoryURL.path;
    NSDictionary *attributes = @{NSFilePosixPermissions : @0700};
    if (![fileManager createDirectoryAtPath:directoryPath
                withIntermediateDirectories:YES
                                 attributes:attributes
                                      error:error]) {
        return nil;
    }
    [fileManager setAttributes:attributes ofItemAtPath:directoryPath error:nil];
    NSString *fileName = [[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"wav"];
    return [NSURL fileURLWithPath:[directoryPath stringByAppendingPathComponent:fileName]];
}

- (BOOL)writeBuffers:(NSArray<AVAudioPCMBuffer *> *)buffers
               toURL:(NSURL *)URL
               error:(NSError **)error {
    AVAudioPCMBuffer *firstBuffer = buffers.firstObject;
    if (firstBuffer == nil) {
        if (error != NULL) {
            *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorNoAudio,
                                               @"No command audio was captured.");
        }
        return NO;
    }
    AVAudioFormat *format = firstBuffer.format;
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:URL
                                                   settings:format.settings
                                                      error:error];
    if (file == nil) {
        return NO;
    }
    for (AVAudioPCMBuffer *buffer in buffers) {
        if (![buffer.format isEqual:format]) {
            if (error != NULL) {
                *error = JVOLocalWhisperErrorMake(JVOLocalWhisperErrorAudioWriteFailed,
                                                   @"The microphone format changed.");
            }
            return NO;
        }
        if (![file writeFromBuffer:buffer error:error]) {
            return NO;
        }
    }
    return YES;
}

- (NSString *)sanitizedTranscript:(NSString *)transcript {
    NSMutableArray<NSString *> *accepted = [NSMutableArray array];
    NSRegularExpression *serviceToken = [NSRegularExpression
        regularExpressionWithPattern:@"^\\s*[\\[\\(].*[\\]\\)]\\s*$"
                              options:NSRegularExpressionCaseInsensitive
                                error:NULL];
    NSCharacterSet *meaningful = [NSCharacterSet alphanumericCharacterSet];
    [transcript enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        (void)stop;
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSRange range = NSMakeRange(0, trimmed.length);
        if (trimmed.length == 0 ||
            [serviceToken firstMatchInString:trimmed options:0 range:range] != nil ||
            [trimmed rangeOfCharacterFromSet:meaningful].location == NSNotFound) {
            return;
        }
        [accepted addObject:trimmed];
    }];
    return [accepted componentsJoinedByString:@" "];
}

- (NSDictionary<NSString *, NSString *> *)whisperEnvironment {
    NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, NSString *> *source = NSProcessInfo.processInfo.environment;
    for (NSString *key in @[@"HOME", @"USER", @"LOGNAME", @"LANG", @"LC_ALL", @"TMPDIR"]) {
        NSString *value = source[key];
        if (value.length > 0) {
            environment[key] = value;
        }
    }
    environment[@"PATH"] = @"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
    return environment;
}

- (void)appendString:(NSString *)string toData:(NSMutableData *)data {
    NSData *encoded = [string dataUsingEncoding:NSUTF8StringEncoding];
    if (encoded != nil) {
        [data appendData:encoded];
    }
}

- (void)cleanupOrphanedWhisperServers {
    int requiredBytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (requiredBytes <= 0) {
        return;
    }
    NSMutableData *processStorage = [NSMutableData dataWithLength:(NSUInteger)requiredBytes];
    int actualBytes = proc_listpids(PROC_ALL_PIDS, 0, processStorage.mutableBytes,
                                   (int)processStorage.length);
    if (actualBytes <= 0) {
        return;
    }
    pid_t *processIdentifiers = processStorage.mutableBytes;
    NSUInteger count = (NSUInteger)actualBytes / sizeof(pid_t);
    NSUInteger reaped = 0;
    for (NSUInteger index = 0; index < count; index++) {
        pid_t processIdentifier = processIdentifiers[index];
        if (processIdentifier <= 1 || processIdentifier == getpid()) {
            continue;
        }
        char pathBuffer[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(processIdentifier, pathBuffer, sizeof(pathBuffer)) <= 0) {
            continue;
        }
        NSString *processPath = [NSString stringWithUTF8String:pathBuffer];
        if (![processPath.lastPathComponent isEqualToString:@"whisper-server"]) {
            continue;
        }
        pid_t owner = JVOJarvisOwnerPIDFromArguments(
            JVOProcessArguments(processIdentifier));
        if (owner <= 1) {
            continue;
        }
        if (kill(owner, 0) == 0 || errno == EPERM) {
            continue;
        }
        if (kill(processIdentifier, SIGTERM) == 0) {
            reaped += 1;
        }
    }
    if (reaped > 0) {
        os_log_info(JVOLocalWhisperLog(), "orphan_workers_reaped count=%{public}lu",
                    (unsigned long)reaped);
    }
}

- (void)cleanupStaleAudioFiles {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSString *directoryPath = self.temporaryDirectoryURL.path;
    NSArray<NSString *> *names = [fileManager contentsOfDirectoryAtPath:directoryPath error:nil];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-3600.0];
    for (NSString *name in names) {
        if (![name.pathExtension.lowercaseString isEqualToString:@"wav"]) {
            continue;
        }
        NSString *path = [directoryPath stringByAppendingPathComponent:name];
        NSDictionary<NSFileAttributeKey, id> *attributes =
            [fileManager attributesOfItemAtPath:path error:nil];
        NSDate *modifiedAt = attributes[NSFileModificationDate];
        if (modifiedAt != nil && [modifiedAt compare:cutoff] == NSOrderedAscending) {
            [fileManager removeItemAtPath:path error:nil];
        }
    }
}

@end
