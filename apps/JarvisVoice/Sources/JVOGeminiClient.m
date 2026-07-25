#import "JVOGeminiClient.h"

#import "JVOCloudCredentialStore.h"

NSErrorDomain const JVOGeminiClientErrorDomain = @"com.andrej.jarvisvoice.GeminiClient";

static NSString *const JVOGeminiEndpoint =
    @"https://generativelanguage.googleapis.com/v1beta/interactions";
static const NSUInteger JVOGeminiMaximumResponseBytes = 128 * 1024;
static const NSUInteger JVOGeminiMaximumAnswerCharacters = 16000;

static NSError *JVOGeminiError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:JVOGeminiClientErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}


@interface JVOGeminiJob : NSObject
@property(nonatomic, strong) NSUUID *jobID;
@property(nonatomic, copy) JVOJobEventHandler eventHandler;
@property(nonatomic, strong) NSURLSessionDataTask *task;
@property(nonatomic) BOOL terminal;
@end
@implementation JVOGeminiJob
@end

@interface JVOGeminiClient ()
@property(nonatomic, strong) NSURLSession *URLSession;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVOGeminiJob *> *jobs;
@end

@implementation JVOGeminiClient

+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                interactionID:(NSString * _Nullable * _Nullable)interactionID
                                         error:(NSError **)error {
    if (data.length == 0 || data.length > JVOGeminiMaximumResponseBytes) {
        if (error != NULL) {
            *error = JVOGeminiError(4, @"Gemini returned an invalid response.");
        }
        return nil;
    }
    NSError *JSONError = nil;
    NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:&JSONError];
    if (![JSON isKindOfClass:NSDictionary.class]) {
        if (error != NULL) {
            *error = JVOGeminiError(4, @"Gemini returned an invalid response.");
        }
        return nil;
    }
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSArray *steps = [JSON[@"steps"] isKindOfClass:NSArray.class] ? JSON[@"steps"] : @[];
    for (NSDictionary *step in steps) {
        if (![step isKindOfClass:NSDictionary.class] ||
            ![step[@"type"] isEqualToString:@"model_output"] ||
            ![step[@"content"] isKindOfClass:NSArray.class]) {
            continue;
        }
        for (NSDictionary *content in step[@"content"]) {
            NSString *text = [content isKindOfClass:NSDictionary.class] &&
                [content[@"type"] isEqualToString:@"text"] &&
                [content[@"text"] isKindOfClass:NSString.class]
                ? content[@"text"] : nil;
            if (text.length > 0) {
                [texts addObject:text];
            }
        }
    }
    NSString *answer = [[texts componentsJoinedByString:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (answer.length > JVOGeminiMaximumAnswerCharacters) {
        answer = [answer substringToIndex:JVOGeminiMaximumAnswerCharacters];
    }
    if (answer.length == 0) {
        if (error != NULL) {
            *error = JVOGeminiError(5, @"Gemini returned no answer.");
        }
        return nil;
    }
    if (interactionID != NULL) {
        *interactionID = [JSON[@"id"] isKindOfClass:NSString.class] ? JSON[@"id"] : nil;
    }
    return answer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 30.0;
        configuration.timeoutIntervalForResource = 45.0;
        _URLSession = [NSURLSession sessionWithConfiguration:configuration];
        _queue = dispatch_queue_create("com.andrej.jarvisvoice.gemini", DISPATCH_QUEUE_SERIAL);
        _eventQueue = dispatch_queue_create("com.andrej.jarvisvoice.gemini-events",
                                             DISPATCH_QUEUE_SERIAL);
        _jobs = [NSMutableDictionary dictionary];
    }
    return self;
}

+ (BOOL)hasCredential {
    return [JVOCloudCredentialStore hasCredentialForAccount:JVOCredentialAccountGemini];
}

- (BOOL)isAvailable {
    return self.class.hasCredential;
}

- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    NSString *APIKey = [JVOCloudCredentialStore credentialForAccount:JVOCredentialAccountGemini];
    if (APIKey.length == 0) {
        if (error != NULL) {
            *error = JVOGeminiError(1, @"Gemini authentication is unavailable.");
        }
        return nil;
    }
    NSString *model = [request.model hasPrefix:@"gemini-"]
        ? request.model : @"gemini-3.6-flash";
    NSString *input = [NSString stringWithFormat:
        @"Answer the user's question directly in the same language. "
         "Return plain spoken text without Markdown, citations, or preamble. "
         "Be concise but complete, normally under 120 words.\n\nUser question:\n%@",
        request.command];
    NSDictionary *payload = @{
        @"model" : model,
        @"input" : input,
        @"store" : @NO,
    };
    NSError *serializationError = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:0
                                                     error:&serializationError];
    if (body == nil) {
        if (error != NULL) {
            *error = JVOGeminiError(2, @"Gemini request could not be prepared.");
        }
        return nil;
    }

    NSMutableURLRequest *URLRequest = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:JVOGeminiEndpoint]];
    URLRequest.HTTPMethod = @"POST";
    URLRequest.HTTPBody = body;
    [URLRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [URLRequest setValue:APIKey forHTTPHeaderField:@"x-goog-api-key"];

    NSUUID *jobID = [NSUUID UUID];
    JVOGeminiJob *job = [[JVOGeminiJob alloc] init];
    job.jobID = jobID;
    job.eventHandler = eventHandler;
    __weak typeof(self) weakSelf = self;
    dispatch_queue_t callbackQueue = self.queue;
    NSURLSessionDataTask *task = [self.URLSession dataTaskWithRequest:URLRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *requestError) {
        dispatch_async(callbackQueue, ^{
            [weakSelf completeJobID:jobID data:data response:response error:requestError];
        });
    }];
    job.task = task;
    dispatch_sync(self.queue, ^{
        self.jobs[jobID] = job;
        [self emitState:JVOJobStateStarting message:nil threadID:nil job:job terminal:NO];
        [self emitState:JVOJobStateRunning message:nil threadID:nil job:job terminal:NO];
    });
    [task resume];
    return jobID;
}

- (void)cancelJob:(NSUUID *)jobID {
    __block JVOGeminiJob *job = nil;
    dispatch_sync(self.queue, ^{
        job = self.jobs[jobID];
        if (job != nil && !job.terminal) {
            [self emitState:JVOJobStateCancelled message:nil threadID:nil job:job terminal:YES];
        }
    });
    [job.task cancel];
}

- (void)completeJobID:(NSUUID *)jobID
                  data:(NSData *)data
              response:(NSURLResponse *)response
                 error:(NSError *)requestError {
    JVOGeminiJob *job = self.jobs[jobID];
    if (job == nil || job.terminal) {
        return;
    }
    NSHTTPURLResponse *HTTPResponse = (NSHTTPURLResponse *)response;
    if (requestError != nil) {
        [self emitState:JVOJobStateFailed
                message:@"Gemini did not return an answer."
               threadID:nil
                    job:job
               terminal:YES];
        return;
    }
    if (![HTTPResponse isKindOfClass:NSHTTPURLResponse.class] ||
        HTTPResponse.statusCode < 200 || HTTPResponse.statusCode >= 300 ||
        data.length == 0 || data.length > JVOGeminiMaximumResponseBytes) {
        NSString *message = HTTPResponse.statusCode == 401 || HTTPResponse.statusCode == 403
            ? @"Gemini authentication failed." : @"Gemini returned an invalid response.";
        [self emitState:JVOJobStateFailed message:message threadID:nil job:job terminal:YES];
        return;
    }
    NSError *parseError = nil;
    NSString *interactionID = nil;
    NSString *answer = [JVOGeminiClient answerFromResponseData:data
                                                 interactionID:&interactionID
                                                          error:&parseError];
    if (answer == nil) {
        [self emitState:JVOJobStateFailed
                message:parseError.localizedDescription ?: @"Gemini returned an invalid response."
               threadID:nil
                    job:job
               terminal:YES];
        return;
    }
    [self emitState:JVOJobStateCompleted
            message:answer
           threadID:interactionID
                job:job
           terminal:YES];
}

- (void)emitState:(JVOJobState)state
          message:(NSString *)message
         threadID:(NSString *)threadID
              job:(JVOGeminiJob *)job
         terminal:(BOOL)terminal {
    if (job.terminal) {
        return;
    }
    if (terminal) {
        job.terminal = YES;
    }
    JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:state
                                                  threadID:threadID
                                                   message:message
                                                 timestamp:[NSDate date]];
    JVOJobEventHandler handler = job.eventHandler;
    NSUUID *jobID = job.jobID;
    dispatch_async(self.eventQueue, ^{
        handler(jobID, event);
    });
    if (terminal) {
        [self.jobs removeObjectForKey:jobID];
    }
}

@end
