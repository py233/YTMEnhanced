#import "YTMULyricsCache.h"
#import <UIKit/UIKit.h>
#import "../Utils/YTMUDigest.h"
#import "../Utils/YTMUPaths.h"

@interface YTMULyricsCache ()
@property (nonatomic, strong) NSCache<NSString *, YTMULyricsResult *> *memoryCache;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
@end

@implementation YTMULyricsCache

+ (instancetype)sharedCache {
    static YTMULyricsCache *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[self alloc] init];
    });
    return cache;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memoryCache = [[NSCache alloc] init];
        // Six providers × a probe round per song writes up to 6 entries;
        // 8 churned constantly. 32 covers a few songs of back-and-forth.
        _memoryCache.countLimit = 32;
        _memoryCache.totalCostLimit = 768 * 1024;
        _ioQueue = dispatch_queue_create("com.ytmultimate.lyrics-cache", DISPATCH_QUEUE_SERIAL);
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(clearMemoryCache)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSUInteger)costForResult:(YTMULyricsResult *)result {
    NSUInteger cost = result.plainLyrics.length * sizeof(unichar);
    for (YTMULyricLine *line in result.lines ?: @[]) cost += line.text.length * sizeof(unichar) + 64;
    for (NSString *line in result.romanizedLineTexts ?: @[]) cost += line.length * sizeof(unichar) + 32;
    for (NSString *line in result.officialTranslatedLines ?: @[]) cost += line.length * sizeof(unichar) + 32;
    cost += result.title.length * sizeof(unichar) + result.artists.description.length * sizeof(unichar);
    return MAX((NSUInteger)1024, cost);
}

- (void)clearMemoryCache {
    [self.memoryCache removeAllObjects];
    YTMULyricsLog(@"lyrics memory cache cleared");
}

static NSMutableSet<NSString *> *YTMULyricsVideoKeyedSources(void) {
    static NSMutableSet<NSString *> *sources;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ sources = [NSMutableSet set]; });
    return sources;
}

+ (void)registerVideoKeyedSource:(NSString *)source {
    if (!source.length) return;
    @synchronized (YTMULyricsVideoKeyedSources()) {
        [YTMULyricsVideoKeyedSources() addObject:source];
    }
}

+ (NSString *)cacheKeyForInfo:(YTMULyricsSearchInfo *)info source:(NSString *)source {
    BOOL videoKeyed = NO;
    @synchronized (YTMULyricsVideoKeyedSources()) {
        videoKeyed = info.videoId.length && source.length && [YTMULyricsVideoKeyedSources() containsObject:source];
    }
    if (videoKeyed) return [NSString stringWithFormat:@"lyrics-v10::%@::video::%@", source, info.videoId];
    NSString *signature = [@[source ?: @"",
                             info.videoId ?: @"",
                             YTMULyricsCompactString(info.title ?: @""),
                             YTMULyricsCompactString(info.artist ?: @""),
                             @((NSInteger)llround(info.duration ?: 0)).stringValue] componentsJoinedByString:@"::"];
    // v9: lines carry word timings (NetEase yrc, TTML), which older entries lack.
    // v10: NetEase drops credit-only lyrics and ranks the song above its
    // remixes and covers, which v9 entries were picked without.
    return [NSString stringWithFormat:@"lyrics-v10::%@", signature];
}

- (NSString *)cacheDirectory {
    return YTMUCachesSubdirectory(@"Lyrics");
}

// The video a key was made for: both shapes above carry it right after the
// source ("lyrics-v10::<source>::video::<id>" and
// "lyrics-v10::<source>::<id>::<title>::…"), and neither a source name nor
// a video id contains "::".
static NSString *YTMULyricsCacheVideoIdForKey(NSString *key) {
    NSArray<NSString *> *parts = [key componentsSeparatedByString:@"::"];
    if (parts.count >= 4 && [parts[2] isEqualToString:@"video"]) return parts[3];
    return parts.count >= 3 ? parts[2] : @"";
}

// Which keys were stored for a video, so one song's lyrics can be dropped
// without knowing every title it was looked up under (raw, canonical, the
// AI's and YouTube Music's localized names). One plist of keys per video.
- (NSString *)indexDirectory {
    return YTMUCachesSubdirectory(@"LyricsIndex");
}

- (NSString *)indexPathForVideoId:(NSString *)videoId {
    return [[self indexDirectory] stringByAppendingPathComponent:[YTMUSHA1Hex(videoId) stringByAppendingString:@".plist"]];
}

// On the I/O queue.
- (void)indexKey:(NSString *)key {
    NSString *videoId = YTMULyricsCacheVideoIdForKey(key);
    if (!videoId.length) return;
    NSString *path = [self indexPathForVideoId:videoId];
    NSArray *existing = [NSArray arrayWithContentsOfFile:path];
    if ([existing containsObject:key]) return;
    NSMutableArray *keys = [existing isKindOfClass:[NSArray class]] ? [existing mutableCopy] : [NSMutableArray array];
    [keys addObject:key];
    [[NSFileManager defaultManager] createDirectoryAtPath:[self indexDirectory] withIntermediateDirectories:YES attributes:nil error:nil];
    [keys writeToFile:path atomically:YES];
}

- (NSUInteger)removeEntriesForVideoId:(NSString *)videoId keys:(NSArray<NSString *> *)keys {
    if (!videoId.length) return 0;
    NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSetWithArray:keys ?: @[]];
    __block NSUInteger removed = 0;
    dispatch_sync(self.ioQueue, ^{
        NSString *indexPath = [self indexPathForVideoId:videoId];
        NSArray *indexed = [NSArray arrayWithContentsOfFile:indexPath];
        if ([indexed isKindOfClass:[NSArray class]]) {
            for (id key in indexed) if ([key isKindOfClass:[NSString class]]) [all addObject:key];
        }
        for (NSString *key in all) {
            [self.memoryCache removeObjectForKey:key];
            if ([[NSFileManager defaultManager] removeItemAtPath:[self filePathForKey:key] error:nil]) removed++;
        }
        [[NSFileManager defaultManager] removeItemAtPath:indexPath error:nil];
    });
    YTMULyricsLog(@"lyrics cache removed videoId=%@ entries=%lu", videoId, (unsigned long)removed);
    return removed;
}

- (NSString *)filePathForKey:(NSString *)key {
    return [[self cacheDirectory] stringByAppendingPathComponent:[YTMUSHA1Hex(key) stringByAppendingString:@".bin"]];
}

- (void)ensureCacheDirectory {
    [[NSFileManager defaultManager] createDirectoryAtPath:[self cacheDirectory]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

- (YTMULyricsResult *)resultForKey:(NSString *)key {
    if (!key.length) return nil;
    YTMULyricsResult *memory = [self.memoryCache objectForKey:key];
    if (memory) return memory;

    NSData *data = [NSData dataWithContentsOfFile:[self filePathForKey:key]];
    if (!data) return nil;

    NSError *error = nil;
    NSSet *classes = [NSSet setWithObjects:
                      [YTMULyricsResult class],
                      [YTMULyricLine class],
                      [YTMULyricWord class],
                      [NSArray class],
                      [NSString class],
                      [NSNumber class],
                      nil];
    YTMULyricsResult *result = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:data error:&error];
    if (!result || error) {
        YTMULyricsLog(@"lyrics cache read failed key=%@ error=%@", key, error.localizedDescription ?: @"<unknown>");
        return nil;
    }
    [self.memoryCache setObject:result forKey:key cost:[self costForResult:result]];
    return result;
}

- (void)storeResult:(YTMULyricsResult *)result forKey:(NSString *)key {
    if (!key.length || !result.hasText) return;
    // Snapshot now: the caller keeps mutating its instance (the manager sets
    // `title` on a re-pass hit, decorates romanization, …) while the archive
    // below runs on the I/O queue. Both the memory entry and the file hold
    // the frozen copy.
    YTMULyricsResult *frozen = [result copy];
    if (frozen.wordTimingsSource.length) {
        // Words borrowed from another source are not this source's: the
        // entry keeps what the source served, and the borrowing is redone.
        for (YTMULyricLine *line in frozen.lines) line.words = @[];
        frozen.wordTimingsSource = @"";
    }
    [self.memoryCache setObject:frozen forKey:key cost:[self costForResult:frozen]];
    dispatch_async(self.ioQueue, ^{
        [self ensureCacheDirectory];
        NSError *error = nil;
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:frozen requiringSecureCoding:YES error:&error];
        if (data && !error && [data writeToFile:[self filePathForKey:key] atomically:YES]) [self indexKey:key];
    });
}

- (NSUInteger)clearAll {
    [self.memoryCache removeAllObjects];
    __block NSUInteger count = 0;
    // After any pending write, so nothing lands right after the wipe.
    dispatch_sync(self.ioQueue, ^{
        NSString *dir = [self cacheDirectory];
        NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *file in files) {
            NSString *path = [dir stringByAppendingPathComponent:file];
            if ([[NSFileManager defaultManager] removeItemAtPath:path error:nil]) count++;
        }
        [[NSFileManager defaultManager] removeItemAtPath:[self indexDirectory] error:nil];
    });
    return count;
}

@end
