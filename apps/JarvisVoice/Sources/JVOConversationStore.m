#import "JVOConversationStore.h"

NSString *const JVOConversationHistoryEnabledDefaultsKey = @"JVOConversationHistoryEnabled";
NSNotificationName const JVOConversationStoreDidChangeNotification =
    @"JVOConversationStoreDidChangeNotification";

static const NSUInteger JVODefaultMaximumConversationRecords = 100;
static const NSUInteger JVOMaximumStoredCommandCharacters = 8000;
static const NSUInteger JVOMaximumStoredAnswerCharacters = 20000;

@interface JVOConversationStore ()
@property(nonatomic, strong) NSURL *fileURL;
@property(nonatomic) NSUInteger maximumRecords;
@property(nonatomic, strong) NSUserDefaults *userDefaults;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *records;
@end

@implementation JVOConversationStore

+ (instancetype)defaultStore {
    static JVOConversationStore *store;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *applicationSupportURL = [NSFileManager.defaultManager
            URLForDirectory:NSApplicationSupportDirectory
                   inDomain:NSUserDomainMask
          appropriateForURL:nil
                     create:NO
                      error:nil];
        NSURL *directoryURL = [applicationSupportURL
            URLByAppendingPathComponent:@"JarvisVoice" isDirectory:YES];
        store = [[self alloc]
            initWithFileURL:[directoryURL
                URLByAppendingPathComponent:@"conversations.json"]
             maximumRecords:JVODefaultMaximumConversationRecords];
    });
    return store;
}

- (instancetype)initWithFileURL:(NSURL *)fileURL maximumRecords:(NSUInteger)maximumRecords {
    return [self initWithFileURL:fileURL
                 maximumRecords:maximumRecords
                   userDefaults:NSUserDefaults.standardUserDefaults];
}

- (instancetype)initWithFileURL:(NSURL *)fileURL
                 maximumRecords:(NSUInteger)maximumRecords
                   userDefaults:(NSUserDefaults *)userDefaults {
    NSParameterAssert(fileURL.isFileURL);
    NSParameterAssert(userDefaults != nil);
    self = [super init];
    if (self) {
        _fileURL = fileURL;
        _maximumRecords = MAX((NSUInteger)1, maximumRecords);
        _userDefaults = userDefaults;
        _queue = dispatch_queue_create("com.andrej.jarvisvoice.conversation-store",
                                       DISPATCH_QUEUE_SERIAL);
        _records = [NSMutableArray array];
        if ([userDefaults boolForKey:JVOConversationHistoryEnabledDefaultsKey]) {
            [self loadRecords];
        } else {
            [NSFileManager.defaultManager removeItemAtURL:fileURL error:nil];
        }
    }
    return self;
}

- (void)recordRequestID:(NSUUID *)requestID
                command:(NSString *)command
                   kind:(NSString *)kind
               provider:(NSString *)provider
                  model:(NSString *)model
              timestamp:(NSDate *)timestamp {
    if (![self.userDefaults boolForKey:JVOConversationHistoryEnabledDefaultsKey]) {
        return;
    }
    NSString *boundedCommand = command.length > JVOMaximumStoredCommandCharacters
        ? [command substringToIndex:JVOMaximumStoredCommandCharacters] : command;
    dispatch_async(self.queue, ^{
        NSMutableDictionary<NSString *, id> *record = [@{
            @"requestID" : requestID.UUIDString,
            @"command" : boundedCommand,
            @"kind" : kind,
            @"provider" : provider,
            @"model" : model,
            @"state" : @(JVOJobStateStarting),
            @"createdAt" : timestamp,
            @"updatedAt" : timestamp,
        } mutableCopy];
        [self.records addObject:record];
        while (self.records.count > self.maximumRecords) {
            [self.records removeObjectAtIndex:0];
        }
        [self persistRecords];
        [self postChange];
    });
}
- (void)setHistoryEnabled:(BOOL)enabled {
    [self.userDefaults setBool:enabled forKey:JVOConversationHistoryEnabledDefaultsKey];
    if (!enabled) {
        [self clearHistory];
    }
}


- (void)recordEvent:(JVOJobEvent *)event requestID:(NSUUID *)requestID {
    dispatch_async(self.queue, ^{
        NSString *requestIDString = requestID.UUIDString;
        NSMutableDictionary<NSString *, id> *record = nil;
        for (NSMutableDictionary<NSString *, id> *candidate in self.records.reverseObjectEnumerator) {
            if ([candidate[@"requestID"] isEqualToString:requestIDString]) {
                record = candidate;
                break;
            }
        }
        if (record == nil) {
            return;
        }
        record[@"state"] = @(event.state);
        record[@"updatedAt"] = event.timestamp;
        if (event.provider.length > 0) {
            record[@"provider"] = event.provider;
        }
        if (event.model.length > 0) {
            record[@"model"] = event.model;
        }
        if (event.threadID.length > 0) {
            record[@"threadID"] = event.threadID.length > 256
                ? [event.threadID substringToIndex:256] : event.threadID;
        }
        if (event.message.length > 0) {
            record[@"answer"] = event.message.length > JVOMaximumStoredAnswerCharacters
                ? [event.message substringToIndex:JVOMaximumStoredAnswerCharacters]
                : event.message;
        }
        [self persistRecords];
        [self postChange];
    });
}

- (NSArray<NSDictionary<NSString *, id> *> *)recentRecords {
    __block NSArray<NSDictionary<NSString *, id> *> *result = nil;
    dispatch_sync(self.queue, ^{
        NSMutableArray *copies = [NSMutableArray arrayWithCapacity:self.records.count];
        for (NSDictionary *record in self.records.reverseObjectEnumerator) {
            [copies addObject:[record copy]];
        }
        result = [copies copy];
    });
    return result;
}

- (void)clearHistory {
    dispatch_async(self.queue, ^{
        [self.records removeAllObjects];
        [NSFileManager.defaultManager removeItemAtURL:self.fileURL error:nil];
        [self postChange];
    });
}

- (void)loadRecords {
    NSData *data = [NSData dataWithContentsOfURL:self.fileURL
                                        options:NSDataReadingMappedIfSafe
                                          error:nil];
    NSArray *serialized = data.length > 0
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![serialized isKindOfClass:NSArray.class]) {
        return;
    }
    NSUInteger start = serialized.count > self.maximumRecords
        ? serialized.count - self.maximumRecords : 0;
    for (NSUInteger index = start; index < serialized.count; index++) {
        NSDictionary *value = [serialized[index] isKindOfClass:NSDictionary.class]
            ? serialized[index] : nil;
        if (![value[@"requestID"] isKindOfClass:NSString.class] ||
            ![value[@"command"] isKindOfClass:NSString.class] ||
            ![value[@"createdAt"] isKindOfClass:NSNumber.class] ||
            ![value[@"updatedAt"] isKindOfClass:NSNumber.class]) {
            continue;
        }
        NSMutableDictionary *record = [value mutableCopy];
        record[@"createdAt"] = [NSDate dateWithTimeIntervalSince1970:
            [value[@"createdAt"] doubleValue]];
        record[@"updatedAt"] = [NSDate dateWithTimeIntervalSince1970:
            [value[@"updatedAt"] doubleValue]];
        [self.records addObject:record];
    }
}

- (void)persistRecords {
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:self.records.count];
    for (NSDictionary *record in self.records) {
        NSMutableDictionary *value = [record mutableCopy];
        value[@"createdAt"] = @([record[@"createdAt"] timeIntervalSince1970]);
        value[@"updatedAt"] = @([record[@"updatedAt"] timeIntervalSince1970]);
        [serialized addObject:value];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:serialized options:0 error:nil];
    if (data == nil) {
        return;
    }
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *directoryURL = self.fileURL.URLByDeletingLastPathComponent;
    [fileManager createDirectoryAtURL:directoryURL
          withIntermediateDirectories:YES
                           attributes:@{NSFilePosixPermissions : @0700}
                                error:nil];
    [fileManager setAttributes:@{NSFilePosixPermissions : @0700}
                  ofItemAtPath:directoryURL.path
                         error:nil];
    [data writeToURL:self.fileURL options:NSDataWritingAtomic error:nil];
    [fileManager setAttributes:@{NSFilePosixPermissions : @0600}
                  ofItemAtPath:self.fileURL.path
                         error:nil];
}

- (void)postChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:JVOConversationStoreDidChangeNotification object:self];
    });
}

@end
