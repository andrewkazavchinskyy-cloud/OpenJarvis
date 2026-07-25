#import "JVOAppleSpeechEngine.h"

#import <Speech/Speech.h>

NSErrorDomain const JVOAppleSpeechEngineErrorDomain = @"com.openjarvis.JVOAppleSpeechEngine";

static const NSTimeInterval JVORotationInterval = 42.0;
static const NSTimeInterval JVORotationOverlap = 2.0;
static const NSTimeInterval JVOReplayDuration = 3.0;
static const NSTimeInterval JVOFinishTimeout = 5.0;

@interface JVOSpeechSession : NSObject
@property(nonatomic, strong) SFSpeechAudioBufferRecognitionRequest *request;
@property(nonatomic, strong, nullable) SFSpeechRecognitionTask *task;
@property(nonatomic, copy) NSString *baseText;
@property(nonatomic, copy) NSString *latestText;
@property(nonatomic) BOOL retired;
@end

@implementation JVOSpeechSession
@end

static AVAudioPCMBuffer *JVOCopyPCMBuffer(AVAudioPCMBuffer *source) {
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

static BOOL JVOIsRecoverableRecognitionError(NSError *error) {
    if ([error.domain isEqualToString:@"kAFAssistantErrorDomain"]) {
        return error.code == 203 || error.code == 216 || error.code == 1101 ||
               error.code == 1107 || error.code == 1110;
    }
    return [error.domain isEqualToString:@"SFSpeechErrorDomain"] &&
           (error.code == 203 || error.code == 216);
}

static NSArray<NSString *> *JVOWords(NSString *text) {
    return [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *JVOComparableWord(NSString *word) {
    NSCharacterSet *trim = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    return [[word stringByTrimmingCharactersInSet:trim] lowercaseString];
}

static NSString *JVOMergeTranscript(NSString *baseText, NSString *newText) {
    if (baseText.length == 0) {
        return newText ?: @"";
    }
    if (newText.length == 0) {
        return baseText;
    }

    NSArray<NSString *> *baseWords = JVOWords(baseText);
    NSArray<NSString *> *newWords = JVOWords(newText);
    NSUInteger maximum = MIN(baseWords.count, newWords.count);
    NSUInteger overlap = 0;
    for (NSUInteger count = maximum; count > 0; count--) {
        BOOL matches = YES;
        for (NSUInteger index = 0; index < count; index++) {
            NSString *left = JVOComparableWord(baseWords[baseWords.count - count + index]);
            NSString *right = JVOComparableWord(newWords[index]);
            if (left.length == 0 || ![left isEqualToString:right]) {
                matches = NO;
                break;
            }
        }
        if (matches) {
            overlap = count;
            break;
        }
    }

    if (overlap == newWords.count) {
        return baseText;
    }
    NSString *remainder = [[newWords subarrayWithRange:NSMakeRange(overlap, newWords.count - overlap)]
        componentsJoinedByString:@" "];
    return remainder.length == 0 ? baseText : [NSString stringWithFormat:@"%@ %@", baseText, remainder];
}

static NSString *JVOTranscriptTail(NSString *text) {
    NSArray<NSString *> *words = JVOWords(text);
    static const NSUInteger maximumWordCount = 64;
    if (words.count <= maximumWordCount) {
        return text;
    }
    return [[words subarrayWithRange:NSMakeRange(words.count - maximumWordCount, maximumWordCount)]
        componentsJoinedByString:@" "];
}

@interface JVOAppleSpeechEngine () <SFSpeechRecognizerDelegate>
@property(nonatomic, copy, readwrite) NSLocale *locale;
@property(nonatomic, strong) SFSpeechRecognizer *recognizer;
@property(nonatomic, strong) dispatch_queue_t stateQueue;
@property(nonatomic, strong) NSLock *audioLock;
@property(nonatomic, strong) NSMutableArray<AVAudioPCMBuffer *> *replayBuffers;
@property(nonatomic) AVAudioFramePosition replayFrameCount;
@property(nonatomic, strong, nullable) AVAudioFormat *replayFormat;
@property(nonatomic, strong, nullable) JVOSpeechSession *primarySession;
@property(nonatomic, strong, nullable) JVOSpeechSession *secondarySession;
@property(nonatomic, copy, nullable) JVOTranscriptHandler transcriptHandler;
@property(nonatomic, copy, nullable) JVOErrorHandler errorHandler;
@property(nonatomic) BOOL running;
@property(nonatomic) BOOL finishing;
@property(nonatomic) BOOL acceptingAudio;
@end

@implementation JVOAppleSpeechEngine

+ (NSTimeInterval)rotationIntervalForTesting {
    return JVORotationInterval;
}

+ (NSTimeInterval)rotationOverlapForTesting {
    return JVORotationOverlap;
}

+ (NSString *)mergedTranscriptForTestingWithBase:(NSString *)baseText newText:(NSString *)newText {
    return JVOMergeTranscript(baseText, newText);
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _locale = [[NSLocale alloc] initWithLocaleIdentifier:@"ru-RU"];
        _recognizer = [[SFSpeechRecognizer alloc] initWithLocale:_locale];
        _recognizer.delegate = self;
        _stateQueue = dispatch_queue_create("com.openjarvis.apple-speech", DISPATCH_QUEUE_SERIAL);
        _audioLock = [[NSLock alloc] init];
        _replayBuffers = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)startWithTranscriptHandler:(JVOTranscriptHandler)transcriptHandler
                      errorHandler:(JVOErrorHandler)errorHandler {
    NSParameterAssert(transcriptHandler != nil);
    NSParameterAssert(errorHandler != nil);
    dispatch_sync(self.stateQueue, ^{
        [self cancelLockedClearingHandlers:NO];
        self.transcriptHandler = transcriptHandler;
        self.errorHandler = errorHandler;
        self.running = YES;
        self.finishing = NO;
        [self.audioLock lock];
        self.acceptingAudio = YES;
        [self.replayBuffers removeAllObjects];
        self.replayFrameCount = 0;
        self.replayFormat = nil;
        [self.audioLock unlock];
        [self authorizeAndStartLocked];
    });
}

- (void)authorizeAndStartLocked {
    SFSpeechRecognizerAuthorizationStatus status = SFSpeechRecognizer.authorizationStatus;
    if (status == SFSpeechRecognizerAuthorizationStatusAuthorized) {
        [self startAuthorizedRecognitionLocked];
        return;
    }
    if (status != SFSpeechRecognizerAuthorizationStatusNotDetermined) {
        [self failLockedWithCode:JVOAppleSpeechEngineErrorAuthorizationDenied
                    description:@"Speech recognition authorization is required."
                     underlying:nil];
        return;
    }

    __weak typeof(self) weakSelf = self;
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus newStatus) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) {
            return;
        }
        dispatch_async(self.stateQueue, ^{
            if (!self.running) {
                return;
            }
            if (newStatus != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                [self failLockedWithCode:JVOAppleSpeechEngineErrorAuthorizationDenied
                            description:@"Speech recognition authorization was denied."
                             underlying:nil];
                return;
            }
            [self startAuthorizedRecognitionLocked];
        });
    }];
}

- (void)startAuthorizedRecognitionLocked {
    if (!self.recognizer.available) {
        [self failLockedWithCode:JVOAppleSpeechEngineErrorRecognizerUnavailable
                    description:@"The Russian speech recognizer is unavailable."
                     underlying:nil];
        return;
    }
    if (!self.recognizer.supportsOnDeviceRecognition) {
        [self failLockedWithCode:JVOAppleSpeechEngineErrorOnDeviceRecognitionUnavailable
                    description:@"The Russian on-device speech model is unavailable."
                     underlying:nil];
        return;
    }

    JVOSpeechSession *session = [self newSessionWithBaseText:@""];
    [self installPrimarySessionLocked:session replay:YES];
    [self scheduleRotationLockedForSession:session];
}

- (JVOSpeechSession *)newSessionWithBaseText:(NSString *)baseText {
    JVOSpeechSession *session = [[JVOSpeechSession alloc] init];
    session.baseText = JVOTranscriptTail(baseText ?: @"");
    session.latestText = @"";
    session.request = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    session.request.shouldReportPartialResults = YES;
    session.request.requiresOnDeviceRecognition = YES;
    session.request.taskHint = SFSpeechRecognitionTaskHintDictation;

    __weak typeof(self) weakSelf = self;
    __weak JVOSpeechSession *weakSession = session;
    session.task = [self.recognizer recognitionTaskWithRequest:session.request
                                                 resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        __strong JVOSpeechSession *session = weakSession;
        if (self == nil || session == nil) {
            return;
        }
        dispatch_async(self.stateQueue, ^{
            [self handleResultLocked:result error:error session:session];
        });
    }];
    return session;
}

- (void)appendAudioBuffer:(AVAudioPCMBuffer *)buffer {
    if (buffer.frameLength == 0) {
        return;
    }

    [self.audioLock lock];
    if (!self.acceptingAudio) {
        [self.audioLock unlock];
        return;
    }

    if (self.replayFormat != nil && ![self bufferFormat:self.replayFormat matches:buffer.format]) {
        [self.replayBuffers removeAllObjects];
        self.replayFrameCount = 0;
    }
    self.replayFormat = buffer.format;
    AVAudioPCMBuffer *copy = JVOCopyPCMBuffer(buffer);
    if (copy != nil) {
        [self.replayBuffers addObject:copy];
        self.replayFrameCount += copy.frameLength;
        AVAudioFramePosition maximumFrames = (AVAudioFramePosition)(buffer.format.sampleRate * JVOReplayDuration);
        while (self.replayFrameCount > maximumFrames && self.replayBuffers.count > 1) {
            AVAudioPCMBuffer *first = self.replayBuffers.firstObject;
            self.replayFrameCount -= first.frameLength;
            [self.replayBuffers removeObjectAtIndex:0];
        }
    }
    SFSpeechAudioBufferRecognitionRequest *primaryRequest = self.primarySession.request;
    SFSpeechAudioBufferRecognitionRequest *secondaryRequest = self.secondarySession.request;
    [self.audioLock unlock];

    [primaryRequest appendAudioPCMBuffer:buffer];
    if (secondaryRequest != nil) {
        [secondaryRequest appendAudioPCMBuffer:buffer];
    }
}

- (BOOL)bufferFormat:(AVAudioFormat *)left matches:(AVAudioFormat *)right {
    return left.sampleRate == right.sampleRate &&
           left.channelCount == right.channelCount &&
           left.commonFormat == right.commonFormat &&
           left.interleaved == right.interleaved;
}

- (void)installPrimarySessionLocked:(JVOSpeechSession *)session replay:(BOOL)replay {
    [self.audioLock lock];
    if (replay) {
        for (AVAudioPCMBuffer *buffer in self.replayBuffers) {
            [session.request appendAudioPCMBuffer:buffer];
        }
    }
    self.primarySession = session;
    [self.audioLock unlock];
}

- (void)installSecondarySessionLocked:(JVOSpeechSession *)session {
    [self.audioLock lock];
    for (AVAudioPCMBuffer *buffer in self.replayBuffers) {
        [session.request appendAudioPCMBuffer:buffer];
    }
    self.secondarySession = session;
    [self.audioLock unlock];
}

- (void)scheduleRotationLockedForSession:(JVOSpeechSession *)session {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(JVORotationInterval * NSEC_PER_SEC)),
                   self.stateQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self.running && self.primarySession == session && self.secondarySession == nil) {
            [self beginRotationLocked];
        }
    });
}

- (void)beginRotationLocked {
    JVOSpeechSession *primary = self.primarySession;
    if (primary == nil || self.secondarySession != nil || !self.running) {
        return;
    }
    NSString *baseText = [self combinedTextForSession:primary];
    JVOSpeechSession *successor = [self newSessionWithBaseText:baseText];
    [self installSecondarySessionLocked:successor];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(JVORotationOverlap * NSEC_PER_SEC)),
                   self.stateQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self.running && self.secondarySession == successor) {
            [self promoteSecondaryLocked];
        }
    });
}

- (void)promoteSecondaryLocked {
    JVOSpeechSession *oldPrimary = self.primarySession;
    JVOSpeechSession *newPrimary = self.secondarySession;
    if (newPrimary == nil) {
        return;
    }
    [self.audioLock lock];
    self.primarySession = newPrimary;
    self.secondarySession = nil;
    [self.audioLock unlock];
    [self retireSessionLocked:oldPrimary];
    [self deliverTranscript:[self combinedTextForSession:newPrimary] final:NO];
    [self scheduleRotationLockedForSession:newPrimary];
}

- (void)handleResultLocked:(SFSpeechRecognitionResult *)result
                     error:(NSError *)error
                   session:(JVOSpeechSession *)session {
    if (session.retired || (!self.running && !self.finishing)) {
        return;
    }
    if (error != nil) {
        if (JVOIsRecoverableRecognitionError(error) && self.running) {
            [self recoverRecognitionLockedForSession:session];
        } else if (self.finishing && JVOIsRecoverableRecognitionError(error)) {
            [self deliverTranscript:[self combinedTextForSession:self.primarySession] final:YES];
            [self completeFinishLocked];
        } else {
            [self failLockedWithCode:JVOAppleSpeechEngineErrorRecognitionFailed
                        description:@"On-device speech recognition failed."
                         underlying:error];
        }
        return;
    }
    if (result == nil) {
        return;
    }

    session.latestText = result.bestTranscription.formattedString ?: @"";
    if (session == self.primarySession) {
        NSString *combined = [self combinedTextForSession:session];
        if (self.finishing && result.final) {
            [self deliverTranscript:combined final:YES];
            [self completeFinishLocked];
            return;
        }
        [self deliverTranscript:combined final:result.final];
        if (self.running && result.final) {
            if (self.secondarySession != nil) {
                [self promoteSecondaryLocked];
            } else {
                JVOSpeechSession *successor = [self newSessionWithBaseText:combined];
                [self installPrimarySessionLocked:successor replay:YES];
                [self retireSessionLocked:session];
                [self scheduleRotationLockedForSession:successor];
            }
        }
    } else if (session == self.secondarySession && self.running && result.final) {
        [self recoverRecognitionLockedForSession:session];
    }
}

- (void)recoverRecognitionLockedForSession:(JVOSpeechSession *)session {
    if (!self.recognizer.available) {
        [self failLockedWithCode:JVOAppleSpeechEngineErrorRecognizerUnavailable
                    description:@"The Russian speech recognizer is unavailable."
                     underlying:nil];
        return;
    }
    if (!self.recognizer.supportsOnDeviceRecognition) {
        [self failLockedWithCode:JVOAppleSpeechEngineErrorOnDeviceRecognitionUnavailable
                    description:@"The Russian on-device speech model is unavailable."
                     underlying:nil];
        return;
    }
    if (session == self.secondarySession) {
        [self.audioLock lock];
        self.secondarySession = nil;
        [self.audioLock unlock];
        [self retireSessionLocked:session];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       self.stateQueue, ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self.running && self.secondarySession == nil) {
                [self beginRotationLocked];
            }
        });
        return;
    }
    if (session != self.primarySession) {
        return;
    }
    if (self.secondarySession != nil) {
        [self promoteSecondaryLocked];
        return;
    }
    NSString *baseText = [self combinedTextForSession:session];
    [self.audioLock lock];
    self.primarySession = nil;
    [self.audioLock unlock];
    [self retireSessionLocked:session];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   self.stateQueue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self.running || self.primarySession != nil) {
            return;
        }
        JVOSpeechSession *successor = [self newSessionWithBaseText:baseText];
        [self installPrimarySessionLocked:successor replay:YES];
        [self scheduleRotationLockedForSession:successor];
    });
}

- (NSString *)combinedTextForSession:(JVOSpeechSession *)session {
    return JVOMergeTranscript(session.baseText, session.latestText);
}

- (void)finish {
    dispatch_sync(self.stateQueue, ^{
        if (!self.running) {
            return;
        }
        self.running = NO;
        self.finishing = YES;
        [self.audioLock lock];
        self.acceptingAudio = NO;
        JVOSpeechSession *oldPrimary = nil;
        if (self.secondarySession != nil) {
            oldPrimary = self.primarySession;
            self.primarySession = self.secondarySession;
            self.secondarySession = nil;
        }
        JVOSpeechSession *finalSession = self.primarySession;
        [self.audioLock unlock];
        [self retireSessionLocked:oldPrimary];
        if (finalSession == nil) {
            [self deliverTranscript:@"" final:YES];
            [self completeFinishLocked];
            return;
        }
        [finalSession.request endAudio];

        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(JVOFinishTimeout * NSEC_PER_SEC)),
                       self.stateQueue, ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self.finishing && self.primarySession == finalSession) {
                [self deliverTranscript:[self combinedTextForSession:finalSession] final:YES];
                [self completeFinishLocked];
            }
        });
    });
}

- (void)cancel {
    dispatch_sync(self.stateQueue, ^{
        [self cancelLockedClearingHandlers:YES];
    });
}

- (void)completeFinishLocked {
    [self retireSessionLocked:self.primarySession];
    [self retireSessionLocked:self.secondarySession];
    [self.audioLock lock];
    self.primarySession = nil;
    self.secondarySession = nil;
    [self.replayBuffers removeAllObjects];
    self.replayFrameCount = 0;
    self.replayFormat = nil;
    [self.audioLock unlock];
    self.finishing = NO;
    self.transcriptHandler = nil;
    self.errorHandler = nil;
}

- (void)cancelLockedClearingHandlers:(BOOL)clearHandlers {
    self.running = NO;
    self.finishing = NO;
    [self.audioLock lock];
    self.acceptingAudio = NO;
    JVOSpeechSession *primary = self.primarySession;
    JVOSpeechSession *secondary = self.secondarySession;
    self.primarySession = nil;
    self.secondarySession = nil;
    [self.replayBuffers removeAllObjects];
    self.replayFrameCount = 0;
    self.replayFormat = nil;
    [self.audioLock unlock];
    [self retireSessionLocked:primary];
    [self retireSessionLocked:secondary];
    if (clearHandlers) {
        self.transcriptHandler = nil;
        self.errorHandler = nil;
    }
}

- (void)retireSessionLocked:(JVOSpeechSession *)session {
    if (session == nil || session.retired) {
        return;
    }
    session.retired = YES;
    [session.task cancel];
    session.task = nil;
}

- (void)failLockedWithCode:(JVOAppleSpeechEngineErrorCode)code
               description:(NSString *)description
                underlying:(NSError *)underlying {
    NSMutableDictionary<NSErrorUserInfoKey, id> *userInfo = [@{NSLocalizedDescriptionKey : description} mutableCopy];
    if (underlying != nil) {
        userInfo[NSUnderlyingErrorKey] = underlying;
    }
    NSError *error = [NSError errorWithDomain:JVOAppleSpeechEngineErrorDomain code:code userInfo:userInfo];
    JVOErrorHandler handler = self.errorHandler;
    [self cancelLockedClearingHandlers:YES];
    if (handler != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            handler(error);
        });
    }
}

- (void)deliverTranscript:(NSString *)text final:(BOOL)isFinal {
    JVOTranscriptHandler handler = self.transcriptHandler;
    if (handler == nil) {
        return;
    }
    NSString *deliveredText = [text copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        handler(deliveredText, isFinal);
    });
}

- (void)speechRecognizer:(SFSpeechRecognizer *)speechRecognizer availabilityDidChange:(BOOL)available {
    if (available) {
        return;
    }
    dispatch_async(self.stateQueue, ^{
        if (self.running && speechRecognizer == self.recognizer) {
            [self failLockedWithCode:JVOAppleSpeechEngineErrorRecognizerUnavailable
                        description:@"The Russian speech recognizer became unavailable."
                         underlying:nil];
        }
    });
}

- (void)dealloc {
    self.recognizer.delegate = nil;
    [self cancelLockedClearingHandlers:YES];
}

@end
