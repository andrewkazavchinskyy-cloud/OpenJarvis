#import "JVOXAIClient.h"

#import "JVOCloudCredentialStore.h"

NSErrorDomain const JVOXAIClientErrorDomain = @"com.andrej.jarvisvoice.XAIClient";

static NSString *const JVOXAIEndpoint = @"https://api.x.ai/v1/responses";
static const NSUInteger JVOXAIMaximumResponseBytes = 128 * 1024;
static const NSUInteger JVOXAIMaximumAnswerCharacters = 16000;

static NSError *JVOXAIError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:JVOXAIClientErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}


@interface JVOXAIJob : NSObject
@property(nonatomic, strong) NSUUID *jobID;
@property(nonatomic, copy) JVOJobEventHandler eventHandler;
@property(nonatomic, strong) NSURLSessionDataTask *task;
@property(nonatomic) BOOL terminal;
@end
@implementation JVOXAIJob
@end

@interface JVOXAIClient ()
@property(nonatomic, strong) NSURLSession *URLSession;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVOXAIJob *> *jobs;
@end

@implementation JVOXAIClient

+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                   responseID:(NSString * _Nullable * _Nullable)responseID
                                        error:(NSError **)error {
    if (data.length == 0 || data.length > JVOXAIMaximumResponseBytes) {
        if (error != NULL) {
            *error = JVOXAIError(4, @"Grok returned an invalid response.");
        }
        return nil;
    }
    NSError *JSONError = nil;
    NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:&JSONError];
    if (![JSON isKindOfClass:NSDictionary.class]) {
        if (error != NULL) {
            *error = JVOXAIError(4, @"Grok returned an invalid response.");
        }
        return nil;
    }
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSArray *outputs = [JSON[@"output"] isKindOfClass:NSArray.class] ? JSON[@"output"] : @[];
    for (NSDictionary *output in outputs) {
        if (![output isKindOfClass:NSDictionary.class] ||
            ![output[@"type"] isEqualToString:@"message"] ||
            ![output[@"content"] isKindOfClass:NSArray.class]) {
            continue;
        }
        for (NSDictionary *content in output[@"content"]) {
            NSString *text = [content isKindOfClass:NSDictionary.class] &&
                [content[@"type"] isEqualToString:@"output_text"] &&
                [content[@"text"] isKindOfClass:NSString.class]
                ? content[@"text"] : nil;
            if (text.length > 0) {
                [texts addObject:text];
            }
        }
    }
    NSString *answer = [[texts componentsJoinedByString:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (answer.length > JVOXAIMaximumAnswerCharacters) {
        answer = [answer substringToIndex:JVOXAIMaximumAnswerCharacters];
    }
    if (answer.length == 0) {
        if (error != NULL) {
            *error = JVOXAIError(5, @"Grok returned no answer.");
        }
        return nil;
    }
    if (responseID != NULL) {
        *responseID = [JSON[@"id"] isKindOfClass:NSString.class] ? JSON[@"id"] : nil;
    }
    return answer;
}

+ (nullable NSString *)errorDescriptionFromResponseData:(NSData *)data {
    if (data.length == 0 || data.length > JVOXAIMaximumResponseBytes) {
        return nil;
    }
    NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![JSON isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    id errorValue = JSON[@"error"];
    NSString *message = [errorValue isKindOfClass:NSDictionary.class] &&
        [errorValue[@"message"] isKindOfClass:NSString.class]
        ? errorValue[@"message"] : nil;
    if (message.length == 0 && [errorValue isKindOfClass:NSString.class]) {
        message = errorValue;
    }
    if (message.length == 0 && [JSON[@"message"] isKindOfClass:NSString.class]) {
        message = JSON[@"message"];
    }
    message = [message stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (message.length > 500) {
        message = [message substringToIndex:500];
    }
    return message.length > 0 ? message : nil;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 60.0;
        configuration.timeoutIntervalForResource = 120.0;
        _URLSession = [NSURLSession sessionWithConfiguration:configuration];
        _queue = dispatch_queue_create("com.andrej.jarvisvoice.xai", DISPATCH_QUEUE_SERIAL);
        _eventQueue = dispatch_queue_create("com.andrej.jarvisvoice.xai-events",
                                             DISPATCH_QUEUE_SERIAL);
        _jobs = [NSMutableDictionary dictionary];
    }
    return self;
}

+ (BOOL)hasCredential {
    return [JVOCloudCredentialStore hasCredentialForAccount:JVOCredentialAccountXAI];
}

- (BOOL)isAvailable {
    return self.class.hasCredential;
}

- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    NSString *APIKey = [JVOCloudCredentialStore credentialForAccount:JVOCredentialAccountXAI];
    if (APIKey.length == 0) {
        if (error != NULL) {
            *error = JVOXAIError(1, @"Grok authentication is unavailable.");
        }
        return nil;
    }
    NSString *model = [request.model hasPrefix:@"grok-"] ? request.model : @"grok-4.5";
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
            *error = JVOXAIError(2, @"Grok request could not be prepared.");
        }
        return nil;
    }

    NSMutableURLRequest *URLRequest = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:JVOXAIEndpoint]];
    URLRequest.HTTPMethod = @"POST";
    URLRequest.HTTPBody = body;
    [URLRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [URLRequest setValue:[@"Bearer " stringByAppendingString:APIKey]
        forHTTPHeaderField:@"Authorization"];

    NSUUID *jobID = [NSUUID UUID];
    JVOXAIJob *job = [[JVOXAIJob alloc] init];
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
        [self emitState:JVOJobStateStarting message:nil responseID:nil job:job terminal:NO];
        [self emitState:JVOJobStateRunning message:nil responseID:nil job:job terminal:NO];
    });
    [task resume];
    return jobID;
}

- (void)cancelJob:(NSUUID *)jobID {
    __block JVOXAIJob *job = nil;
    dispatch_sync(self.queue, ^{
        job = self.jobs[jobID];
        if (job != nil && !job.terminal) {
            [self emitState:JVOJobStateCancelled message:nil responseID:nil job:job terminal:YES];
        }
    });
    [job.task cancel];
}

- (void)completeJobID:(NSUUID *)jobID
                  data:(NSData *)data
              response:(NSURLResponse *)response
                 error:(NSError *)requestError {
    JVOXAIJob *job = self.jobs[jobID];
    if (job == nil || job.terminal) {
        return;
    }
    NSHTTPURLResponse *HTTPResponse = (NSHTTPURLResponse *)response;
    if (requestError != nil) {
        [self emitState:JVOJobStateFailed
                message:@"Grok did not return an answer."
             responseID:nil
                    job:job
               terminal:YES];
        return;
    }
    if (![HTTPResponse isKindOfClass:NSHTTPURLResponse.class] ||
        HTTPResponse.statusCode < 200 || HTTPResponse.statusCode >= 300 ||
        data.length == 0 || data.length > JVOXAIMaximumResponseBytes) {
        NSString *message = nil;
        if (HTTPResponse.statusCode == 401 || HTTPResponse.statusCode == 403) {
            message = @"Grok authentication failed.";
        } else if (HTTPResponse.statusCode == 429) {
            message = @"Grok rate limit reached.";
        } else {
            NSString *providerMessage = [JVOXAIClient errorDescriptionFromResponseData:data];
            message = providerMessage.length > 0
                ? [@"Grok request failed: " stringByAppendingString:providerMessage]
                : @"Grok returned an invalid response.";
        }
        [self emitState:JVOJobStateFailed message:message responseID:nil job:job terminal:YES];
        return;
    }
    NSError *parseError = nil;
    NSString *responseID = nil;
    NSString *answer = [JVOXAIClient answerFromResponseData:data
                                                responseID:&responseID
                                                     error:&parseError];
    if (answer == nil) {
        [self emitState:JVOJobStateFailed
                message:parseError.localizedDescription ?: @"Grok returned an invalid response."
             responseID:nil
                    job:job
               terminal:YES];
        return;
    }
    [self emitState:JVOJobStateCompleted
            message:answer
         responseID:responseID
                job:job
           terminal:YES];
}

- (void)emitState:(JVOJobState)state
          message:(NSString *)message
       responseID:(NSString *)responseID
              job:(JVOXAIJob *)job
         terminal:(BOOL)terminal {
    if (job.terminal) {
        return;
    }
    if (terminal) {
        job.terminal = YES;
    }
    JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:state
                                                  threadID:responseID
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
