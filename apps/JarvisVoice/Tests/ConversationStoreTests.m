#import <Foundation/Foundation.h>

#import "JVOConversationStore.h"

static void JVOAssert(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

int main(void) {
    @autoreleasepool {
        NSString *suiteName = [@"com.andrej.jarvisvoice.tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
        [defaults setBool:YES forKey:JVOConversationHistoryEnabledDefaultsKey];

        NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory()
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                       isDirectory:YES];
        NSURL *fileURL = [directory URLByAppendingPathComponent:@"history.json"];
        JVOConversationStore *store = [[JVOConversationStore alloc]
            initWithFileURL:fileURL maximumRecords:2 userDefaults:defaults];
        NSUUID *firstID = NSUUID.UUID;
        NSUUID *secondID = NSUUID.UUID;
        NSUUID *thirdID = NSUUID.UUID;
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:1000];

        [store recordRequestID:firstID command:@"first" kind:@"action"
                       provider:JVOProviderCodex
                       model:@"gpt-5.6-luna" timestamp:date];
        [store recordRequestID:secondID command:@"second" kind:@"question"
                       provider:JVOProviderGemini
                       model:@"gemini-3.6-flash" timestamp:[date dateByAddingTimeInterval:1]];
        [store recordRequestID:thirdID command:@"third" kind:@"action"
                       provider:JVOProviderCodex
                       model:@"gpt-5.6-luna" timestamp:[date dateByAddingTimeInterval:2]];
        JVOJobEvent *event = [[JVOJobEvent alloc] initWithState:JVOJobStateCompleted
                                                      threadID:@"thread-2"
                                                       message:@"answer"
                                                      provider:JVOProviderGemini
                                                         model:@"gemini-3.6-flash"
                                                     timestamp:[date dateByAddingTimeInterval:3]];
        [store recordEvent:event requestID:secondID];
        [store recordEvent:event requestID:NSUUID.UUID];

        NSArray<NSDictionary<NSString *, id> *> *records = store.recentRecords;
        JVOAssert(records.count == 2, @"The store must enforce its record bound.");
        JVOAssert([records[0][@"requestID"] isEqualToString:thirdID.UUIDString],
                  @"Newest requests must be returned first.");
        JVOAssert([records[0][@"state"] integerValue] == JVOJobStateStarting,
                  @"An event for an unknown request must not mutate another record.");
        JVOAssert([records[1][@"answer"] isEqualToString:@"answer"],
                  @"Terminal answers must be attached to their request.");
        JVOAssert([records[1][@"threadID"] isEqualToString:@"thread-2"],
                  @"Thread identifiers must persist with an answer.");
        JVOAssert([records[1][@"provider"] isEqualToString:JVOProviderGemini] &&
                      [records[1][@"model"] isEqualToString:@"gemini-3.6-flash"],
                  @"The provider and actual model must persist with the answer.");

        JVOConversationStore *reloaded = [[JVOConversationStore alloc]
            initWithFileURL:fileURL maximumRecords:2 userDefaults:defaults];
        JVOAssert(reloaded.recentRecords.count == 2,
                  @"Conversation records must survive store reconstruction.");

        [reloaded setHistoryEnabled:NO];
        JVOConversationStore *disabledStore = [[JVOConversationStore alloc]
            initWithFileURL:fileURL maximumRecords:2 userDefaults:defaults];
        JVOAssert(disabledStore.recentRecords.count == 0,
                  @"Disabling history must not reload saved records.");
        JVOAssert(![NSFileManager.defaultManager fileExistsAtPath:fileURL.path],
                  @"Disabling history must remove persisted records.");
        JVOAssert(reloaded.recentRecords.count == 0,
                  @"Disabling history at runtime must clear loaded records.");
        [disabledStore recordRequestID:NSUUID.UUID command:@"private" kind:@"question"
                                 provider:JVOProviderGemini
                                 model:@"gemini-3.6-flash" timestamp:NSDate.date];
        JVOAssert(disabledStore.recentRecords.count == 0,
                  @"Disabled history must not record new requests.");
        JVOAssert(![NSFileManager.defaultManager fileExistsAtPath:fileURL.path],
                  @"Disabled history must not create a persistence file.");

        [defaults removePersistentDomainForName:suiteName];
        [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
        puts("ConversationStoreTests: PASS");
    }
    return 0;
}
