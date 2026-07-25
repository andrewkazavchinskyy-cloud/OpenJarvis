#import <Foundation/Foundation.h>

#import "JVOOpenRouterClient.h"

@interface JVOOpenRouterClient (Testing)
+ (nullable NSString *)answerFromResponseData:(NSData *)data
                                   responseID:(NSString * _Nullable * _Nullable)responseID
                                        error:(NSError **)error;
+ (nullable NSString *)errorDescriptionFromResponseData:(NSData *)data;
+ (nullable NSArray<NSString *> *)modelIdentifiersFromResponseData:(NSData *)data
                                                              error:(NSError **)error;
@end

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static NSData *JVOJSONData(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    JVOAssert(data != nil, @"Fixture serialization must succeed.");
    return data;
}

static void TestStringAndMultipartAnswers(void) {
    for (NSDictionary *fixture in @[
             @{
                 @"id" : @"chat_string",
                 @"choices" : @[@{
                     @"finish_reason" : @"stop",
                     @"message" : @{@"content" : @"Direct answer."},
                 }],
             },
             @{
                 @"id" : @"chat_parts",
                 @"choices" : @[@{
                     @"finish_reason" : @"stop",
                     @"message" : @{@"content" : @[
                         @{@"type" : @"text", @"text" : @"First."},
                         @{@"type" : @"output_text", @"text" : @"Second."},
                     ]},
                 }],
             },
         ]) {
        NSString *responseID = nil;
        NSError *error = nil;
        NSString *answer = [JVOOpenRouterClient
            answerFromResponseData:JVOJSONData(fixture)
                       responseID:&responseID
                            error:&error];
        NSString *expected = [responseID isEqualToString:@"chat_string"]
            ? @"Direct answer." : @"First. Second.";
        JVOAssert(error == nil && [answer isEqualToString:expected],
                  @"OpenRouter normalized and multipart answers must parse.");
    }
}

static void TestOutputLimitAndErrorsRemainVisible(void) {
    NSError *error = nil;
    NSString *answer = [JVOOpenRouterClient answerFromResponseData:JVOJSONData(@{
        @"choices" : @[@{
            @"finish_reason" : @"length",
            @"message" : @{@"content" : @""},
        }],
    }) responseID:nil error:&error];
    JVOAssert(answer == nil && [error.localizedDescription containsString:@"output limit"],
              @"A reasoning model that exhausts its output budget must be diagnosable.");
    NSString *providerError = [JVOOpenRouterClient errorDescriptionFromResponseData:
        JVOJSONData(@{@"error" : @{@"message" : @"Model unavailable"}})];
    JVOAssert([providerError isEqualToString:@"Model unavailable"],
              @"OpenRouter provider errors must remain visible.");
}

static void TestModelCatalogParsing(void) {
    NSError *error = nil;
    NSArray<NSString *> *models = [JVOOpenRouterClient
        modelIdentifiersFromResponseData:JVOJSONData(@{
            @"data" : @[
                @{@"id" : @"openai/gpt-5.2"},
                @{@"id" : @"anthropic/claude-opus-5-fast"},
                @{@"id" : @"openai/gpt-5.2"},
                @{@"name" : @"missing id"},
            ],
        }) error:&error];
    JVOAssert(error == nil && models.count == 2 &&
                  [models containsObject:@"openai/gpt-5.2"] &&
                  [models containsObject:@"anthropic/claude-opus-5-fast"],
              @"The live model catalog must deduplicate and preserve model IDs.");
    JVOAssert([JVOOpenRouterClient modelIdentifiersFromResponseData:JVOJSONData(@{})
                                                              error:&error] == nil,
              @"Malformed model catalogs must fail closed.");
}

int main(void) {
    @autoreleasepool {
        TestStringAndMultipartAnswers();
        TestOutputLimitAndErrorsRemainVisible();
        TestModelCatalogParsing();
        puts("OpenRouterTests: PASS");
    }
    return 0;
}
