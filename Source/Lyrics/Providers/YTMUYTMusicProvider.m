#import "YTMUYTMusicProvider.h"
#import "../YTMULRCParser.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMUStaleConnectionRetry.h"

// InnerTube client identities and the one English sentinel string the
// lyrics browse endpoint returns for tracks without lyrics. These are the
// values most likely to need touching when YouTube Music changes; keep
// them together. (The description fetcher's WEB client lives in
// YTMUInnerTubeDescriptionFetcher.m for the same reason.)
static NSString *const YTMUYTMusicWebRemixClientVersion = @"1.20240501.01.00";
static NSString *const YTMUYTMusicIOSClientName = @"26";          // iOS YouTube Music client id
static NSString *const YTMUYTMusicIOSClientVersion = @"7.01.05";
static NSString *const YTMUYTMusicNoLyricsSentinel = @"Lyrics not available"; // hl defaults to en, so this is stable

@implementation YTMUYTMusicProvider

- (NSString *)providerName {
    return YTMULyricsSourceYTMusic;
}

// `hl`/`gl` are pinned to English: without them InnerTube localizes to
// the request's Accept-Language (which NSURLSession fills from the device
// locale), and the "no lyrics" message would come back in Japanese or
// Chinese and no longer match YTMUYTMusicNoLyricsSentinel.
- (NSDictionary *)context {
    return @{@"client": @{@"clientName": @"WEB_REMIX", @"clientVersion": YTMUYTMusicWebRemixClientVersion, @"hl": @"en", @"gl": @"US"}};
}

- (NSDictionary *)timedLyricsContext {
    return @{@"client": @{@"clientName": YTMUYTMusicIOSClientName, @"clientVersion": YTMUYTMusicIOSClientVersion, @"hl": @"en", @"gl": @"US"}};
}

- (void)postPath:(NSString *)path body:(NSDictionary *)body completion:(void(^)(NSDictionary *json, NSError *error))completion {
    NSString *url = [NSString stringWithFormat:@"https://music.youtube.com/youtubei/v1/%@?prettyPrint=false", path];
    [self postURL:[NSURL URLWithString:url] body:body context:[self context] completion:completion];
}

- (void)postURL:(NSURL *)url body:(NSDictionary *)body context:(NSDictionary *)context completion:(void(^)(NSDictionary *json, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    // Default NSURLRequest timeout is 60s — under network blips this
    // would block the whole provider chain. 8s is plenty for healthy
    // YT Music API calls and bounds the worst-case latency.
    request.timeoutInterval = 8.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://music.youtube.com" forHTTPHeaderField:@"Origin"];
    [request setValue:@"https://music.youtube.com/" forHTTPHeaderField:@"Referer"];
    NSMutableDictionary *full = [body mutableCopy];
    full[@"context"] = context ?: [self context];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:full options:0 error:nil];

    // A POST: see YTMUStaleConnectionRetry.h.
    YTMUSendRetryingStaleConnection([NSURLSession sharedSession], request, ^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status < 200 || status >= 300) {
            completion(nil, [NSError errorWithDomain:@"YTMUYTMusic" code:status userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)status]}]);
            return;
        }
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
        completion([json isKindOfClass:[NSDictionary class]] ? json : nil, error);
    });
}

// The lyrics page, asked directly of InnerTube (a third-party browse proxy
// would put a middleman's strings straight into the lyrics view). The iOS
// YT Music client comes first — its answer carries the timed lyrics the
// WEB_REMIX one leaves out — and WEB_REMIX second, whenever the iOS answer
// has no lyrics: an error, or a reply without them. (Lines the iOS page
// serves without times are lyrics too: see resultFromBrowse:.) "Lyrics not available" from either is a song without
// lyrics; a reply with neither lyrics nor that notice is not an answer.
- (void)fetchLyricsForBrowseId:(NSString *)browseId
                          info:(YTMULyricsSearchInfo *)info
                    completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    NSURL *url = [NSURL URLWithString:@"https://music.youtube.com/youtubei/v1/browse?prettyPrint=false"];
    [self postURL:url body:@{@"browseId": browseId} context:[self timedLyricsContext] completion:^(NSDictionary *iosJSON, NSError *iosError) {
        BOOL iosSaysNone = NO;
        YTMULyricsResult *result = iosJSON && !iosError ? [self resultFromBrowse:iosJSON info:info saysNone:&iosSaysNone] : nil;
        if (result) {
            completion(result, nil);
            return;
        }
        [self postPath:@"browse" body:@{@"browseId": browseId} completion:^(NSDictionary *webJSON, NSError *webError) {
            BOOL webSaysNone = NO;
            YTMULyricsResult *webResult = webJSON && !webError ? [self resultFromBrowse:webJSON info:info saysNone:&webSaysNone] : nil;
            if (webResult) {
                YTMULyricsLog(@"ytmusic lyrics page videoId=%@ came from the web client (iOS: %@)", info.videoId,
                              iosError.localizedDescription ?: (iosSaysNone ? @"no lyrics" : @"no lyrics or notice"));
                completion(webResult, nil);
                return;
            }
            if (iosSaysNone || webSaysNone) {
                completion(nil, nil);
                return;
            }
            NSString *(^keys)(NSDictionary *) = ^NSString *(NSDictionary *json) {
                return [json isKindOfClass:[NSDictionary class]] ? [[json.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","] : @"-";
            };
            YTMULyricsLog(@"ytmusic lyrics page answered without lyrics or a notice videoId=%@ ios=%@ web=%@ — not an answer",
                          info.videoId, iosError.localizedDescription ?: keys(iosJSON), webError.localizedDescription ?: keys(webJSON));
            completion(nil, webError ?: iosError ?: [NSError errorWithDomain:@"YTMUYTMusic" code:3
                                                                    userInfo:@{NSLocalizedDescriptionKey: @"YouTube Music's lyrics page answered without lyrics"}]);
        }];
    }];
}

- (NSString *)lyricsBrowseIdFromNext:(NSDictionary *)json {
    NSArray *tabs = YTMULyricsJSONArrayAtPath(json, @[@"contents", @"singleColumnMusicWatchNextResultsRenderer", @"tabbedRenderer", @"watchNextTabbedResultsRenderer", @"tabs"]);
    if (![tabs isKindOfClass:[NSArray class]]) return @"";
    for (id tab in tabs) {
        NSDictionary *browse = YTMULyricsJSONDictionaryAtPath(tab, @[@"tabRenderer", @"endpoint", @"browseEndpoint"]);
        NSString *pageType = YTMULyricsJSONStringAtPath(browse, @[@"browseEndpointContextSupportedConfigs", @"browseEndpointContextMusicConfig", @"pageType"]);
        if ([pageType isEqualToString:@"MUSIC_PAGE_TYPE_TRACK_LYRICS"]) {
            NSString *browseId = YTMULyricsJSONStringAtPath(browse, @[@"browseId"]);
            return [browseId isKindOfClass:[NSString class]] ? browseId : @"";
        }
    }
    return @"";
}

- (void)collectTimedLyricsFromNode:(id)node into:(NSMutableArray<NSDictionary *> *)found {
    if ([node isKindOfClass:[NSArray class]]) {
        NSArray *array = node;
        BOOL looksLikeTimed = NO;
        for (id item in array) {
            if ([item isKindOfClass:[NSDictionary class]] && [item[@"lyricLine"] isKindOfClass:[NSString class]]) {
                looksLikeTimed = YES;
                break;
            }
        }
        if (looksLikeTimed) [found addObject:@{@"items": array}];
        for (id item in array) [self collectTimedLyricsFromNode:item into:found];
    } else if ([node isKindOfClass:[NSDictionary class]]) {
        for (id value in [(NSDictionary *)node allValues]) [self collectTimedLyricsFromNode:value into:found];
    }
}

- (NSArray<NSDictionary *> *)findTimedLyricsArrays:(id)obj {
    NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
    [self collectTimedLyricsFromNode:obj into:found];
    return found;
}

- (void)collectPlainLyricsFromNode:(id)node into:(NSMutableArray<NSString *> *)plainParts {
    if ([node isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = node;
        NSArray *runs = YTMULyricsJSONArrayAtPath(dict, @[@"musicDescriptionShelfRenderer", @"description", @"runs"]) ?:
                        YTMULyricsJSONArrayAtPath(dict, @[@"messageRenderer", @"text", @"runs"]);
        if ([runs isKindOfClass:[NSArray class]]) {
            for (id run in runs) {
                NSString *text = YTMULyricsJSONStringAtPath(run, @[@"text"]);
                if ([text isKindOfClass:[NSString class]]) [plainParts addObject:text];
            }
        }
        for (id value in dict.allValues) [self collectPlainLyricsFromNode:value into:plainParts];
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id value in (NSArray *)node) [self collectPlainLyricsFromNode:value into:plainParts];
    }
}

- (YTMULyricsResult *)resultFromBrowse:(NSDictionary *)json info:(YTMULyricsSearchInfo *)info {
    return [self resultFromBrowse:json info:info saysNone:NULL];
}

// `saysNone`: the page answered that the song has no lyrics ("Lyrics not
// available", or another one-line status message).
- (YTMULyricsResult *)resultFromBrowse:(NSDictionary *)json info:(YTMULyricsSearchInfo *)info saysNone:(BOOL *)saysNone {
    if (saysNone) *saysNone = NO;
    NSArray<NSDictionary *> *arrays = [self findTimedLyricsArrays:json];
    // The iOS page's lines without times: YouTube Music has the song's
    // lyrics, but not timed (`staticLayout`; whether a song comes timed
    // varies between requests and clients). They are its plain lyrics.
    NSMutableArray<NSString *> *staticTexts = [NSMutableArray array];
    for (NSDictionary *wrapper in arrays) {
        NSArray *items = wrapper[@"items"];
        NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray array];
        NSMutableArray<NSString *> *untimed = [NSMutableArray array];
        for (id item in items) {
            NSString *text = YTMULyricsJSONStringAtPath(item, @[@"lyricLine"]) ?: @"";
            NSDictionary *cue = YTMULyricsJSONDictionaryAtPath(item, @[@"cueRange"]);
            if (![cue isKindOfClass:[NSDictionary class]]) {
                [untimed addObject:[text isEqualToString:@"♪"] ? @"" : text];
                continue;
            }
            NSTimeInterval start = [YTMULyricsJSONNumberAtPath(cue, @[@"startTimeMilliseconds"]) doubleValue];
            NSTimeInterval end = [YTMULyricsJSONNumberAtPath(cue, @[@"endTimeMilliseconds"]) doubleValue];
            if (end <= start) end = start + 2500;
            if ([text isEqualToString:@"♪"]) text = @"";
            NSInteger totalMs = (NSInteger)llround(start);
            NSString *time = [NSString stringWithFormat:@"%02ld:%02ld.%02ld",
                              (long)(totalMs / 60000),
                              (long)((totalMs % 60000) / 1000),
                              (long)((totalMs % 1000) / 10)];
            [lines addObject:[YTMULyricLine lineWithTime:time timeInMs:start durationMs:end - start text:[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]]];
        }
        if (lines.count) {
            YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
            result.sourceName = [self providerName];
            result.title = info.title;
            result.artists = info.artist.length ? @[info.artist] : @[];
            result.matchedByVideoId = YES;
            result.lines = lines;
            result.duration = info.duration;
            return result;
        }
        if (!staticTexts.count && untimed.count) [staticTexts addObjectsFromArray:untimed];
    }

    NSString *plain = [[staticTexts componentsJoinedByString:@"\n"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!plain.length) {
        NSMutableArray<NSString *> *plainParts = [NSMutableArray array];
        [self collectPlainLyricsFromNode:json into:plainParts];
        plain = [[plainParts componentsJoinedByString:@""] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (!plain.length) return nil;
    // A single short line is a status message ("Lyrics not available" in
    // some other language, "Lyrics coming soon"), never a song: real lyrics
    // from this endpoint always span several lines.
    if ([plain isEqualToString:YTMUYTMusicNoLyricsSentinel] ||
        ([plain rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound && plain.length < 120)) {
        if (saysNone) *saysNone = YES;
        return nil;
    }

    YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
    result.sourceName = [self providerName];
    result.title = info.title;
    result.artists = info.artist.length ? @[info.artist] : @[];
    result.matchedByVideoId = YES;
    result.plainLyrics = plain;
    result.duration = info.duration;
    return result.hasText ? result : nil;
}

// The lyrics come from the video's own watch page: the title and artist
// only label the result.
- (BOOL)answersByVideoId {
    return YES;
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    if (!info.videoId.length) {
        completion(nil, nil);
        return;
    }

    [self postPath:@"next" body:@{@"videoId": info.videoId} completion:^(NSDictionary *nextJSON, NSError *error) {
        // A watch-next answer always carries its tabs (up next, lyrics,
        // related); without the lyrics tab the song has none. Without any
        // tabs it is not an answer — YouTube declining or degrading the
        // reply — and is reported, not read as "no lyrics".
        if (!error && ![YTMULyricsJSONArrayAtPath(nextJSON, @[@"contents", @"singleColumnMusicWatchNextResultsRenderer", @"tabbedRenderer", @"watchNextTabbedResultsRenderer", @"tabs"]) isKindOfClass:[NSArray class]]) {
            YTMULyricsLog(@"ytmusic next answered without tabs videoId=%@ keys=%@ — not an answer", info.videoId,
                          [nextJSON isKindOfClass:[NSDictionary class]] ? [[nextJSON.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","] : @"-");
            error = [NSError errorWithDomain:@"YTMUYTMusic" code:2 userInfo:@{NSLocalizedDescriptionKey: @"YouTube Music answered without tabs"}];
        }
        NSString *browseId = error ? @"" : [self lyricsBrowseIdFromNext:nextJSON];
        if (!browseId.length) {
            if (!error) {
                NSMutableArray<NSString *> *titles = [NSMutableArray array];
                for (id tab in YTMULyricsJSONArrayAtPath(nextJSON, @[@"contents", @"singleColumnMusicWatchNextResultsRenderer", @"tabbedRenderer", @"watchNextTabbedResultsRenderer", @"tabs"]) ?: @[]) {
                    NSString *title = YTMULyricsJSONStringAtPath(tab, @[@"tabRenderer", @"title"]);
                    BOOL linked = YTMULyricsJSONDictionaryAtPath(tab, @[@"tabRenderer", @"endpoint"]) != nil;
                    [titles addObject:[NSString stringWithFormat:@"%@%@", title ?: @"?", linked ? @"" : @"(no link)"]];
                }
                YTMULyricsLog(@"ytmusic next has no lyrics page videoId=%@ tabs=%@", info.videoId, [titles componentsJoinedByString:@","]);
            }
            completion(nil, error);
            return;
        }
        [self fetchLyricsForBrowseId:browseId info:info completion:^(YTMULyricsResult *result, NSError *browseError) {
            if (result) {
                YTMULyricsLog(@"YTMusic lyrics match videoId=%@ synced=%d lines=%lu",
                              info.videoId,
                              result.isSynced,
                              (unsigned long)result.lineTexts.count);
            }
            completion(result, browseError);
        }];
    }];
}

@end
