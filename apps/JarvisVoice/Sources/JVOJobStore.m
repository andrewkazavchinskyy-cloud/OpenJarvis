#import "JVOJobStore.h"

static const NSUInteger JVOThreadIDMaximumLength = 256;
static const NSUInteger JVODefaultMaximumJobs = 100;

@interface JVOJobStore ()
@property(nonatomic, strong) NSURL *fileURL;
@property(nonatomic) NSUInteger maximumJobs;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *records;
@end

@implementation JVOJobStore

+ (instancetype)defaultStore {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *applicationSupportURL = [fileManager URLForDirectory:NSApplicationSupportDirectory
                                                       inDomain:NSUserDomainMask
                                              appropriateForURL:nil
                                                         create:NO
                                                          error:nil];
    NSURL *directoryURL = [applicationSupportURL URLByAppendingPathComponent:@"JarvisVoice" isDirectory:YES];
    NSURL *fileURL = [directoryURL URLByAppendingPathComponent:@"jobs.json" isDirectory:NO];
    return [[self alloc] initWithFileURL:fileURL maximumJobs:JVODefaultMaximumJobs];
}

- (instancetype)initWithFileURL:(NSURL *)fileURL maximumJobs:(NSUInteger)maximumJobs {
    self = [super init];
    if (self) {
        _fileURL = fileURL;
        _maximumJobs = MAX((NSUInteger)1, maximumJobs);
        _queue = dispatch_queue_create("org.openjarvis.JarvisVoice.job-store", DISPATCH_QUEUE_SERIAL);
        _records = [NSMutableArray array];
        [self loadRecords];
    }
    return self;
}

- (void)recordJobID:(NSUUID *)jobID
              state:(JVOJobState)state
           threadID:(NSString *)threadID
          timestamp:(NSDate *)timestamp {
    dispatch_sync(self.queue, ^{
        NSString *jobIDString = jobID.UUIDString;
        NSUInteger existingIndex = [self.records indexOfObjectPassingTest:^BOOL(NSDictionary<NSString *, id> *record,
                                                                                NSUInteger index,
                                                                                BOOL *stop) {
            (void)index;
            BOOL matches = [record[@"jobID"] isEqualToString:jobIDString];
            if (matches) {
                *stop = YES;
            }
            return matches;
        }];

        NSMutableDictionary<NSString *, id> *record;
        if (existingIndex == NSNotFound) {
            record = [@{
                @"jobID": jobIDString,
                @"createdAt": timestamp,
            } mutableCopy];
        } else {
            record = self.records[existingIndex];
            [self.records removeObjectAtIndex:existingIndex];
        }

        record[@"state"] = @(state);
        record[@"updatedAt"] = timestamp;
        NSString *boundedThreadID = [self boundedThreadID:threadID];
        if (boundedThreadID != nil) {
            record[@"threadID"] = boundedThreadID;
        }
        [self.records addObject:record];

        while (self.records.count > self.maximumJobs) {
            [self.records removeObjectAtIndex:0];
        }
        [self persistRecords];
    });
}

- (NSArray<NSDictionary<NSString *, id> *> *)recentJobs {
    __block NSArray<NSDictionary<NSString *, id> *> *result;
    dispatch_sync(self.queue, ^{
        NSMutableArray<NSDictionary<NSString *, id> *> *copies =
            [NSMutableArray arrayWithCapacity:self.records.count];
        for (NSDictionary<NSString *, id> *record in self.records.reverseObjectEnumerator) {
            [copies addObject:[record copy]];
        }
        result = [copies copy];
    });
    return result;
}

- (NSString *)boundedThreadID:(NSString *)threadID {
    if (threadID.length == 0) {
        return nil;
    }
    if (threadID.length <= JVOThreadIDMaximumLength) {
        return threadID;
    }
    return [threadID substringToIndex:JVOThreadIDMaximumLength];
}

- (void)loadRecords {
    NSData *data = [NSData dataWithContentsOfURL:self.fileURL options:NSDataReadingMappedIfSafe error:nil];
    if (data.length == 0) {
        return;
    }

    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![object isKindOfClass:NSArray.class]) {
        return;
    }

    NSArray *serializedRecords = object;
    NSUInteger start = serializedRecords.count > self.maximumJobs
        ? serializedRecords.count - self.maximumJobs
        : 0;
    for (NSUInteger index = start; index < serializedRecords.count; index++) {
        id value = serializedRecords[index];
        if (![value isKindOfClass:NSDictionary.class]) {
            continue;
        }
        NSDictionary *serialized = value;
        NSString *jobID = [serialized[@"jobID"] isKindOfClass:NSString.class] ? serialized[@"jobID"] : nil;
        NSNumber *state = [serialized[@"state"] isKindOfClass:NSNumber.class] ? serialized[@"state"] : nil;
        NSNumber *createdAt = [serialized[@"createdAt"] isKindOfClass:NSNumber.class] ? serialized[@"createdAt"] : nil;
        NSNumber *updatedAt = [serialized[@"updatedAt"] isKindOfClass:NSNumber.class] ? serialized[@"updatedAt"] : nil;
        if (jobID.length == 0 || state == nil || createdAt == nil || updatedAt == nil) {
            continue;
        }

        NSMutableDictionary<NSString *, id> *record = [@{
            @"jobID": jobID,
            @"state": state,
            @"createdAt": [NSDate dateWithTimeIntervalSince1970:createdAt.doubleValue],
            @"updatedAt": [NSDate dateWithTimeIntervalSince1970:updatedAt.doubleValue],
        } mutableCopy];
        NSString *threadID = [serialized[@"threadID"] isKindOfClass:NSString.class] ? serialized[@"threadID"] : nil;
        NSString *boundedThreadID = [self boundedThreadID:threadID];
        if (boundedThreadID != nil) {
            record[@"threadID"] = boundedThreadID;
        }
        [self.records addObject:record];
    }
}

- (void)persistRecords {
    NSMutableArray<NSDictionary<NSString *, id> *> *serializedRecords =
        [NSMutableArray arrayWithCapacity:self.records.count];
    for (NSDictionary<NSString *, id> *record in self.records) {
        NSMutableDictionary<NSString *, id> *serialized = [record mutableCopy];
        NSDate *createdAt = record[@"createdAt"];
        NSDate *updatedAt = record[@"updatedAt"];
        serialized[@"createdAt"] = @(createdAt.timeIntervalSince1970);
        serialized[@"updatedAt"] = @(updatedAt.timeIntervalSince1970);
        [serializedRecords addObject:serialized];
    }

    NSData *data = [NSJSONSerialization dataWithJSONObject:serializedRecords options:0 error:nil];
    if (data == nil) {
        return;
    }
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *directoryURL = self.fileURL.URLByDeletingLastPathComponent;
    NSDictionary *directoryAttributes = @{NSFilePosixPermissions : @0700};
    [fileManager createDirectoryAtURL:directoryURL
          withIntermediateDirectories:YES
                           attributes:directoryAttributes
                                error:nil];
    [fileManager setAttributes:directoryAttributes
                  ofItemAtPath:directoryURL.path
                         error:nil];
    [data writeToURL:self.fileURL options:NSDataWritingAtomic error:nil];
    [fileManager setAttributes:@{NSFilePosixPermissions : @0600}
                  ofItemAtPath:self.fileURL.path
                         error:nil];
}

@end
