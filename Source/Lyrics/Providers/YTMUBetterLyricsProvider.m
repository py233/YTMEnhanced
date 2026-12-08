#import "YTMUBetterLyricsProvider.h"
#import "../YTMUWordLyrics.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMURefusalBackoff.h"

#define YTMU_BL_STRINGIFY2(x) #x
#define YTMU_BL_STRINGIFY(x) YTMU_BL_STRINGIFY2(x)
#ifdef TWEAK_VERSION
static NSString *const YTMUBetterLyricsClientVersion = @YTMU_BL_STRINGIFY(TWEAK_VERSION);
#else
static NSString *const YTMUBetterLyricsClientVersion = @"dev";
#endif

// A 429 is a rate limit, not "not here": it is reported as an error, so the
// health record sees it, and nothing more is asked for
// its Retry-After (60 s when there is none), doubled per 429 in a row, 10 min
// at most. It used to read as "no match", which hid a limit behind misses.
static const NSTimeInterval YTMUBetterLyricsDefaultBackoff = 60;
static const NSTimeInterval YTMUBetterLyricsMaxBackoff = 10 * 60;

static NSError *YTMUBetterLyricsHTTPError(NSInteger status) {
    return [NSError errorWithDomain:@"YTMUBetterLyrics" code:status userInfo:@{
        NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)status]
    }];
}

@interface YTMUBetterLyricsProvider ()
@property (nonatomic, strong, readonly) YTMURefusalBackoff *backoff;
@end

@implementation YTMUBetterLyricsProvider

- (instancetype)init {
    self = [super init];
    if (self) {
        _endpointBaseURL = @"https://api.betterlyrics.org";
        _backoff = [[YTMURefusalBackoff alloc] initWithBase:YTMUBetterLyricsDefaultBackoff max:YTMUBetterLyricsMaxBackoff];
    }
    return self;
}

- (NSString *)providerName {
    return YTMULyricsSourceBetterLyrics;
}

- (BOOL)providesWordTimings {
    return YES;
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    NSString *title = YTMULyricsStripSearchNoise(info.title ?: @"");
    if (!title.length) {
        completion(nil, nil);
        return;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    void (^add)(NSString *, NSString *) = ^(NSString *key, NSString *value) {
        if (value.length) [parts addObject:[NSString stringWithFormat:@"%@=%@", key, YTMULyricsEncodeQuery(value)]];
    };
    add(@"s", title);
    add(@"a", info.artist);
    add(@"al", info.album);
    if (info.duration > 0) add(@"d", [NSString stringWithFormat:@"%ld", (long)llround(info.duration)]);
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/getLyrics?%@", self.endpointBaseURL, [parts componentsJoinedByString:@"&"]]];
    if (self.backoff.isPaused) {
        completion(nil, YTMUBetterLyricsHTTPError(429));
        return;
    }
    if (!url) {
        completion(nil, nil);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 8.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:[@"YTMEnhanced/" stringByAppendingString:YTMUBetterLyricsClientVersion] forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status == 429) {
            NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMULyricsRetryAfter(response, YTMUBetterLyricsDefaultBackoff, YTMUBetterLyricsMaxBackoff)];
            if (wait > 0) YTMULyricsLog(@"betterlyrics answered HTTP 429 — quiet for %.0f s", wait);
            completion(nil, YTMUBetterLyricsHTTPError(status));
            return;
        }
        if (status < 200 || (status >= 300 && !(status == 401 || status == 404))) {
            completion(nil, YTMUBetterLyricsHTTPError(status));
            return;
        }
        [self.backoff noteAnswered];
        // 401: not in its cache, and finding it needs an API key. 404: none.
        // Both just mean "not from here".
        if (status == 401 || status == 404) {
            completion(nil, nil);
            return;
        }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSString *ttml = [json isKindOfClass:[NSDictionary class]] && [json[@"ttml"] isKindOfClass:[NSString class]] ? json[@"ttml"] : @"";
        NSArray<YTMULyricLine *> *lines = YTMUWordLyricsLinesFromTTML(ttml, NULL);
        if (!lines.count) {
            completion(nil, nil);
            return;
        }
        YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
        result.sourceName = [self providerName];
        // It matched on title, artist and length itself; it does not say
        // what it matched, so the song is the one we asked for.
        result.title = info.title ?: @"";
        result.artists = info.artist.length ? @[info.artist] : @[];
        result.lines = lines;
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        for (YTMULyricLine *line in lines) if (line.text.length) [texts addObject:line.text];
        result.plainLyrics = [texts componentsJoinedByString:@"\n"];
        result.duration = info.duration;
        YTMULyricsLog(@"BetterLyrics match title=%@ lines=%lu words=%d", title, (unsigned long)lines.count, result.hasWordTimings);
        completion(result, nil);
    }] resume];
}

@end
