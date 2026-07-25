#import "JVOOpenRouterClient.h"

#import "JVOCloudCredentialStore.h"

NSErrorDomain const JVOOpenRouterClientErrorDomain =
    @"com.andrej.jarvisvoice.OpenRouterClient";

static NSString *const JVOOpenRouterCompletionEndpoint =
    @"https://openrouter.ai/api/v1/chat/completions";
static NSString *const JVOOpenRouterModelsEndpoint =
    @"https://openrouter.ai/api/v1/models";
static const NSUInteger JVOOpenRouterMaximumResponseBytes = 256 * 1024;
static const NSUInteger JVOOpenRouterMaximumCatalogBytes = 4 * 1024 * 1024;
static const NSUInteger JVOOpenRouterMaximumAnswerCharacters = 16000;
static const NSUInteger JVOOpenRouterMaximumModelCharacters = 256;

static NSError *JVOOpenRouterError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:JVOOpenRouterClientErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

@interface JVOOpenRouterJob : NSObject
@property(nonatomic, strong) NSUUID *jobID;
@property(nonatomic, copy) JVOJobEventHandler eventHandler;
@property(nonatomic, strong) NSURLSessionDataTask *task;
@property(nonatomic) BOOL terminal;
@end
@implementation JVOOpenRouterJob
@end

@interface JVOOpenRouterClient ()
@property(nonatomic, strong) NSURLSession *URLSession;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) dispatch_queue_t eventQueue;
@property(nonatomic, strong) NSMutableDictionary<NSUUID *, JVOOpenRouterJob *> *jobs;
@end

@implementation JVOOpenRouterClient

+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                   responseID:(NSString * _Nullable * _Nullable)responseID
                                        error:(NSError **)error {
    if (data.length == 0 || data.length > JVOOpenRouterMaximumResponseBytes) {
        if (error != NULL) {
            *error = JVOOpenRouterError(4, @"OpenRouter returned an invalid response.");
        }
        return nil;
    }
    NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSArray *choices = [JSON isKindOfClass:NSDictionary.class] &&
        [JSON[@"choices"] isKindOfClass:NSArray.class] ? JSON[@"choices"] : @[];
    NSDictionary *choice = choices.count > 0 && [choices[0] isKindOfClass:NSDictionary.class]
        ? choices[0] : nil;
    NSDictionary *message = [choice[@"message"] isKindOfClass:NSDictionary.class]
        ? choice[@"message"] : nil;
    id contentValue = message[@"content"];
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    if ([contentValue isKindOfClass:NSString.class]) {
        [texts addObject:contentValue];
    } else if ([contentValue isKindOfClass:NSArray.class]) {
        for (NSDictionary *part in contentValue) {
            NSString *text = [part isKindOfClass:NSDictionary.class] &&
                ([part[@"type"] isEqualToString:@"text"] ||
                 [part[@"type"] isEqualToString:@"output_text"]) &&
                [part[@"text"] isKindOfClass:NSString.class] ? part[@"text"] : nil;
            if (text.length > 0) {
                [texts addObject:text];
            }
        }
    }
    NSString *answer = [[texts componentsJoinedByString:@" "]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (answer.length > JVOOpenRouterMaximumAnswerCharacters) {
        answer = [answer substringToIndex:JVOOpenRouterMaximumAnswerCharacters];
    }
    if (answer.length == 0) {
        if (error != NULL) {
            NSString *finishReason = [choice[@"finish_reason"] isKindOfClass:NSString.class]
                ? choice[@"finish_reason"] : nil;
            *error = JVOOpenRouterError(5, [finishReason isEqualToString:@"length"]
                ? @"OpenRouter reached the output limit before returning an answer."
                : @"OpenRouter returned no answer.");
        }
        return nil;
    }
    if (responseID != NULL) {
        *responseID = [JSON[@"id"] isKindOfClass:NSString.class] ? JSON[@"id"] : nil;
    }
    return answer;
}

+ (nullable NSString *)errorDescriptionFromResponseData:(NSData *)data {
    if (data.length == 0 || data.length > JVOOpenRouterMaximumResponseBytes) {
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
    message = [message stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (message.length > 500) {
        message = [message substringToIndex:500];
    }
    return message.length > 0 ? message : nil;
}

+ (nullable NSArray<NSString *> *)modelIdentifiersFromResponseData:(NSData *)data
                                                              error:(NSError **)error {
    if (data.length == 0 || data.length > JVOOpenRouterMaximumCatalogBytes) {
        if (error != NULL) {
            *error = JVOOpenRouterError(6, @"OpenRouter returned an invalid model catalog.");
        }
        return nil;
    }
    NSDictionary *JSON = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSArray *models = [JSON isKindOfClass:NSDictionary.class] &&
        [JSON[@"data"] isKindOfClass:NSArray.class] ? JSON[@"data"] : nil;
    if (models == nil) {
        if (error != NULL) {
            *error = JVOOpenRouterError(6, @"OpenRouter returned an invalid model catalog.");
        }
        return nil;
    }
    NSMutableOrderedSet<NSString *> *identifiers = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *model in models) {
        NSString *identifier = [model isKindOfClass:NSDictionary.class] &&
            [model[@"id"] isKindOfClass:NSString.class] ? model[@"id"] : nil;
        if (identifier.length > 0 && identifier.length <= JVOOpenRouterMaximumModelCharacters) {
            [identifiers addObject:identifier];
        }
    }
    if (identifiers.count == 0) {
        if (error != NULL) {
            *error = JVOOpenRouterError(6, @"OpenRouter returned an empty model catalog.");
        }
        return nil;
    }
    return [identifiers.array sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

+ (void)fetchModelIdentifiersWithCompletion:(JVOOpenRouterModelsCompletion)completion {
    NSParameterAssert(completion != nil);
    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.timeoutIntervalForRequest = 30.0;
    configuration.timeoutIntervalForResource = 45.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
    NSMutableURLRequest *request = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:JVOOpenRouterModelsEndpoint]];
    NSString *APIKey = [JVOCloudCredentialStore
        credentialForAccount:JVOCredentialAccountOpenRouter];
    if (APIKey.length > 0) {
        [request setValue:[@"Bearer " stringByAppendingString:APIKey]
            forHTTPHeaderField:@"Authorization"];
    }
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *requestError) {
        NSHTTPURLResponse *HTTPResponse = (NSHTTPURLResponse *)response;
        NSError *resultError = requestError;
        NSArray<NSString *> *identifiers = nil;
        if (resultError == nil && (![HTTPResponse isKindOfClass:NSHTTPURLResponse.class] ||
            HTTPResponse.statusCode < 200 || HTTPResponse.statusCode >= 300)) {
            resultError = JVOOpenRouterError(6, @"OpenRouter model catalog request failed.");
        }
        if (resultError == nil) {
            identifiers = [self modelIdentifiersFromResponseData:data error:&resultError];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(identifiers, resultError);
        });
        [session finishTasksAndInvalidate];
    }];
    [task resume];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 60.0;
        configuration.timeoutIntervalForResource = 120.0;
        _URLSession = [NSURLSession sessionWithConfiguration:configuration];
        _queue = dispatch_queue_create("com.andrej.jarvisvoice.openrouter",
                                       DISPATCH_QUEUE_SERIAL);
        _eventQueue = dispatch_queue_create("com.andrej.jarvisvoice.openrouter-events",
                                             DISPATCH_QUEUE_SERIAL);
        _jobs = [NSMutableDictionary dictionary];
    }
    return self;
}

+ (BOOL)hasCredential {
    return [JVOCloudCredentialStore
        hasCredentialForAccount:JVOCredentialAccountOpenRouter];
}

- (BOOL)isAvailable {
    return self.class.hasCredential;
}

- (NSUUID *)startRequest:(JVOCommandRequest *)request
            eventHandler:(JVOJobEventHandler)eventHandler
                   error:(NSError **)error {
    NSString *APIKey = [JVOCloudCredentialStore
        credentialForAccount:JVOCredentialAccountOpenRouter];
    if (APIKey.length == 0) {
        if (error != NULL) {
            *error = JVOOpenRouterError(1, @"OpenRouter authentication is unavailable.");
        }
        return nil;
    }
    NSString *model = [request.model stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (model.length == 0 || model.length > JVOOpenRouterMaximumModelCharacters) {
        if (error != NULL) {
            *error = JVOOpenRouterError(2, @"Choose a valid OpenRouter model.");
        }
        return nil;
    }
    NSDictionary *payload = @{
        @"model" : model,
        @"messages" : @[
            @{
                @"role" : @"system",
                @"content" : @"Answer directly in the user's language. Return plain spoken text without Markdown, citations, or preamble. Be concise but complete, normally under 120 words.",
            },
            @{ @"role" : @"user", @"content" : request.command },
        ],
        @"max_tokens" : @2048,
        @"stream" : @NO,
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (body == nil) {
        if (error != NULL) {
            *error = JVOOpenRouterError(2, @"OpenRouter request could not be prepared.");
        }
        return nil;
    }

    NSMutableURLRequest *URLRequest = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:JVOOpenRouterCompletionEndpoint]];
    URLRequest.HTTPMethod = @"POST";
    URLRequest.HTTPBody = body;
    [URLRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [URLRequest setValue:[@"Bearer " stringByAppendingString:APIKey]
        forHTTPHeaderField:@"Authorization"];
    [URLRequest setValue:@"Jarvis Voice" forHTTPHeaderField:@"X-OpenRouter-Title"];

    NSUUID *jobID = [NSUUID UUID];
    JVOOpenRouterJob *job = [[JVOOpenRouterJob alloc] init];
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
    __block JVOOpenRouterJob *job = nil;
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
    JVOOpenRouterJob *job = self.jobs[jobID];
    if (job == nil || job.terminal) {
        return;
    }
    NSHTTPURLResponse *HTTPResponse = (NSHTTPURLResponse *)response;
    if (requestError != nil) {
        [self emitState:JVOJobStateFailed message:@"OpenRouter did not return an answer."
             responseID:nil job:job terminal:YES];
        return;
    }
    if (![HTTPResponse isKindOfClass:NSHTTPURLResponse.class] ||
        HTTPResponse.statusCode < 200 || HTTPResponse.statusCode >= 300 ||
        data.length == 0 || data.length > JVOOpenRouterMaximumResponseBytes) {
        NSString *message = nil;
        if (HTTPResponse.statusCode == 401 || HTTPResponse.statusCode == 403) {
            message = @"OpenRouter authentication failed.";
        } else if (HTTPResponse.statusCode == 429) {
            message = @"OpenRouter rate limit reached.";
        } else {
            NSString *providerMessage = [JVOOpenRouterClient
                errorDescriptionFromResponseData:data];
            message = providerMessage.length > 0
                ? [@"OpenRouter request failed: " stringByAppendingString:providerMessage]
                : @"OpenRouter returned an invalid response.";
        }
        [self emitState:JVOJobStateFailed message:message responseID:nil job:job terminal:YES];
        return;
    }
    NSError *parseError = nil;
    NSString *responseID = nil;
    NSString *answer = [JVOOpenRouterClient answerFromResponseData:data
                                                       responseID:&responseID
                                                            error:&parseError];
    if (answer == nil) {
        [self emitState:JVOJobStateFailed
                message:parseError.localizedDescription ?: @"OpenRouter returned an invalid response."
             responseID:nil job:job terminal:YES];
        return;
    }
    [self emitState:JVOJobStateCompleted message:answer responseID:responseID
                job:job terminal:YES];
}

- (void)emitState:(JVOJobState)state
          message:(NSString *)message
       responseID:(NSString *)responseID
              job:(JVOOpenRouterJob *)job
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
