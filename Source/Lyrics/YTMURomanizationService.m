#import "YTMURomanizationService.h"
#import "YTMULyricsTextProcessor.h"
#import "../Utils/YTMUConcurrencyLimiter.h"
#import "../Utils/YTMURefusalBackoff.h"

// Google's "unusual traffic" block outlasts any short pause, so asking again
// soon only adds requests to it.
static const NSTimeInterval YTMURomanizationRefusalPause = 300.0;
static const NSTimeInterval YTMURomanizationRefusalPauseMax = 3600.0;

@interface YTMURomanizationService ()
@property (nonatomic, strong) NSCache<NSString *, NSArray<NSString *> *> *memoryCache;
@property (nonatomic, strong) YTMURefusalBackoff *refusals;
@end

@implementation YTMURomanizationService

+ (instancetype)sharedService {
    static YTMURomanizationService *service;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ service = [[self alloc] init]; });
    return service;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _endpointBaseURL = @"https://translate.googleapis.com";
        _memoryCache = [[NSCache alloc] init];
        _memoryCache.countLimit = 8;
        _refusals = [[YTMURefusalBackoff alloc] initWithBase:YTMURomanizationRefusalPause max:YTMURomanizationRefusalPauseMax];
    }
    return self;
}

- (void)setEndpointBaseURL:(NSString *)endpointBaseURL {
    _endpointBaseURL = [endpointBaseURL copy];
    self.refusals = [[YTMURefusalBackoff alloc] initWithBase:YTMURomanizationRefusalPause max:YTMURomanizationRefusalPauseMax];
}

- (BOOL)isPaused {
    return self.refusals.paused;
}

#pragma mark - Classification

- (NSString *)sourceLanguageForLines:(NSArray<NSString *> *)lines {
    for (NSString *line in lines ?: @[]) {
        if ([YTMULyricsTextProcessor hasJapaneseKana:line ?: @""]) return @"ja";
    }
    return @"auto";
}

- (NSArray<NSDictionary *> *)romanizableItemsForLines:(NSArray<NSString *> *)lines
                                            existing:(NSArray<NSString *> *)existing
                                      sourceLanguage:(NSString *)sourceLanguage {
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    [lines enumerateObjectsUsingBlock:^(NSString *lineText, NSUInteger idx, BOOL *stop) {
        NSString *text = [lineText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *already = idx < existing.count ? existing[idx] : @"";
        if (!text.length || already.length) return;
        if (![YTMULyricsTextProcessor needsRomanizationForText:text preferredLanguage:sourceLanguage]) return;
        [items addObject:@{@"index": @(idx), @"text": text}];
    }];
    return items;
}

#pragma mark - Memory cache

- (NSString *)cacheKeyForVideoId:(NSString *)videoId source:(NSString *)source lines:(NSArray<NSString *> *)lines {
    return [NSString stringWithFormat:@"%@::%@::%lu::%@",
            videoId ?: @"",
            source ?: @"",
            (unsigned long)lines.count,
            YTMULyricsCompactString([lines componentsJoinedByString:@"|"] ?: @"")];
}

- (NSArray<NSString *> *)cachedLinesForKey:(NSString *)key {
    return key.length ? [self.memoryCache objectForKey:key] : nil;
}

- (void)storeLines:(NSArray<NSString *> *)lines forKey:(NSString *)key {
    if (!key.length) return;
    if (lines.count) [self.memoryCache setObject:lines forKey:key];
    else [self.memoryCache removeObjectForKey:key];
}

- (void)clearMemoryCache {
    [self.memoryCache removeAllObjects];
    YTMULyricsLog(@"romanization memory cache cleared");
}

#pragma mark - System transliteration

static NSString *YTMURomanizationAnyLatin(NSString *text) {
    NSMutableString *mutable = [text mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformToLatin, NO);
    return mutable;
}

// A token that reads as nothing in Latin letters: the punctuation a line
// keeps, at the end of the word before it.
static NSString *YTMURomanizationPunctuation(NSString *token) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"、": @",", @"，": @",", @",": @",", @"。": @".", @"．": @".", @".": @".",
                @"！": @"!", @"!": @"!", @"？": @"?", @"?": @"?", @"…": @"...", @"‥": @".."};
    });
    NSMutableString *out = [NSMutableString string];
    [token enumerateSubstringsInRange:NSMakeRange(0, token.length) options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *character, __unused NSRange range, __unused NSRange enclosing, __unused BOOL *stop) {
        NSString *mark = map[character];
        if (mark) [out appendString:mark];
    }];
    return out;
}

- (NSString *)systemRomanizationOfText:(NSString *)text sourceLanguage:(NSString *)sourceLanguage {
    NSString *line = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!line.length) return @"";
    BOOL japanese = [sourceLanguage.lowercaseString hasPrefix:@"ja"] || [YTMULyricsTextProcessor hasJapaneseKana:line];
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if (!japanese) {
        NSArray<NSString *> *words = [YTMURomanizationAnyLatin(line) componentsSeparatedByCharactersInSet:spaces];
        return [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
    }

    NSDictionary<NSString *, NSString *> *particles = @{@"は": @"wa", @"へ": @"e", @"を": @"o"};
    NSCharacterSet *readable = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    CFLocaleRef locale = CFLocaleCreate(NULL, CFSTR("ja"));
    CFStringTokenizerRef tokenizer = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)line, CFRangeMake(0, (CFIndex)line.length),
                                                             kCFStringTokenizerUnitWordBoundary, locale);
    while (CFStringTokenizerAdvanceToNextToken(tokenizer) != kCFStringTokenizerTokenNone) {
        CFRange range = CFStringTokenizerGetCurrentTokenRange(tokenizer);
        NSString *token = [line substringWithRange:NSMakeRange((NSUInteger)range.location, (NSUInteger)range.length)];
        if (![token stringByTrimmingCharactersInSet:spaces].length) continue;
        NSString *word = particles[token];
        if (!word) word = CFBridgingRelease(CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription));
        // A token the tokenizer has no reading for: kana still read through
        // Any-Latin; kanji stay as they are rather than read as Mandarin.
        if (!word.length && ![YTMULyricsTextProcessor hasCJKIdeograph:token]) word = YTMURomanizationAnyLatin(token);
        if (!word.length) word = token;
        if ([word rangeOfCharacterFromSet:readable].location == NSNotFound) {
            [out appendString:YTMURomanizationPunctuation(token)];
            continue;
        }
        if (out.length) [out appendString:@" "];
        [out appendString:word];
    }
    CFRelease(tokenizer);
    if (locale) CFRelease(locale);
    return out;
}

#pragma mark - Network

static NSString *YTMURomanizationFormEncode(NSString *value) {
    static NSCharacterSet *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [set removeCharactersInString:@"!*'();:@&=+$,/?%#[]"];
        allowed = [set copy];
    });
    NSString *encoded = [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
    return [encoded stringByReplacingOccurrencesOfString:@"%20" withString:@"+"];
}

- (void)romanizeText:(NSString *)text sourceLanguage:(NSString *)sourceLanguage completion:(void (^)(NSString *, BOOL))completion {
    if (!text.length) {
        completion(@"", NO);
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^systemRead)(void) = ^{
        completion([weakSelf systemRomanizationOfText:text sourceLanguage:sourceLanguage] ?: @"", YES);
    };
    YTMURefusalBackoff *refusals = self.refusals;
    if (refusals.paused) {
        systemRead();
        return;
    }
    // translate.googleapis.com with client=gtx is the long-stable public
    // endpoint used by web translate widgets, yt-dlp, and most OSS
    // translation tools. GET-only, no auth, no cookies. Returns a proper
    // JSON envelope when dj=1 is set. Note the translation provider
    // (YTMUGoogleTranslateProvider) POSTs to translate.google.com with
    // client=at and that works fine; it was this GET transliteration path
    // that came back empty / CAPTCHA'd from client=at, hence the split.
    NSString *source = sourceLanguage.length ? sourceLanguage : @"auto";
    NSString *base = self.endpointBaseURL.length ? self.endpointBaseURL : @"https://translate.googleapis.com";
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:base.length - 1];
    NSString *urlString = [NSString stringWithFormat:
        @"%@/translate_a/single?client=gtx&sl=%@&tl=en&dt=rm&dj=1&q=%@",
        base, YTMURomanizationFormEncode(source), YTMURomanizationFormEncode(text)];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        systemRead();
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = 10.0;
    // Browser UA — googleapis is permissive but a plain CFNetwork ua
    // occasionally trips its bot heuristics on aggressive workloads.
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
       forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json, text/plain, */*" forHTTPHeaderField:@"Accept"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            YTMULyricsLog(@"google romanization network error: %@", error.localizedDescription);
            systemRead();
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status == 429 || status == 403 || status == 503) {
            // A refusal, not a missing reading: every line would get the same.
            NSTimeInterval pause = [refusals noteRefusalWaiting:refusals.base];
            if (pause > 0) {
                YTMULyricsLog(@"google romanization refused HTTP %ld — system transliteration for %.0fs", (long)status, pause);
            }
            systemRead();
            return;
        }
        if (status < 200 || status >= 300) {
            NSString *preview = @"";
            if (data.length) {
                NSUInteger headLen = MIN(data.length, (NSUInteger)160);
                preview = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, headLen)] encoding:NSUTF8StringEncoding] ?: @"<non-utf8>";
            }
            YTMULyricsLog(@"google romanization HTTP %ld bodyLen=%lu preview=%@", (long)status, (unsigned long)data.length, preview);
            systemRead();
            return;
        }
        NSError *jsonError = nil;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError] : nil;
        if (!json || jsonError) {
            NSString *preview = @"";
            if (data.length) {
                NSUInteger headLen = MIN(data.length, (NSUInteger)160);
                preview = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, headLen)] encoding:NSUTF8StringEncoding] ?: @"<non-utf8>";
            }
            YTMULyricsLog(@"google romanization JSON parse failed err=%@ bodyLen=%lu preview=%@",
                          jsonError.localizedDescription ?: @"<empty>", (unsigned long)data.length, preview);
            systemRead();
            return;
        }
        [refusals noteAnswered];
        completion([YTMULyricsTextProcessor googleTransliterationFromJSON:json] ?: @"", NO);
    }] resume];
}

- (void)romanizeItems:(NSArray<NSDictionary *> *)items
                limit:(NSUInteger)limit
       sourceLanguage:(NSString *)sourceLanguage
                 into:(NSMutableArray<NSString *> *)romanized
       shouldContinue:(BOOL (^)(void))shouldContinue
           completion:(void (^)(NSArray<NSString *> *, NSIndexSet *))completion {
    NSUInteger total = MIN(items.count, limit);
    if (total == 0) {
        completion([romanized copy], [NSIndexSet indexSet]);
        return;
    }
    NSMutableIndexSet *systemRead = [NSMutableIndexSet indexSet];
    // Google's per-segment endpoint is happy to take parallel requests as
    // long as we don't pummel it; 6 in flight cuts wall time ~5x over a
    // serial chain without tripping rate limits.
    static const NSUInteger kMaxConcurrent = 6;
    __weak typeof(self) weakSelf = self;
    [YTMUConcurrencyLimiter runItems:total
                         concurrency:kMaxConcurrent
                         shouldStart:shouldContinue
                                work:^(NSUInteger i, dispatch_block_t done) {
        NSDictionary *item = items[i];
        NSUInteger lineIndex = [item[@"index"] unsignedIntegerValue];
        NSString *text = item[@"text"] ?: @"";
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) { done(); return; }
        [strongSelf romanizeText:text sourceLanguage:sourceLanguage completion:^(NSString *value, BOOL bySystem) {
            if (value.length) {
                @synchronized (romanized) {
                    if (lineIndex < romanized.count) romanized[lineIndex] = value;
                    if (bySystem) [systemRead addIndex:lineIndex];
                }
            }
            done();
        }];
    } completion:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray<NSString *> *values;
            NSIndexSet *read;
            @synchronized (romanized) {
                values = [romanized copy];
                read = [systemRead copy];
            }
            completion(values, read);
        });
    }];
}

@end
