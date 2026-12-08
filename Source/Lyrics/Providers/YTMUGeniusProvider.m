#import "YTMUGeniusProvider.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMURefusalBackoff.h"

static const NSUInteger YTMUGeniusMaxUsableLines = 600;

// A blocked or rate-limited request is an error, not "this song has no
// lyrics", so the source's health record shows it: Genius sits behind
// Cloudflare, which answers a client it distrusts with a 403 challenge page,
// and too many requests with 429.
static NSError *YTMUGeniusHTTPError(NSURLResponse *response) {
    NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 200;
    if (status >= 200 && status < 300) return nil;
    return [NSError errorWithDomain:@"YTMUGenius" code:status userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)status]}];
}

// After a 429, Genius is not asked again for as long as its Retry-After says
// (30 s when it says nothing), doubled per 429 in a row, 10 min at most: its
// per-path limit stays in force while a client keeps asking.
static const NSTimeInterval YTMUGeniusDefaultBackoff = 30;
static const NSTimeInterval YTMUGeniusMaxBackoff = 10 * 60;

@interface YTMUGeniusProvider ()
@property (nonatomic, strong, readonly) YTMURefusalBackoff *backoff;
@end

@implementation YTMUGeniusProvider

- (instancetype)init {
    self = [super init];
    if (self) {
        _endpointBaseURL = @"https://genius.com";
        _backoff = [[YTMURefusalBackoff alloc] initWithBase:YTMUGeniusDefaultBackoff max:YTMUGeniusMaxBackoff];
    }
    return self;
}

// The error for `response`, starting the quiet period when it is a 429.
- (NSError *)errorForResponse:(NSURLResponse *)response {
    NSError *error = YTMUGeniusHTTPError(response);
    if (!error) {
        [self.backoff noteAnswered];
    } else if (error.code == 429) {
        NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMULyricsRetryAfter(response, YTMUGeniusDefaultBackoff, YTMUGeniusMaxBackoff)];
        if (wait > 0) YTMULyricsLog(@"genius answered HTTP 429 — quiet for %.0f s", wait);
    }
    return error;
}

- (NSString *)providerName {
    return YTMULyricsSourceGenius;
}

- (NSString *)stringByDecodingHTML:(NSString *)text {
    if (!text.length) return @"";
    NSMutableString *out = [text mutableCopy];
    NSDictionary *entities = @{@"&amp;": @"&", @"&quot;": @"\"", @"&#x27;": @"'", @"&#39;": @"'", @"&lt;": @"<", @"&gt;": @">", @"<br/>": @"\n", @"<br />": @"\n", @"<br>": @"\n"};
    [entities enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *obj, BOOL *stop) {
        [out replaceOccurrencesOfString:key withString:obj options:0 range:NSMakeRange(0, out.length)];
    }];
    return out;
}

- (NSString *)stripHTML:(NSString *)html {
    NSString *withBreaks = [html stringByReplacingOccurrencesOfString:@"<br/>" withString:@"\n"];
    withBreaks = [withBreaks stringByReplacingOccurrencesOfString:@"<br />" withString:@"\n"];
    withBreaks = [withBreaks stringByReplacingOccurrencesOfString:@"</p>" withString:@"\n"];
    NSRegularExpression *tags = YTMULyricsCachedRegex(@"<[^>]+>", 0);
    NSString *stripped = [tags stringByReplacingMatchesInString:withBreaks options:0 range:NSMakeRange(0, withBreaks.length) withTemplate:@""];
    return [[self stringByDecodingHTML:stripped] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSString *)cleanExtractedLyrics:(NSString *)lyrics {
    NSArray<NSString *> *rawLines = [lyrics componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSRegularExpression *boilerplate = YTMULyricsCachedRegex(@"^(\\d+\\s*)?(contributors?|translations?|english|romanization|romanized|you might also like|embed|read more|lyrics)$|contributors?.*translations?.*romanization|^see .+ live|get tickets as low as|^\\d+embed$", NSRegularExpressionCaseInsensitive);
    for (NSString *raw in rawLines) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        while ([line hasSuffix:@"\\"]) {
            line = [[line substringToIndex:line.length - 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
        if (!line.length) continue;
        if ([line isEqualToString:@"\\"]) continue;
        if ([boilerplate firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]) continue;
        [lines addObject:line];
    }
    return [lines componentsJoinedByString:@"\n"];
}

- (NSString *)decodeGeniusEscapedHTML:(NSString *)encoded {
    NSString *out = encoded ?: @"";
    out = [out stringByReplacingOccurrencesOfString:@"\\\\/" withString:@"/"];
    out = [out stringByReplacingOccurrencesOfString:@"\\\\n" withString:@"\n"];
    out = [out stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
    out = [out stringByReplacingOccurrencesOfString:@"\\'" withString:@"'"];
    out = [out stringByReplacingOccurrencesOfString:@"\\\"" withString:@"\""];
    out = [out stringByReplacingOccurrencesOfString:@"\\\\" withString:@"\\"];
    return out;
}

- (NSString *)extractLyricsFromPreloadedState:(NSString *)html {
    NSRegularExpression *stateRegex = YTMULyricsCachedRegex(@"__PRELOADED_STATE__\\s*=\\s*JSON\\.parse\\('(.*?)'\\);", NSRegularExpressionDotMatchesLineSeparators);
    NSTextCheckingResult *stateMatch = [stateRegex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
    if (!stateMatch || stateMatch.numberOfRanges < 2) return @"";

    NSString *state = [html substringWithRange:[stateMatch rangeAtIndex:1]];
    state = [state stringByReplacingOccurrencesOfString:@"\\\"" withString:@"\""];
    NSRegularExpression *preload = YTMULyricsCachedRegex(@"body\"\\s*:\\s*\\{\\s*\"html\"\\s*:\\s*\"(.*?)\"\\s*,\\s*\"children\"", NSRegularExpressionDotMatchesLineSeparators);
    NSTextCheckingResult *match = [preload firstMatchInString:state options:0 range:NSMakeRange(0, state.length)];
    if (!match || match.numberOfRanges < 2) return @"";

    NSString *encoded = [state substringWithRange:[match rangeAtIndex:1]];
    NSString *plain = [self stripHTML:[self decodeGeniusEscapedHTML:encoded]];
    return [self cleanExtractedLyrics:plain];
}

// The whole <div> element whose opening tag starts at `start`: nested divs
// are counted, so it ends at its own </div>, not the first one inside it.
static NSRange YTMUGeniusDivElement(NSString *html, NSUInteger start) {
    NSRegularExpression *tag = YTMULyricsCachedRegex(@"<(/?)div\\b[^>]*>", NSRegularExpressionCaseInsensitive);
    NSInteger depth = 0;
    for (NSTextCheckingResult *match in [tag matchesInString:html options:0 range:NSMakeRange(start, html.length - start)]) {
        depth += [match rangeAtIndex:1].length ? -1 : 1;
        if (depth == 0) return NSMakeRange(start, NSMaxRange(match.range) - start);
    }
    return NSMakeRange(start, html.length - start);
}

// The lyrics blocks of a song page: every <div data-lyrics-container="true">,
// minus the header Genius nests inside the first one (contributors,
// translations, the song's title — <div data-exclude-from-selection>, class
// LyricsHeader…). The header used to end the block at its own </div>, so the
// whole first block was dropped with it. LyricsGenius (MIT) and intellectual
// read the page the same way.
- (NSString *)extractLyricsFromContainers:(NSString *)html {
    NSRegularExpression *container = YTMULyricsCachedRegex(@"<div\\b[^>]*data-lyrics-container=\"true\"[^>]*>", NSRegularExpressionCaseInsensitive);
    NSRegularExpression *excluded = YTMULyricsCachedRegex(@"<div\\b[^>]*(?:data-exclude-from-selection|class=\"[^\"]*LyricsHeader)[^>]*>", NSRegularExpressionCaseInsensitive);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSUInteger cursor = 0;
    while (cursor < html.length) {
        NSTextCheckingResult *open = [container firstMatchInString:html options:0 range:NSMakeRange(cursor, html.length - cursor)];
        if (!open) break;
        NSRange element = YTMUGeniusDivElement(html, open.range.location);
        NSUInteger innerStart = NSMaxRange(open.range);
        NSUInteger innerEnd = MAX(innerStart, NSMaxRange(element) >= innerStart + 6 ? NSMaxRange(element) - 6 : innerStart);   // before "</div>"
        NSMutableString *inner = [[html substringWithRange:NSMakeRange(innerStart, innerEnd - innerStart)] mutableCopy];
        NSTextCheckingResult *skip;
        while ((skip = [excluded firstMatchInString:inner options:0 range:NSMakeRange(0, inner.length)])) {
            [inner deleteCharactersInRange:YTMUGeniusDivElement(inner, skip.range.location)];
        }
        NSString *plain = [self cleanExtractedLyrics:[self stripHTML:inner]];
        if (plain.length) [parts addObject:plain];
        cursor = MAX(NSMaxRange(element), innerStart);
    }
    return [parts componentsJoinedByString:@"\n"];
}

- (NSString *)extractLyricsFromHTML:(NSString *)html {
    NSString *preloaded = [self extractLyricsFromPreloadedState:html];
    if (preloaded.length) return preloaded;
    return [self extractLyricsFromContainers:html];
}

- (BOOL)isTranslationOrRomanizationHit:(NSDictionary *)result {
    NSString *title = YTMULyricsJSONStringAtPath(result, @[@"title"]) ?: @"";
    NSString *fullTitle = YTMULyricsJSONStringAtPath(result, @[@"full_title"]) ?: @"";
    NSString *artist = YTMULyricsJSONStringAtPath(result, @[@"primary_artist", @"name"]) ?: @"";
    NSString *path = YTMULyricsJSONStringAtPath(result, @[@"path"]) ?: @"";
    NSString *haystack = [@[title, fullTitle, artist, path] componentsJoinedByString:@" "].lowercaseString;
    return [haystack rangeOfString:@"romanization"].location != NSNotFound ||
           [haystack rangeOfString:@"romanized"].location != NSNotFound ||
           [haystack rangeOfString:@"translation"].location != NSNotFound ||
           [haystack rangeOfString:@"translations"].location != NSNotFound ||
           [artist.lowercaseString hasPrefix:@"genius "];
}

- (CGFloat)scoreSearchResult:(NSDictionary *)result info:(YTMULyricsSearchInfo *)info {
    NSString *title = YTMULyricsJSONStringAtPath(result, @[@"title"]) ?: @"";
    NSString *titleWithFeatured = YTMULyricsJSONStringAtPath(result, @[@"title_with_featured"]) ?: title;
    NSString *artist = YTMULyricsJSONStringAtPath(result, @[@"primary_artist", @"name"]) ?: @"";
    NSString *artistNames = YTMULyricsJSONStringAtPath(result, @[@"artist_names"]) ?: artist;
    NSString *path = YTMULyricsJSONStringAtPath(result, @[@"path"]) ?: @"";

    CGFloat titleScore = MAX(YTMULyricsSimilarity(info.title, title), YTMULyricsSimilarity(info.alternativeTitle, title));
    titleScore = MAX(titleScore, YTMULyricsSimilarity(info.title, titleWithFeatured));
    CGFloat artistScore = MAX(YTMULyricsNameSimilarity(info.artist, artist), YTMULyricsNameSimilarity(info.artist, artistNames));
    for (NSString *tag in info.tags ?: @[]) {
        artistScore = MAX(artistScore, MAX(YTMULyricsNameSimilarity(tag, artist), YTMULyricsNameSimilarity(tag, artistNames)));
    }

    CGFloat score = titleScore * 1.5 + artistScore * 0.9;
    if (path.length && ![self isTranslationOrRomanizationHit:result]) score += 0.25;
    if ([self isTranslationOrRomanizationHit:result]) score -= 1.4;
    if ([path hasSuffix:@"-lyrics"] && [path rangeOfString:@"-romanized-lyrics"].location == NSNotFound) score += 0.15;
    return score;
}

- (BOOL)lyricsTextLooksUsable:(NSString *)lyrics info:(YTMULyricsSearchInfo *)info {
    if (!lyrics.length) return NO;
    NSString *lower = lyrics.lowercaseString;
    if ([[lower stringByReplacingOccurrencesOfString:@"[" withString:@""] containsString:@"instrumental"]) return NO;

    NSArray<NSString *> *rawLines = [lyrics componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *raw in rawLines) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length) [lines addObject:line];
    }
    if (lines.count < 4) return NO;
    // A real song page tops out in the low hundreds of lines; thousands
    // means the container regex over-captured (page chrome, comments).
    // Rendering that would mean thousands of label stacks on the main
    // thread, so refuse it here.
    if (lines.count > YTMUGeniusMaxUsableLines) return NO;

    NSUInteger lyricLikeLines = 0;
    NSUInteger boilerplateLines = 0;
    NSRegularExpression *boilerplate = YTMULyricsCachedRegex(@"^(\\d+\\s*)?(contributors?|translations?|you might also like|embed|read more|lyrics)$|contributors?.*lyrics$|^see .+ live|get tickets as low as", NSRegularExpressionCaseInsensitive);
    for (NSUInteger idx = 0; idx < MIN((NSUInteger)8, lines.count); idx++) {
        NSString *line = lines[idx];
        if ([boilerplate firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]) boilerplateLines++;
        if (line.length >= 8 && ![line.lowercaseString hasSuffix:@" lyrics"]) lyricLikeLines++;
    }

    NSString *compactLyrics = YTMULyricsCompactString([lines componentsJoinedByString:@" "]);
    NSString *compactTitle = YTMULyricsCompactString([NSString stringWithFormat:@"%@ lyrics", info.title ?: @""]);
    if (compactTitle.length && [compactLyrics isEqualToString:compactTitle]) return NO;
    if (boilerplateLines >= 2 && lyricLikeLines <= 3) return NO;
    return YES;
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    if (self.backoff.isPaused) {
        completion(nil, [NSError errorWithDomain:@"YTMUGenius" code:429 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)429]}]);
        return;
    }
    NSString *query = YTMULyricsEncodeQuery([NSString stringWithFormat:@"%@ %@", info.artist ?: @"", info.title ?: @""]);
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/api/search/song?q=%@&page=1&per_page=10", self.endpointBaseURL, query]];
    // Genius's web API + page fetches are normally fast (<2s) but
    // genius.com can intermittently take 30s+ when their CDN slows
    // down. 8s timeout on each leg keeps the chain bounded.
    NSMutableURLRequest *searchRequest = [NSMutableURLRequest requestWithURL:url];
    searchRequest.timeoutInterval = 8.0;
    [[[NSURLSession sharedSession] dataTaskWithRequest:searchRequest completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || (error = [self errorForResponse:response])) {
            completion(nil, error);
            return;
        }
        // An answer is JSON whose meta.status is 200; anything else (a page
        // served with 200, an error status inside) is not "no match".
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSNumber *meta = YTMULyricsJSONNumberAtPath(json, @[@"meta", @"status"]);
        if (![json isKindOfClass:[NSDictionary class]] || (meta && meta.integerValue != 200)) {
            NSInteger code = meta ? meta.integerValue : 2;
            YTMULyricsLog(@"genius search answered %@ — not an answer", meta ? [NSString stringWithFormat:@"meta.status %ld", (long)code] : @"something other than JSON");
            completion(nil, [NSError errorWithDomain:@"YTMUGenius" code:code userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)code]}]);
            return;
        }
        NSArray *hits = YTMULyricsJSONArrayAtPath(json, @[@"response", @"sections", @0, @"hits"]);
        if (![hits isKindOfClass:[NSArray class]]) {
            completion(nil, nil);
            return;
        }
        NSDictionary *best = nil;
        CGFloat bestScore = -CGFLOAT_MAX;
        for (id hit in hits) {
            NSDictionary *result = YTMULyricsJSONDictionaryAtPath(hit, @[@"result"]);
            NSString *path = YTMULyricsJSONStringAtPath(result, @[@"path"]);
            if (![path isKindOfClass:[NSString class]]) continue;
            CGFloat score = [self scoreSearchResult:result info:info];
            if (score > bestScore) {
                bestScore = score;
                best = result;
            }
        }
        NSString *path = YTMULyricsJSONStringAtPath(best, @[@"path"]);
        if (!path.length || bestScore < 0.75 || [self isTranslationOrRomanizationHit:best]) {
            completion(nil, nil);
            return;
        }
        NSURL *pageURL = [NSURL URLWithString:[self.endpointBaseURL stringByAppendingString:path]];
        NSMutableURLRequest *pageRequest = [NSMutableURLRequest requestWithURL:pageURL];
        pageRequest.timeoutInterval = 8.0;
        [[[NSURLSession sharedSession] dataTaskWithRequest:pageRequest completionHandler:^(NSData *htmlData, NSURLResponse *htmlResponse, NSError *htmlError) {
            if (htmlError || (htmlError = [self errorForResponse:htmlResponse])) {
                completion(nil, htmlError);
                return;
            }
            NSString *html = htmlData ? [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding] : @"";
            NSString *lyrics = [self extractLyricsFromHTML:html];
            // Cloudflare's challenge page ("Enable JavaScript and cookies to
            // continue") is a block, not a song page without lyrics, whatever
            // status it came with. Its marker is `_cf_chl_opt`; every song
            // page also loads Cloudflare's challenge-platform script, so that
            // one says nothing.
            if (!lyrics.length && [html containsString:@"_cf_chl_opt"] && ![html containsString:@"__PRELOADED_STATE__"]) {
                YTMULyricsLog(@"genius page answered a challenge — not an answer");
                completion(nil, [NSError errorWithDomain:@"YTMUGenius" code:403 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)403]}]);
                return;
            }
            if (![self lyricsTextLooksUsable:lyrics info:info]) {
                YTMULyricsLog(@"Genius rejected non-lyric page title=%@ extracted=%@", info.title, [lyrics substringToIndex:MIN((NSUInteger)80, lyrics.length)] ?: @"");
                completion(nil, htmlError);
                return;
            }
            YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
            result.sourceName = [self providerName];
            result.title = YTMULyricsJSONStringAtPath(best, @[@"title"]) ?: info.title;
            NSString *artist = YTMULyricsJSONStringAtPath(best, @[@"primary_artist", @"name"]);
            result.artists = artist.length ? @[artist] : (info.artist.length ? @[info.artist] : @[]);
            result.plainLyrics = lyrics;
            result.duration = info.duration;
            completion(result, nil);
        }] resume];
    }] resume];
}

@end
