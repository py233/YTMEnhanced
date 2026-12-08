#import "YTMUUnisonProvider.h"
#import "../YTMULRCParser.h"
#import "../YTMUWordLyrics.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMURefusalBackoff.h"

#define YTMU_UNISON_STRINGIFY2(x) #x
#define YTMU_UNISON_STRINGIFY(x) YTMU_UNISON_STRINGIFY2(x)
#ifdef TWEAK_VERSION
static NSString *const YTMUUnisonClientVersion = @YTMU_UNISON_STRINGIFY(TWEAK_VERSION);
#else
static NSString *const YTMUUnisonClientVersion = @"dev";
#endif

// A 429 is a rate limit, not "not here": it is reported as an error, so the
// health record sees it, and nothing more is asked for
// its Retry-After (60 s when there is none), doubled per 429 in a row, 10 min
// at most. It used to read as "no match", which hid a limit behind misses.
static const NSTimeInterval YTMUUnisonDefaultBackoff = 60;
static const NSTimeInterval YTMUUnisonMaxBackoff = 10 * 60;

static NSError *YTMUUnisonHTTPError(NSInteger status) {
    return [NSError errorWithDomain:@"YTMUUnison" code:status userInfo:@{
        NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)status]
    }];
}

@interface YTMUUnisonProvider ()
@property (nonatomic, strong, readonly) YTMURefusalBackoff *backoff;
@end

@implementation YTMUUnisonProvider

- (instancetype)init {
    self = [super init];
    if (self) {
        _endpointBaseURL = @"https://unison.betterlyrics.org";
        _backoff = [[YTMURefusalBackoff alloc] initWithBase:YTMUUnisonDefaultBackoff max:YTMUUnisonMaxBackoff];
    }
    return self;
}

- (NSString *)providerName {
    return YTMULyricsSourceUnison;
}

- (BOOL)providesWordTimings {
    return YES;
}

static NSString *YTMUUnisonString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

- (YTMULyricsResult *)resultFromData:(NSDictionary *)data info:(YTMULyricsSearchInfo *)info {
    NSString *format = YTMUUnisonString(data[@"format"]).lowercaseString;
    NSString *lyrics = YTMUUnisonString(data[@"lyrics"]);
    if (!lyrics.length) return nil;
    YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
    result.sourceName = [self providerName];
    NSArray<NSString *> *plainLines = @[];
    if ([format isEqualToString:@"ttml"]) {
        NSArray<NSString *> *untimed = nil;
        result.lines = YTMUWordLyricsLinesFromTTML(lyrics, &untimed);
        plainLines = untimed ?: @[];
    } else if ([format isEqualToString:@"lrc"]) {
        result.lines = [YTMULRCParser parseLRC:lyrics];
        if (!result.lines.count) plainLines = [YTMULRCParser plainLinesFromLyrics:lyrics];
    } else {
        plainLines = [YTMULRCParser plainLinesFromLyrics:lyrics];
    }
    if (result.lines.count) {
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        for (YTMULyricLine *line in result.lines) if (line.text.length) [texts addObject:line.text];
        plainLines = texts;
    }
    result.plainLyrics = [plainLines componentsJoinedByString:@"\n"];
    // An entry for this very video is this song whatever its metadata calls
    // it; one found by song and artist is checked against them like any other.
    NSString *videoId = YTMUUnisonString(data[@"videoId"]);
    BOOL sameVideo = info.videoId.length && [videoId isEqualToString:info.videoId];
    NSString *song = YTMUUnisonString(data[@"song"]);
    NSString *artist = YTMUUnisonString(data[@"artist"]);
    result.title = sameVideo || !song.length ? (info.title ?: @"") : song;
    if (sameVideo || !artist.length) {
        result.artists = info.artist.length ? @[info.artist] : @[];
    } else {
        result.artists = YTMULyricsSplitArtists(artist, nil);
    }
    result.duration = info.duration;
    return result.hasText ? result : nil;
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    NSString *title = YTMULyricsStripSearchNoise(info.title ?: @"");
    if (!info.videoId.length && !(title.length && info.artist.length)) {
        completion(nil, nil);
        return;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    void (^add)(NSString *, NSString *) = ^(NSString *key, NSString *value) {
        if (value.length) [parts addObject:[NSString stringWithFormat:@"%@=%@", key, YTMULyricsEncodeQuery(value)]];
    };
    add(@"v", info.videoId);
    add(@"song", title);
    add(@"artist", info.artist);
    add(@"album", info.album);
    if (info.duration > 0) add(@"duration", [NSString stringWithFormat:@"%ld", (long)llround(info.duration)]);
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/lyrics?%@", self.endpointBaseURL, [parts componentsJoinedByString:@"&"]]];
    if (self.backoff.isPaused) {
        completion(nil, YTMUUnisonHTTPError(429));
        return;
    }
    if (!url) {
        completion(nil, nil);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 8.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:[@"YTMEnhanced/" stringByAppendingString:YTMUUnisonClientVersion] forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status == 429) {
            NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMULyricsRetryAfter(response, YTMUUnisonDefaultBackoff, YTMUUnisonMaxBackoff)];
            if (wait > 0) YTMULyricsLog(@"unison answered HTTP 429 — quiet for %.0f s", wait);
            completion(nil, YTMUUnisonHTTPError(status));
            return;
        }
        if (status < 200 || (status >= 300 && !(status == 404))) {
            completion(nil, YTMUUnisonHTTPError(status));
            return;
        }
        [self.backoff noteAnswered];
        // 404: not in the database.
        if (status == 404) {
            completion(nil, nil);
            return;
        }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *payload = [json isKindOfClass:[NSDictionary class]] ? json : nil;
        id body = payload[@"data"];
        // Unison's limiter answers 429 with {success:false, error:"Rate limited…"}
        // (src/utils/read-rate-limit.ts) and its submit routes use code
        // RATE_LIMITED; either one inside a 200 is a limit too, not a miss.
        NSString *errorText = [payload[@"error"] isKindOfClass:[NSString class]] ? payload[@"error"] : @"";
        if ([YTMUUnisonString(payload[@"code"]) isEqualToString:@"RATE_LIMITED"] || [errorText.lowercaseString containsString:@"rate limit"]) {
            NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMUUnisonDefaultBackoff];
            if (wait > 0) YTMULyricsLog(@"unison answered rate limited (HTTP %ld) — quiet for %.0f s", (long)status, wait);
            completion(nil, YTMUUnisonHTTPError(429));
            return;
        }
        if (![payload[@"success"] boolValue] || ![body isKindOfClass:[NSDictionary class]]) {
            completion(nil, nil);
            return;
        }
        YTMULyricsResult *result = [self resultFromData:body info:info];
        YTMULyricsLog(@"Unison %@ videoId=%@ lines=%lu words=%d",
                      result ? @"match" : @"empty entry", info.videoId,
                      (unsigned long)result.lines.count, result.hasWordTimings);
        completion(result, nil);
    }] resume];
}

@end
