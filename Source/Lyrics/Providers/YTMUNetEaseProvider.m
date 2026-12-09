#import "YTMUNetEaseProvider.h"
#import "../YTMULRCParser.h"
#import "../YTMUWordLyrics.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMUConcurrencyLimiter.h"
#import "../../Utils/YTMUInflightCoalescer.h"
#import "../../Utils/YTMURefusalBackoff.h"
#import "../../Utils/YTMUStaleConnectionRetry.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonDigest.h>
#import <float.h>

static NSString *const YTMUNetEaseAESKey = @"e82ckenh8dichen8";

static BOOL YTMUNetEaseHasJapaneseOrCJK(NSString *value) {
    return YTMULyricsRegexMatches(value, @"[\\u3040-\\u30ff\\u3400-\\u9fff]", 0);
}

static BOOL YTMUNetEaseHasLatin(NSString *value) {
    return YTMULyricsRegexMatches(value, @"[A-Za-z]", 0);
}

static BOOL YTMUNetEaseHasNonLatinRomanizableText(NSString *value) {
    return YTMULyricsRegexMatches(value, @"[\\u3040-\\u30ff\\uac00-\\ud7af\\u0e00-\\u0e7f\\u0980-\\u09ff\\u0900-\\u097f]", 0);
}

static BOOL YTMUNetEaseRegexTest(NSString *value, NSString *pattern) {
    return YTMULyricsRegexMatches(value, pattern, NSRegularExpressionCaseInsensitive);
}

// NetEase files a song without words under a stock lyric — "纯音乐，请欣赏"
// ("instrumental, please enjoy") or "此歌曲为没有填词的纯音乐，请您欣赏" — rather than
// an empty one. That is NetEase saying "no lyrics", so it is skipped like an
// empty lyric instead of being shown (or accepted for another song's video).
static BOOL YTMUNetEaseLyricsAreNoLyricsNotice(NSString *plainLyrics) {
    NSString *compact = YTMULyricsCompactString(plainLyrics ?: @"");
    if (!compact.length || compact.length > 24) return NO;
    return [compact containsString:@"纯音乐"] && [compact containsString:@"欣赏"];
}

// --- Candidate scoring -------------------------------------------------
// Each NetEase search hit is scored against the search info and then has to
// clear one of two gates: "strict" (confident, surfaced as an exact match)
// or "inexact" (a looser fallback after every strict one, marked inexact so
// the manager scores it lower and lets the AI re-pass look again). These
// were tuned by hand against real doujin / vocaloid / K-pop collisions; the
// fixture in Tests/Host/Test_NetEaseRanking.m pins the resulting order, so
// change a number here and that test will tell you what moved.
//
// Combined score = title·W_TITLE + artist·W_ARTIST + duration·W_DURATION,
// where each component is 0…1 and duration decays linearly to 0 over
// kDurationDecaySeconds of mismatch (a flat kDurationScoreWhenUnknown when
// the player gave us no duration).
static const CGFloat YTMUNetEaseWeightTitle = 1.65;
static const CGFloat YTMUNetEaseWeightArtist = 0.7;
static const CGFloat YTMUNetEaseWeightDuration = 0.4;
static const NSTimeInterval YTMUNetEaseDurationDecaySeconds = 25.0;
static const CGFloat YTMUNetEaseDurationScoreWhenUnknown = 0.2;
// Ranking: scores closer than this are considered tied on score and fall
// back to duration delta, then song id.
static const CGFloat YTMUNetEaseScoreTieWindow = 0.08;
// How far a remix / cover / live version nobody searched for sorts below the
// song: about a fifth of a title match.
static const CGFloat YTMUNetEaseUnaskedVersionPenalty = 0.3;
// Strict gate.
static const CGFloat YTMUNetEaseStrictMinTitle = 0.72;
static const NSTimeInterval YTMUNetEaseStrictMaxDurationDelta = 25;          // hard cut
static const NSTimeInterval YTMUNetEaseStrictSoftDurationDelta = 15;         // beyond this the title must be near-exact…
static const CGFloat YTMUNetEaseStrictTitleForSoftDuration = 0.90;          // …this good
static const CGFloat YTMUNetEaseStrictMinArtist = 0.35;                       // unless the title is essentially exact…
static const CGFloat YTMUNetEaseStrictTitleOverridesArtist = 0.92;           // …this good
static const CGFloat YTMUNetEaseStrictMinArtistAmbiguousLatin = 0.55;        // short Latin titles ("Windless") need the artist
static const CGFloat YTMUNetEaseStrictMinScore = 1.55;
// Inexact gate (looser copy of the above).
static const CGFloat YTMUNetEaseInexactMinTitle = 0.62;
static const NSTimeInterval YTMUNetEaseInexactMaxDurationDelta = 45;
static const CGFloat YTMUNetEaseInexactTitleNeedsArtistBelow = 0.80;
static const CGFloat YTMUNetEaseInexactMinArtist = 0.25;
static const CGFloat YTMUNetEaseInexactLatinTitleOverride = 0.90;
static const CGFloat YTMUNetEaseInexactMinArtistAmbiguousLatin = 0.45;
static const CGFloat YTMUNetEaseInexactMinScore = 1.25;
// A matched song whose artist scores below this against the player's gets
// its artists' other names looked up (see -fetchAliasesForArtistIds:).
static const CGFloat YTMUNetEaseArtistAliasLookupBelow = 0.6;
// …and only when the title is all but the same: another name for the artist
// only decides whether a same-titled song is the one searched for.
static const CGFloat YTMUNetEaseArtistAliasLookupTitleAtLeast = 0.85;

// NetEase answers a client that searches too often with "API error 405" for
// a while (minutes to over an hour). The limit follows the anonymous guest account a request
// carries: the provider used to register one with a device id taken from
// another project, so every install (and that project's users) shared one
// guest and one 405 bucket. So no request carries a
// guest or a stored cookie (`HTTPShouldHandleCookies = NO`: the shared
// session would otherwise send what earlier builds stored); the only Cookie
// header is the client fields every eapi request repeats (see `eapiPath:`).
// A song's two refreshes and the availability probe ask for many
// of the same keywords, so each keyword's answer is kept for a while and
// concurrent asks share one request; after a 405 nothing more is sent for a
// pause that doubles with each refusal in a row, rather than every song
// adding refused requests and reporting "no lyrics" for songs NetEase has.
static const NSTimeInterval YTMUNetEaseSearchCacheTTL = 10 * 60;
static const NSUInteger YTMUNetEaseSearchCacheLimit = 300;
static const NSTimeInterval YTMUNetEaseRefusalPause = 10 * 60;
static const NSTimeInterval YTMUNetEaseRefusalPauseMax = 60 * 60;
static const NSInteger YTMUNetEaseRateLimitCode = 405;

// A burst can also be refused with `code: 406` first, then 405.
static BOOL YTMUNetEaseIsRefusal(NSError *error) {
    return [error.domain isEqualToString:@"YTMUNetEase"] && (error.code == YTMUNetEaseRateLimitCode || error.code == 406);
}

@interface YTMUNetEaseProvider ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *searchCache;   // keyword → {songs, at}
@property (nonatomic, strong) YTMUInflightCoalescer *searchInflight;
@property (nonatomic, strong) YTMURefusalBackoff *refusals;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSArray<NSString *> *> *artistAliasCache; // artist id → other names
@property (nonatomic, strong) YTMUInflightCoalescer *artistInflight;
@end

// Everything derived from the search info that both the keyword pass and
// the candidate-scoring pass need. Built once per search (it is the
// expensive part — tag filtering, title splitting, dozens of similarity
// calls) instead of once per pass.
@interface YTMUNetEaseSearchContext : NSObject
@property (nonatomic, copy) NSArray<NSString *> *artists;          // split primary artist + artist-like tags
@property (nonatomic, copy) NSArray<NSString *> *featured;         // feat./ft. names pulled from the titles
@property (nonatomic, copy) NSArray<NSString *> *titleTags;
@property (nonatomic, copy) NSArray<NSDictionary *> *titleCandidates;
@end
@implementation YTMUNetEaseSearchContext
@end

// Other names NetEase files an artist under: `alias` / `alia` (川風邪 is
// also "kawakaze"), `tns` / `trans` / `transNames` (translated names). A song
// search answers with these empty; the artist's own record
// (`/artist/head/info/get`) has them.
static NSArray<NSString *> *YTMUNetEaseArtistAliases(id artist) {
    if (![artist isKindOfClass:[NSDictionary class]]) return @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *key in @[@"alias", @"alia", @"tns", @"trans", @"transNames"]) {
        id value = ((NSDictionary *)artist)[key];
        NSArray *values = [value isKindOfClass:[NSArray class]] ? value : ([value isKindOfClass:[NSString class]] ? @[value] : @[]);
        for (id item in values) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] && ![names containsObject:item]) [names addObject:item];
        }
    }
    return names;
}

@implementation YTMUNetEaseProvider

- (instancetype)init {
    self = [super init];
    if (self) {
        _searchCache = [NSMutableDictionary dictionary];
        _searchInflight = [[YTMUInflightCoalescer alloc] init];
        _artistAliasCache = [NSMutableDictionary dictionary];
        _artistInflight = [[YTMUInflightCoalescer alloc] init];
        _refusals = [[YTMURefusalBackoff alloc] initWithBase:YTMUNetEaseRefusalPause max:YTMUNetEaseRefusalPauseMax];
        _endpointBaseURL = @"https://interfacepc.music.163.com";   // api-enhanced's eapiDomain
        _wordLibraryBaseURLs = @[@"https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main",
                                 @"https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main"];
    }
    return self;
}

- (NSString *)providerName {
    return YTMULyricsSourceNetEase;
}

// Word timings come from NetEase's own "yrc" (which the lyric call already
// asks for; some songs, Chinese and otherwise, carry it) and from the AMLL
// TTML DB, which files its lyrics by NetEase song id.
- (BOOL)providesWordTimings {
    return YES;
}

- (NSData *)md5DataForData:(NSData *)data {
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:CC_MD5_DIGEST_LENGTH];
}

- (NSString *)md5Hex:(NSString *)string {
    NSData *digest = [self md5DataForData:[string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data]];
    const unsigned char *bytes = digest.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [out appendFormat:@"%02x", bytes[i]];
    return out;
}

- (NSString *)hexAESForString:(NSString *)string {
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSData *key = [YTMUNetEaseAESKey dataUsingEncoding:NSUTF8StringEncoding];
    size_t outLength = data.length + kCCBlockSizeAES128;
    NSMutableData *out = [NSMutableData dataWithLength:outLength];
    CCCryptorStatus status = CCCrypt(kCCEncrypt,
                                     kCCAlgorithmAES,
                                     kCCOptionPKCS7Padding | kCCOptionECBMode,
                                     key.bytes,
                                     kCCKeySizeAES128,
                                     NULL,
                                     data.bytes,
                                     data.length,
                                     out.mutableBytes,
                                     out.length,
                                     &outLength);
    if (status != kCCSuccess) return @"";
    out.length = outLength;
    const unsigned char *bytes = out.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:out.length * 2];
    for (NSUInteger i = 0; i < out.length; i++) [hex appendFormat:@"%02X", bytes[i]];
    return hex;
}

// encodeURIComponent's unreserved set, for the Cookie header.
static NSString *YTMUNetEaseURIComponent(NSString *value) {
    static NSCharacterSet *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

// Every call is made the way api-enhanced (NeteaseCloudMusicApiEnhanced/
// api-enhanced, `util/request.js` `createRequest`, crypto `eapi`, the default
// its `config.json` sets) makes it for a client without cookies: a POST to
// its `eapiDomain` + `/eapi/<path>`; the module's data plus `e_r: false` and
// a `header` object — the PC client of its `osMap` (os, appver, osver,
// channel), versioncode 140, buildver = now in seconds, resolution
// 1920x1080, an empty `__csrf`, a fresh requestId — encrypted as `params`;
// the same header fields as the Cookie header; its iPhone api User-Agent.
// What it adds that is left out here on purpose: the anonymous guest
// (`MUSIC_A` from `register/anonimous`, and the `deviceId` that comes with
// it) and `NMTID` (see the 405 note above), and the random-IP headers. When
// NetEase changes something, diff against that file and the module named at
// each call.
- (void)eapiPath:(NSString *)path
            data:(NSDictionary *)data
      completion:(void(^)(NSDictionary *json, NSError *error))completion {
    NSDate *now = [NSDate date];
    long long nowMs = (long long)(now.timeIntervalSince1970 * 1000);
    NSArray<NSArray<NSString *> *> *header = @[
        @[@"osver", @"Microsoft-Windows-10-Professional-build-19045-64bit"],
        @[@"os", @"pc"],
        @[@"appver", @"3.1.17.204416"],
        @[@"versioncode", @"140"],
        @[@"mobilename", @""],
        @[@"buildver", [NSString stringWithFormat:@"%lld", nowMs / 1000]],
        @[@"resolution", @"1920x1080"],
        @[@"__csrf", @""],
        @[@"channel", @"netease"],
        @[@"requestId", [NSString stringWithFormat:@"%lld_%04u", nowMs, arc4random_uniform(1000)]],
    ];
    NSMutableDictionary *headerObject = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *cookieParts = [NSMutableArray array];
    for (NSArray<NSString *> *field in header) {
        headerObject[field[0]] = field[1];
        [cookieParts addObject:[NSString stringWithFormat:@"%@=%@", YTMUNetEaseURIComponent(field[0]), YTMUNetEaseURIComponent(field[1])]];
    }
    NSMutableDictionary *bodyData = [NSMutableDictionary dictionaryWithDictionary:data ?: @{}];
    bodyData[@"e_r"] = @NO;
    bodyData[@"header"] = headerObject;
    // JSON.stringify leaves "/" alone ("AB/CD").
    NSData *bodyJSON = [NSJSONSerialization dataWithJSONObject:bodyData options:NSJSONWritingWithoutEscapingSlashes error:nil];
    NSString *body = bodyJSON ? [[NSString alloc] initWithData:bodyJSON encoding:NSUTF8StringEncoding] : nil;
    NSString *sign = body ? [self md5Hex:[NSString stringWithFormat:@"nobody/api%@use%@md5forencrypt", path, body]] : nil;
    NSString *encrypted = sign ? [self hexAESForString:[NSString stringWithFormat:@"/api%@-36cd479b6b5-%@-36cd479b6b5-%@", path, body, sign]] : nil;
    if (!encrypted.length) {
        completion(nil, [NSError errorWithDomain:@"YTMUNetEase" code:1 userInfo:@{NSLocalizedDescriptionKey: YTMULocalized(@"LYRICS_ERROR_NETEASE_CRYPTO", @"NetEase encryption failed")}]);
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/eapi%@", self.endpointBaseURL, path]]];
    request.HTTPMethod = @"POST";
    // Default NSURLRequest timeout is 60s. Without an explicit cap a
    // misbehaving NetEase API call would block the entire raw-pass
    // pipeline for a full minute. 8s is comfortable for healthy
    // responses (typically <2s) and keeps the worst-case bounded.
    request.timeoutInterval = 8.0;
    [request setValue:@"NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    // Only the header fields above: the shared session's cookie store is left
    // out, so nothing an earlier build stored (a guest) goes with it.
    request.HTTPShouldHandleCookies = NO;
    [request setValue:[cookieParts componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
    request.HTTPBody = [[NSString stringWithFormat:@"params=%@", YTMULyricsEncodeQuery(encrypted)] dataUsingEncoding:NSUTF8StringEncoding];

    // A POST: see YTMUStaleConnectionRetry.h.
    YTMUSendRetryingStaleConnection([NSURLSession sharedSession], request, ^(NSData *responseData, NSURLResponse *response, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSInteger status = http.statusCode;
        if (status < 200 || status >= 300) {
            completion(nil, [NSError errorWithDomain:@"YTMUNetEase" code:status userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld"), (long)status]}]);
            return;
        }
        id json = responseData ? [NSJSONSerialization JSONObjectWithData:responseData options:0 error:&error] : nil;
        if (![json isKindOfClass:[NSDictionary class]]) {
            completion(nil, error ?: [NSError errorWithDomain:@"YTMUNetEase" code:2 userInfo:@{NSLocalizedDescriptionKey: YTMULocalized(@"LYRICS_ERROR_NETEASE_BAD_JSON", @"NetEase returned invalid JSON")}]);
            return;
        }
        NSNumber *code = YTMULyricsJSONNumberAtPath(json, @[@"code"]);
        if (code && code.integerValue != 200) {
            id message = json[@"msg"] ?: json[@"message"];
            YTMULyricsLog(@"NetEase %@ answered code=%ld msg=%@", path, (long)code.integerValue, [message isKindOfClass:[NSString class]] ? message : @"");
            completion(nil, [NSError errorWithDomain:@"YTMUNetEase" code:code.integerValue userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_NETEASE_API_FORMAT", @"API error %ld"), (long)code.integerValue]}]);
            return;
        }
        completion(json, nil);
    });
}

- (NSDictionary *)parseSong:(id)raw {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *dict = raw;
    NSNumber *resourceId = YTMULyricsJSONNumberAtPath(dict, @[@"resourceId"]) ?: YTMULyricsJSONNumberAtPath(dict, @[@"id"]);
    NSDictionary *simple = YTMULyricsJSONDictionaryAtPath(dict, @[@"baseInfo", @"simpleSongData"]) ?: dict;
    NSString *name = YTMULyricsJSONStringAtPath(simple, @[@"name"]);
    NSArray *artists = YTMULyricsJSONArrayAtPath(simple, @[@"ar"]) ?: YTMULyricsJSONArrayAtPath(simple, @[@"artists"]) ?: @[];
    NSNumber *duration = YTMULyricsJSONNumberAtPath(simple, @[@"dt"]) ?: YTMULyricsJSONNumberAtPath(simple, @[@"duration"]);
    if (!resourceId || !name.length || !duration) return nil;
    return @{@"id": resourceId, @"name": name, @"artists": artists ?: @[], @"duration": duration};
}

#pragma mark - Rate limit

- (NSError *)rateLimitError {
    return [NSError errorWithDomain:@"YTMUNetEase" code:YTMUNetEaseRateLimitCode userInfo:@{
        NSLocalizedDescriptionKey: [NSString stringWithFormat:YTMULocalized(@"LYRICS_ERROR_NETEASE_API_FORMAT", @"API error %ld"), (long)YTMUNetEaseRateLimitCode]
    }];
}

- (BOOL)isPaused {
    return self.refusals.isPaused;
}

// A refusal while already paused came from a request sent alongside the one
// that started the pause; it does not lengthen it.
- (void)noteRefusal {
    NSTimeInterval pause = [self.refusals noteRefusalWaiting:0];
    if (pause > 0) YTMULyricsLog(@"NetEase refused a search; not asking NetEase for %.0f min", pause / 60.0);
}

- (void)noteAnswered {
    [self.refusals noteAnswered];
}

- (nullable NSArray<NSDictionary *> *)cachedSongsForKeyword:(NSString *)keyword {
    @synchronized (self.searchCache) {
        NSDictionary *entry = self.searchCache[keyword];
        if (!entry) return nil;
        if ([[NSDate date] timeIntervalSince1970] - [entry[@"at"] doubleValue] > YTMUNetEaseSearchCacheTTL) {
            [self.searchCache removeObjectForKey:keyword];
            return nil;
        }
        return entry[@"songs"];
    }
}

- (void)storeSongs:(NSArray<NSDictionary *> *)songs forKeyword:(NSString *)keyword {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    @synchronized (self.searchCache) {
        if (self.searchCache.count >= YTMUNetEaseSearchCacheLimit) {
            NSString *oldestKey = nil;
            double oldest = DBL_MAX;
            for (NSString *key in self.searchCache.allKeys) {
                double at = [self.searchCache[key][@"at"] doubleValue];
                if (now - at > YTMUNetEaseSearchCacheTTL) { [self.searchCache removeObjectForKey:key]; continue; }
                if (at < oldest) { oldest = at; oldestKey = key; }
            }
            if (self.searchCache.count >= YTMUNetEaseSearchCacheLimit && oldestKey) [self.searchCache removeObjectForKey:oldestKey];
        }
        self.searchCache[keyword] = @{@"songs": songs ?: @[], @"at": @(now)};
    }
}

// songs is empty (never nil) when error is set.
- (void)searchSongs:(NSString *)keyword completion:(void(^)(NSArray<NSDictionary *> *songs, NSError *_Nullable error))completion {
    NSString *key = keyword ?: @"";
    NSArray<NSDictionary *> *cached = [self cachedSongsForKeyword:key];
    if (cached) {
        completion(cached, nil);
        return;
    }
    if ([self isPaused]) {
        completion(@[], [self rateLimitError]);
        return;
    }
    if (![self.searchInflight beginOrJoinKey:key completion:completion]) return;
    // `cloudsearch/pc`, not the newer `search/song/list/page`: the newer one
    // wants a risk-control checkToken and refuses bursts of
    // searches (code 406); cloudsearch does not. Thirty results,
    // api-enhanced's default: cloudsearch orders by popularity, so for a
    // common title the right artist's song can come far down. Data as
    // api-enhanced's `module/cloudsearch.js` sends it.
    [self eapiPath:@"/cloudsearch/pc"
              data:@{@"s": key, @"type": @1, @"limit": @30, @"offset": @0, @"total": @YES}
        completion:^(NSDictionary *json, NSError *error) {
        NSMutableArray *parsed = [NSMutableArray array];
        if (error) {
            YTMULyricsLog(@"NetEase search failed keyword=%@ error=%@", key, error.localizedDescription);
            if (YTMUNetEaseIsRefusal(error)) [self noteRefusal];
        } else {
            NSMutableArray *rawItems = [NSMutableArray array];
            NSArray *resources = YTMULyricsJSONArrayAtPath(json, @[@"data", @"resources"]);
            NSArray *songs = YTMULyricsJSONArrayAtPath(json, @[@"result", @"songs"]);
            if ([resources isKindOfClass:[NSArray class]]) [rawItems addObjectsFromArray:resources];
            if ([songs isKindOfClass:[NSArray class]]) [rawItems addObjectsFromArray:songs];
            for (id raw in rawItems) {
                NSDictionary *song = [self parseSong:raw];
                if (song) [parsed addObject:song];
            }
            [self storeSongs:parsed forKeyword:key];
            [self noteAnswered];
        }
        for (void (^waiting)(NSArray<NSDictionary *> *, NSError *) in [self.searchInflight takeCompletionsForKey:key]) waiting(parsed, error);
    }];
}

- (BOOL)isLikelyArtistFragment:(NSString *)value {
    return YTMUNetEaseRegexTest(value ?: @"", @"(?:初音ミク|Hatsune\\s*Miku|鏡音|Kagamine|巡音|Megurine|音街ウナ|Otomachi\\s*Una|重音テト|Kasane\\s*Teto|可不|KAFU|星界|SEKAI|裏命|RIME|狐子|COKO|羽累|HARU|花隈千冬|Hanakuma\\s*Chifuyu|ナースロボ|Nurse\\s*Robot|タイプT|Type\\s*T|ずんだもん|Zundamon|KAITO|MEIKO|GUMI|IA|ONE|flower|vflower|CeVIO|VOCALOID|UTAU|SynthV|VOICEVOX|VOICEROID)");
}

- (NSArray<NSString *> *)uniqueStringsByCompact:(NSArray<NSString *> *)values {
    NSMutableArray<NSString *> *output = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *value in values ?: @[]) {
        NSString *key = YTMULyricsCompactString(value ?: @"");
        if (!key.length || [seen containsObject:key]) continue;
        [seen addObject:key];
        [output addObject:value];
    }
    return output;
}

- (NSArray<NSString *> *)uniqueStringsBySearchText:(NSArray<NSString *> *)values {
    NSMutableArray<NSString *> *output = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *value in values ?: @[]) {
        NSString *key = YTMULyricsNormalizeLoose(value ?: @"");
        if (!key.length || [seen containsObject:key]) continue;
        [seen addObject:key];
        [output addObject:value];
    }
    return output;
}

- (NSString *)stripSearchPunctuation:(NSString *)value {
    if (!value.length) return @"";
    NSMutableString *mutable = [[value stringByFoldingWithOptions:NSWidthInsensitiveSearch
                                                           locale:[NSLocale currentLocale]] mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformFullwidthHalfwidth, NO);
    NSRegularExpression *punctuation = YTMULyricsCachedRegex(@"[^\\p{L}\\p{N}\\s]+", 0);
    NSString *stripped = [punctuation stringByReplacingMatchesInString:mutable
                                                               options:0
                                                                 range:NSMakeRange(0, mutable.length)
                                                          withTemplate:@" "];
    NSRegularExpression *spaces = YTMULyricsCachedRegex(@"\\s+", 0);
    NSString *collapsed = [spaces stringByReplacingMatchesInString:stripped
                                                           options:0
                                                             range:NSMakeRange(0, stripped.length)
                                                      withTemplate:@" "];
    return [collapsed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSDictionary *)filterArtistTagValuesForTitle:(NSString *)title
                               alternativeTitle:(NSString *)alternativeTitle
                                          album:(NSString *)album
                                         artist:(NSString *)artist
                                           tags:(NSArray<NSString *> *)tags {
    NSArray<NSString *> *primaryArtistNames = YTMULyricsSplitArtists(artist, nil);
    BOOL hasFeaturedArtist = [self featuredArtistNamesFromTitles:@[title ?: @"", alternativeTitle ?: @""]].count > 0;
    NSMutableArray<NSString *> *songTitleValues = [NSMutableArray array];
    if (title.length) [songTitleValues addObject:title];
    if (alternativeTitle.length) [songTitleValues addObject:alternativeTitle];

    if (album.length) {
        BOOL albumLooksLikeTitle = NO;
        for (NSString *value in songTitleValues) {
            if (YTMULyricsSimilarity(album, value) >= 0.92) {
                albumLooksLikeTitle = YES;
                break;
            }
        }
        if (albumLooksLikeTitle) [songTitleValues addObject:album];
    }

    NSMutableArray<NSString *> *titleKeyValues = [NSMutableArray array];
    for (NSString *value in songTitleValues) {
        if (value.length) [titleKeyValues addObject:value];
        NSString *stripped = YTMULyricsStripSearchNoise(value);
        if (stripped.length) [titleKeyValues addObject:stripped];
    }
    NSArray<NSString *> *titleKeys = [self uniqueStringsByCompact:titleKeyValues];
    NSMutableArray<NSString *> *compactTitleKeys = [NSMutableArray array];
    for (NSString *value in titleKeys ?: @[]) {
        NSString *key = YTMULyricsCompactString(value);
        if (key.length) [compactTitleKeys addObject:key];
    }

    NSMutableArray<NSString *> *artistTags = [NSMutableArray array];
    NSMutableArray<NSString *> *titleTags = [NSMutableArray array];
    NSMutableArray<NSString *> *ignored = [NSMutableArray array];
    BOOL seenTitleTag = NO;
    for (NSString *tag in tags ?: @[]) {
        NSMutableArray<NSString *> *tagKeys = [NSMutableArray array];
        NSString *rawKey = YTMULyricsCompactString(tag ?: @"");
        NSString *strippedKey = YTMULyricsCompactString(YTMULyricsStripSearchNoise(tag ?: @""));
        if (rawKey.length) [tagKeys addObject:rawKey];
        if (strippedKey.length) [tagKeys addObject:strippedKey];

        BOOL titleLike = NO;
        for (NSString *tagKey in tagKeys) {
            if ([compactTitleKeys containsObject:tagKey]) {
                titleLike = YES;
                break;
            }
        }
        BOOL localizedTitleLike = !hasFeaturedArtist &&
                                  seenTitleTag &&
                                  YTMUNetEaseHasNonLatinRomanizableText(tag ?: @"") &&
                                  ![self isArtistLike:tag artistNames:primaryArtistNames] &&
                                  ![self isLikelyArtistFragment:tag];
        if (titleLike || localizedTitleLike) {
            [ignored addObject:tag ?: @""];
            [titleTags addObject:tag ?: @""];
            if (titleLike) seenTitleTag = YES;
            continue;
        }
        if (tag.length) [artistTags addObject:tag];
    }

    return @{
        @"artistTags": artistTags,
        @"titleTags": [self uniqueStringsByCompact:titleTags],
        @"ignored": ignored,
    };
}

- (NSArray<NSString *> *)featuredArtistNamesFromTitles:(NSArray<NSString *> *)titles {
    NSMutableArray<NSString *> *featured = [NSMutableArray array];
    NSRegularExpression *block = YTMULyricsCachedRegex(@"[\\(\\[\\{（【［][^\\)\\]\\}】］）]*(?:feat|ft|featuring)\\.?\\s+([^\\)\\]\\}】］）]+)[\\)\\]\\}】］）]", NSRegularExpressionCaseInsensitive);
    NSRegularExpression *tail = YTMULyricsCachedRegex(@"(?:^|[\\s\\u3000\\(（\\[])(?:feat|ft|featuring)\\.?\\s+(.+)$", NSRegularExpressionCaseInsensitive);
    for (NSString *title in titles ?: @[]) {
        if (!title.length) continue;
        NSArray<NSTextCheckingResult *> *matches = [block matchesInString:title options:0 range:NSMakeRange(0, title.length)];
        for (NSTextCheckingResult *match in matches) {
            if (match.numberOfRanges < 2) continue;
            NSString *value = [title substringWithRange:[match rangeAtIndex:1]];
            if (value.length) [featured addObject:value];
        }
        NSTextCheckingResult *tailMatch = [tail firstMatchInString:title options:0 range:NSMakeRange(0, title.length)];
        if (tailMatch && tailMatch.numberOfRanges >= 2) {
            NSString *value = [title substringWithRange:[tailMatch rangeAtIndex:1]];
            if (value.length) [featured addObject:value];
        }
    }
    return YTMULyricsSplitArtists([featured componentsJoinedByString:@","], nil);
}

- (NSArray<NSString *> *)searchArtistNamesForArtistNames:(NSArray<NSString *> *)artistNames
                                     featuredArtistNames:(NSArray<NSString *> *)featuredArtistNames {
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    NSUInteger primaryCount = MIN((NSUInteger)2, artistNames.count);
    for (NSUInteger idx = 0; idx < primaryCount; idx++) {
        NSString *artist = artistNames[idx];
        if (artist.length) [values addObject:artist];
        NSString *withoutPunctuation = [self stripSearchPunctuation:artist];
        if (withoutPunctuation.length && ![withoutPunctuation isEqualToString:artist]) {
            [values addObject:withoutPunctuation];
        }
    }
    for (NSString *featured in featuredArtistNames ?: @[]) {
        if (featured.length) [values addObject:featured];
    }
    NSArray<NSString *> *unique = [self uniqueStringsBySearchText:values];
    return unique.count > 4 ? [unique subarrayWithRange:NSMakeRange(0, 4)] : unique;
}

- (BOOL)isArtistLike:(NSString *)fragment artistNames:(NSArray<NSString *> *)artistNames {
    NSString *key = YTMULyricsCompactString(fragment ?: @"");
    if (!key.length) return YES;
    if ([self isLikelyArtistFragment:fragment]) return YES;
    for (NSString *artist in artistNames ?: @[]) {
        NSString *artistKey = YTMULyricsCompactString(artist);
        if (!artistKey.length) continue;
        if ([key isEqualToString:artistKey] ||
            (key.length >= 3 && [artistKey containsString:key]) ||
            (artistKey.length >= 3 && [key containsString:artistKey]) ||
            YTMULyricsSimilarity(fragment, artist) >= 0.90) {
            return YES;
        }
    }
    return NO;
}

- (NSString *)cleanTitleFragment:(NSString *)fragment artistNames:(NSArray<NSString *> *)artistNames {
    NSString *clean = YTMULyricsStripSearchNoise(fragment ?: @"");
    if (!clean.length) return @"";

    NSRegularExpression *brackets = YTMULyricsCachedRegex(@"[\\(\\[\\{（【［]([^\\)\\]\\}）】］]+)[\\)\\]\\}）】］]", 0);
    NSMutableString *mutable = [clean mutableCopy];
    NSArray<NSTextCheckingResult *> *matches = [brackets matchesInString:clean options:0 range:NSMakeRange(0, clean.length)];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        if (match.numberOfRanges < 2) continue;
        NSString *content = [clean substringWithRange:[match rangeAtIndex:1]];
        if ([self isArtistLike:content artistNames:artistNames]) {
            [mutable replaceCharactersInRange:match.range withString:@" "];
        }
    }

    NSRegularExpression *spaces = YTMULyricsCachedRegex(@"\\s+", 0);
    NSString *out = [spaces stringByReplacingMatchesInString:mutable options:0 range:NSMakeRange(0, mutable.length) withTemplate:@" "];
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSArray<NSString *> *)splitTitle:(NSString *)title artistNames:(NSArray<NSString *> *)artistNames {
    NSString *cleaned = [self cleanTitleFragment:title artistNames:artistNames];
    if (!cleaned.length) return @[];

    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:cleaned];
    NSRegularExpression *quoted = YTMULyricsCachedRegex(@"[「『](.+?)[」』]", 0);
    NSArray<NSTextCheckingResult *> *quoteMatches = [quoted matchesInString:cleaned options:0 range:NSMakeRange(0, cleaned.length)];
    for (NSTextCheckingResult *match in quoteMatches) {
        if (match.numberOfRanges < 2) continue;
        NSString *part = [self cleanTitleFragment:[cleaned substringWithRange:[match rangeAtIndex:1]] artistNames:artistNames];
        if (part.length) [parts addObject:part];
    }

    NSRegularExpression *delimiter = YTMULyricsCachedRegex(@"\\s+[-–—]\\s+|\\s+[/|]\\s+|[／｜│]|\\s+:\\s+|[：]", 0);
    NSString *split = [delimiter stringByReplacingMatchesInString:cleaned options:0 range:NSMakeRange(0, cleaned.length) withTemplate:@"\n"];
    for (NSString *raw in [split componentsSeparatedByString:@"\n"]) {
        NSString *part = [self cleanTitleFragment:raw artistNames:artistNames];
        if (part.length) [parts addObject:part];
    }

    NSMutableArray<NSString *> *unique = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *part in parts) {
        NSString *key = YTMULyricsCompactString(part);
        if (key.length <= 1 || [seen containsObject:key]) continue;
        if (YTMUNetEaseRegexTest(part, @"\\b(?:official|music\\s*video|mv|pv|lyric|audio)\\b")) continue;
        if ([self isArtistLike:part artistNames:artistNames]) continue;
        [seen addObject:key];
        [unique addObject:part];
    }
    return unique;
}

- (NSArray<NSDictionary *> *)titleCandidatesForInfo:(YTMULyricsSearchInfo *)info
                                        artistNames:(NSArray<NSString *> *)artistNames
                                          titleTags:(NSArray<NSString *> *)titleTags {
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    void (^addCandidate)(NSString *, CGFloat, BOOL) = ^(NSString *title, CGFloat weight, BOOL withArtist) {
        NSString *clean = [self cleanTitleFragment:title artistNames:artistNames];
        NSString *key = YTMULyricsCompactString(clean);
        if (!key.length || [self isArtistLike:clean artistNames:artistNames]) return;
        [candidates addObject:@{@"title": clean, @"weight": @(weight), @"withArtist": @(withArtist)}];
    };

    NSMutableArray<NSString *> *rawSourceTitles = [NSMutableArray array];
    if (info.title.length) [rawSourceTitles addObject:info.title];
    if (info.alternativeTitle.length) [rawSourceTitles addObject:info.alternativeTitle];
    for (NSString *tag in titleTags ?: @[]) {
        if (tag.length) [rawSourceTitles addObject:tag];
    }
    NSArray *sourceTitles = [self uniqueStringsByCompact:rawSourceTitles];
    for (NSString *sourceTitle in sourceTitles) {
        if (!sourceTitle.length) continue;
        BOOL sourceLooksSplit = YTMUNetEaseRegexTest(YTMULyricsStripSearchNoise(sourceTitle), @"\\s+[-–—]\\s+|\\s+[/|]\\s+|[／｜│]|\\s+:\\s+|[：]");
        addCandidate(sourceTitle, sourceLooksSplit ? 0.62 : 0.88, NO);

        NSArray<NSString *> *parts = [self splitTitle:sourceTitle artistNames:artistNames];
        for (NSUInteger idx = 0; idx < parts.count; idx++) {
            NSString *part = parts[idx];
            BOOL hasCJK = YTMUNetEaseHasJapaneseOrCJK(part);
            CGFloat weight = idx == 0 ? (hasCJK ? 1.28 : 1.12) : (hasCJK ? 0.96 : 0.78);
            addCandidate(part, weight, YES);
        }
    }

    [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        CGFloat a = [left[@"weight"] doubleValue];
        CGFloat b = [right[@"weight"] doubleValue];
        if (a > b) return NSOrderedAscending;
        if (a < b) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<NSDictionary *> *unique = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary *candidate in candidates) {
        NSString *key = YTMULyricsCompactString(candidate[@"title"] ?: @"");
        if (!key.length || [seen containsObject:key]) continue;
        [seen addObject:key];
        [unique addObject:candidate];
        if (unique.count >= 8) break;
    }
    return unique;
}

- (YTMUNetEaseSearchContext *)searchContextForInfo:(YTMULyricsSearchInfo *)info {
    NSDictionary *tagGroups = [self filterArtistTagValuesForTitle:info.title
                                                 alternativeTitle:info.alternativeTitle
                                                            album:info.album
                                                           artist:info.artist
                                                             tags:info.tags];
    NSArray *artistTags = tagGroups[@"artistTags"] ?: @[];
    YTMUNetEaseSearchContext *context = [[YTMUNetEaseSearchContext alloc] init];
    context.titleTags = tagGroups[@"titleTags"] ?: @[];
    context.artists = YTMULyricsSplitArtists(info.artist, artistTags);
    context.featured = [self featuredArtistNamesFromTitles:@[info.title ?: @"", info.alternativeTitle ?: @""]];
    context.titleCandidates = [self titleCandidatesForInfo:info artistNames:context.artists titleTags:context.titleTags];
    return context;
}

- (NSArray<NSString *> *)keywordsForInfo:(YTMULyricsSearchInfo *)info {
    return [self keywordsForInfo:info context:[self searchContextForInfo:info]];
}

- (NSArray<NSString *> *)keywordsForInfo:(YTMULyricsSearchInfo *)info context:(YTMUNetEaseSearchContext *)context {
    NSArray *artists = context.artists;
    NSArray *featured = context.featured;
    NSArray *titleTags = context.titleTags;
    NSArray<NSDictionary *> *titles = context.titleCandidates;
    NSArray<NSString *> *searchArtists = [self searchArtistNamesForArtistNames:artists featuredArtistNames:featured];
    NSMutableArray *keywords = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *candidate in titles) {
        NSString *title = candidate[@"title"] ?: @"";
        NSString *key = YTMULyricsCompactString(title);
        if (key.length && ![seen containsObject:key]) {
            [seen addObject:key];
            [keywords addObject:title];
        }
        if (![candidate[@"withArtist"] boolValue]) continue;
        for (NSString *artist in searchArtists) {
            NSString *combined = [NSString stringWithFormat:@"%@ %@", title, artist];
            NSString *combinedKey = YTMULyricsCompactString(combined);
            if (combinedKey.length && ![seen containsObject:combinedKey]) {
                [seen addObject:combinedKey];
                [keywords addObject:combined];
            }
        }
        if (keywords.count >= 16) break;
    }
    YTMULyricsLog(@"NetEase prepared search candidates=%lu keywords=%@ artists=%@ titleTags=%@ featured=%@",
                  (unsigned long)titles.count,
                  keywords,
                  artists,
                  titleTags,
                  featured);
    return keywords;
}

- (NSDictionary *)bestTitleScoreForSongTitle:(NSString *)songTitle candidates:(NSArray<NSDictionary *> *)candidates fallbackInfo:(YTMULyricsSearchInfo *)info {
    CGFloat bestScore = MAX(YTMULyricsSimilarity(info.title, songTitle), YTMULyricsSimilarity(info.alternativeTitle, songTitle));
    NSString *bestTitle = info.title ?: @"";
    for (NSDictionary *candidate in candidates) {
        NSString *title = candidate[@"title"] ?: @"";
        CGFloat weight = [candidate[@"weight"] doubleValue];
        CGFloat score = MIN(1.0, YTMULyricsSimilarity(title, songTitle) * MAX(0.1, weight));
        if (score > bestScore) {
            bestScore = score;
            bestTitle = title;
        }
    }
    return @{@"score": @(bestScore), @"title": bestTitle ?: @""};
}

- (CGFloat)artistScoreForSong:(NSDictionary *)song artistNames:(NSArray<NSString *> *)artistNames {
    NSArray *rawArtists = YTMULyricsJSONArrayAtPath(song, @[@"artists"]);
    CGFloat best = 0;
    for (id item in rawArtists) {
        NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:YTMULyricsJSONStringAtPath(item, @[@"name"]) ?: @""];
        [names addObjectsFromArray:YTMUNetEaseArtistAliases(item)];
        for (NSString *name in names) {
            for (NSString *artist in artistNames) {
                best = MAX(best, YTMULyricsNameSimilarity(name, artist));
            }
        }
    }
    return artistNames.count ? best : 0.5;
}

- (BOOL)isAllowedStrictRankedSong:(NSDictionary *)item hasComparableDuration:(BOOL)hasDuration hasArtistNames:(BOOL)hasArtists {
    CGFloat titleScore = [item[@"titleScore"] doubleValue];
    CGFloat artistScore = [item[@"artistScore"] doubleValue];
    NSTimeInterval durationDelta = [item[@"durationDelta"] doubleValue];
    CGFloat score = [item[@"score"] doubleValue];
    BOOL latinOnlyTitle = [item[@"latinOnlyTitle"] boolValue];
    BOOL ambiguousLatinTitle = [item[@"ambiguousLatinTitle"] boolValue];

    if (titleScore < YTMUNetEaseStrictMinTitle) return NO;
    if (hasDuration && durationDelta > YTMUNetEaseStrictMaxDurationDelta) return NO;
    if (hasDuration && durationDelta > YTMUNetEaseStrictSoftDurationDelta && titleScore < YTMUNetEaseStrictTitleForSoftDuration) return NO;
    if (artistScore < YTMUNetEaseStrictMinArtist && titleScore < YTMUNetEaseStrictTitleOverridesArtist) return NO;
    if (latinOnlyTitle && hasArtists && artistScore < YTMUNetEaseStrictMinArtist) return NO;
    if (ambiguousLatinTitle && artistScore < YTMUNetEaseStrictMinArtistAmbiguousLatin) return NO;
    return score >= YTMUNetEaseStrictMinScore;
}

- (BOOL)isAllowedInexactRankedSong:(NSDictionary *)item hasComparableDuration:(BOOL)hasDuration hasArtistNames:(BOOL)hasArtists {
    CGFloat titleScore = [item[@"titleScore"] doubleValue];
    CGFloat artistScore = [item[@"artistScore"] doubleValue];
    NSTimeInterval durationDelta = [item[@"durationDelta"] doubleValue];
    CGFloat score = [item[@"score"] doubleValue];
    BOOL latinOnlyTitle = [item[@"latinOnlyTitle"] boolValue];
    BOOL ambiguousLatinTitle = [item[@"ambiguousLatinTitle"] boolValue];

    if (titleScore < YTMUNetEaseInexactMinTitle) return NO;
    if (hasDuration && durationDelta > YTMUNetEaseInexactMaxDurationDelta) return NO;
    if (titleScore < YTMUNetEaseInexactTitleNeedsArtistBelow && artistScore < YTMUNetEaseInexactMinArtist) return NO;
    if (latinOnlyTitle && hasArtists && artistScore < YTMUNetEaseInexactMinArtist && titleScore < YTMUNetEaseInexactLatinTitleOverride) return NO;
    if (ambiguousLatinTitle && artistScore < YTMUNetEaseInexactMinArtistAmbiguousLatin) return NO;
    return score >= YTMUNetEaseInexactMinScore;
}

- (NSArray<NSDictionary *> *)candidateSongsFromSongs:(NSArray<NSDictionary *> *)songs info:(YTMULyricsSearchInfo *)info {
    return [self candidateSongsFromSongs:songs info:info context:[self searchContextForInfo:info]];
}

- (NSArray<NSDictionary *> *)candidateSongsFromSongs:(NSArray<NSDictionary *> *)songs
                                                info:(YTMULyricsSearchInfo *)info
                                             context:(YTMUNetEaseSearchContext *)context {
    NSArray *artists = context.artists;
    NSArray *featured = context.featured;
    NSMutableArray<NSString *> *scoreArtistValues = [NSMutableArray arrayWithArray:artists ?: @[]];
    [scoreArtistValues addObjectsFromArray:featured ?: @[]];
    NSArray *scoreArtistNames = [self uniqueStringsBySearchText:scoreArtistValues];
    NSArray *titleCandidates = context.titleCandidates;
    NSMutableArray<NSDictionary *> *ranked = [NSMutableArray array];
    BOOL hasDuration = isfinite(info.duration) && info.duration > 0;
    BOOL searchingInstrumental = YTMULyricsTitleIsInstrumentalVersion(info.title) || YTMULyricsTitleIsInstrumentalVersion(info.alternativeTitle);
    for (id candidate in songs) {
        if (![candidate isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *song = candidate;
        NSString *name = YTMULyricsJSONStringAtPath(song, @[@"name"]) ?: @"";
        // "(instrumental)" / "off vocal" strip to the same title as the
        // sung version, and their lyrics are a placeholder line or two.
        if (YTMULyricsTitleIsInstrumentalVersion(name) && !searchingInstrumental) continue;
        NSString *cleanName = YTMULyricsStripSearchNoise(name);
        NSDictionary *titleMatch = [self bestTitleScoreForSongTitle:cleanName candidates:titleCandidates fallbackInfo:info];
        CGFloat titleScore = [titleMatch[@"score"] doubleValue];
        NSString *bestTitle = titleMatch[@"title"] ?: @"";
        CGFloat artistScore = [self artistScoreForSong:song artistNames:scoreArtistNames];
        NSTimeInterval duration = [YTMULyricsJSONNumberAtPath(song, @[@"duration"]) doubleValue] / 1000.0;
        NSTimeInterval delta = hasDuration ? fabs(duration - info.duration) : 0;
        BOOL latinOnlyTitle = YTMUNetEaseHasLatin(bestTitle.length ? bestTitle : info.title) && !YTMUNetEaseHasJapaneseOrCJK(bestTitle.length ? bestTitle : info.title);
        BOOL ambiguousLatinTitle = latinOnlyTitle && YTMULyricsCompactString(bestTitle.length ? bestTitle : info.title).length <= 6;
        CGFloat durationScore = hasDuration ? MAX(0, 1 - delta / YTMUNetEaseDurationDecaySeconds) : YTMUNetEaseDurationScoreWhenUnknown;
        CGFloat score = titleScore * YTMUNetEaseWeightTitle + artistScore * YTMUNetEaseWeightArtist + durationScore * YTMUNetEaseWeightDuration;
        // A remix or a cover strips to the song's own title and often lists
        // first ("Tightrope (VELTO Remix)" above three "Tightrope"s); it
        // goes after the song itself, and is still there when it is all
        // NetEase has.
        BOOL unaskedVersion = YTMULyricsTitleIsUnaskedVersion(name, @[info.title ?: @"", info.alternativeTitle ?: @""]);
        [ranked addObject:@{
            @"song": song,
            @"titleScore": @(titleScore),
            @"artistScore": @(artistScore),
            @"durationDelta": @(delta),
            @"score": @(score),
            @"rank": @(score - (unaskedVersion ? YTMUNetEaseUnaskedVersionPenalty : 0)),
            @"ambiguousLatinTitle": @(ambiguousLatinTitle),
            @"latinOnlyTitle": @(latinOnlyTitle),
        }];
    }

    [ranked sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        CGFloat a = [left[@"rank"] doubleValue];
        CGFloat b = [right[@"rank"] doubleValue];
        if (fabs(b - a) > YTMUNetEaseScoreTieWindow) {
            if (a > b) return NSOrderedAscending;
            if (a < b) return NSOrderedDescending;
        }
        NSTimeInterval leftDelta = [left[@"durationDelta"] doubleValue];
        NSTimeInterval rightDelta = [right[@"durationDelta"] doubleValue];
        if (leftDelta < rightDelta) return NSOrderedAscending;
        if (leftDelta > rightDelta) return NSOrderedDescending;
        // Exact ties: order by song id so the pick is stable across plays
        // (the input comes from a dictionary's allValues, whose order is
        // arbitrary, and sortUsingComparator: is not stable).
        NSNumber *leftId = YTMULyricsJSONNumberAtPath(left[@"song"], @[@"id"]) ?: @0;
        NSNumber *rightId = YTMULyricsJSONNumberAtPath(right[@"song"], @[@"id"]) ?: @0;
        return [leftId compare:rightId];
    }];

    BOOL hasArtists = scoreArtistNames.count > 0;
    NSMutableArray<NSDictionary *> *strictMatches = [NSMutableArray array];
    NSMutableSet<NSNumber *> *strictIds = [NSMutableSet set];
    for (NSDictionary *item in ranked) {
        if (![self isAllowedStrictRankedSong:item hasComparableDuration:hasDuration hasArtistNames:hasArtists]) continue;
        NSMutableDictionary *match = [item mutableCopy];
        match[@"strict"] = @YES;
        [strictMatches addObject:match];
        NSNumber *songId = YTMULyricsJSONNumberAtPath(item[@"song"], @[@"id"]);
        if (songId) [strictIds addObject:songId];
    }

    NSMutableArray<NSDictionary *> *matches = [NSMutableArray arrayWithArray:strictMatches];
    for (NSDictionary *item in ranked) {
        NSNumber *songId = YTMULyricsJSONNumberAtPath(item[@"song"], @[@"id"]);
        if (songId && [strictIds containsObject:songId]) continue;
        if (![self isAllowedInexactRankedSong:item hasComparableDuration:hasDuration hasArtistNames:hasArtists]) continue;
        NSMutableDictionary *match = [item mutableCopy];
        match[@"strict"] = @NO;
        [matches addObject:match];
    }

    NSMutableArray *debugTop = [NSMutableArray array];
    for (NSUInteger idx = 0; idx < MIN((NSUInteger)8, ranked.count); idx++) {
        NSDictionary *item = ranked[idx];
        NSDictionary *song = item[@"song"];
        NSMutableArray *names = [NSMutableArray array];
        for (id artist in YTMULyricsJSONArrayAtPath(song, @[@"artists"]) ?: @[]) {
            NSString *artistName = YTMULyricsJSONStringAtPath(artist, @[@"name"]);
            if (artistName.length) [names addObject:artistName];
        }
        [debugTop addObject:@{
            @"id": YTMULyricsJSONNumberAtPath(song, @[@"id"]) ?: @0,
            @"title": YTMULyricsJSONStringAtPath(song, @[@"name"]) ?: @"",
            @"artists": names,
            @"titleScore": item[@"titleScore"] ?: @0,
            @"artistScore": item[@"artistScore"] ?: @0,
            @"durationDelta": item[@"durationDelta"] ?: @0,
            @"score": item[@"score"] ?: @0,
        }];
    }
    YTMULyricsLog(@"NetEase ranked results count=%lu matches=%lu scoreArtists=%@ top=%@",
                  (unsigned long)ranked.count,
                  (unsigned long)matches.count,
                  scoreArtistNames,
                  debugTop);
    return matches;
}

// The other names NetEase files these artists under, from each artist's own
// record (a song search leaves them out). Asked only when the matched song's
// artist does not resemble the player's — the channel "kawakaze" uploading
// 川風邪's 帰郷 — and remembered per artist for the run; nothing is sent
// while NetEase is refusing searches.
- (void)fetchAliasesForArtistIds:(NSArray<NSNumber *> *)artistIds completion:(void(^)(NSArray<NSString *> *aliases))completion {
    NSMutableArray<NSString *> *aliases = [NSMutableArray array];
    dispatch_group_t group = dispatch_group_create();
    for (NSNumber *artistId in [artistIds subarrayWithRange:NSMakeRange(0, MIN(artistIds.count, (NSUInteger)3))]) {
        NSArray<NSString *> *cached = nil;
        @synchronized (self.artistAliasCache) { cached = self.artistAliasCache[artistId]; }
        if (cached) {
            @synchronized (aliases) { [aliases addObjectsFromArray:cached]; }
            continue;
        }
        if ([self isPaused]) continue;
        dispatch_group_enter(group);
        NSString *key = artistId.stringValue;
        void (^done)(NSArray<NSString *> *) = ^(NSArray<NSString *> *names) {
            @synchronized (aliases) { [aliases addObjectsFromArray:names ?: @[]]; }
            dispatch_group_leave(group);
        };
        if (![self.artistInflight beginOrJoinKey:key completion:done]) continue;
        // api-enhanced's `module/artist_detail.js`.
        [self eapiPath:@"/artist/head/info/get" data:@{@"id": artistId} completion:^(NSDictionary *json, NSError *error) {
            NSDictionary *artist = error ? nil : YTMULyricsJSONDictionaryAtPath(json, @[@"data", @"artist"]);
            NSArray<NSString *> *names = nil;
            if (artist) {
                names = YTMUNetEaseArtistAliases(artist);
                @synchronized (self.artistAliasCache) {
                    if (self.artistAliasCache.count > 500) [self.artistAliasCache removeAllObjects];
                    self.artistAliasCache[artistId] = names;
                }
            }
            YTMULyricsLog(@"NetEase artist aliases id=%@ aliases=%@ error=%@", key, names ?: @"(failed)", error.localizedDescription ?: @"-");
            for (void (^waiter)(NSArray<NSString *> *) in [self.artistInflight takeCompletionsForKey:key]) waiter(names);
        }];
    }
    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        completion(aliases);
    });
}

- (void)getLyric:(NSNumber *)songId completion:(void(^)(NSDictionary *lyric))completion {
    // api-enhanced's `module/lyric_new.js`: lrc, tlyric (translation),
    // romalrc, yrc (word timings) and their versions, as the old -1 flags
    // also brought.
    [self eapiPath:@"/song/lyric/v1"
              data:@{@"id": songId, @"cp": @NO, @"tv": @0, @"lv": @0, @"rv": @0, @"kv": @0, @"yv": @0, @"ytv": @0, @"yrv": @0}
        completion:^(NSDictionary *json, NSError *error) {
        completion(error ? nil : json);
    }];
}

- (NSString *)timeStringForMilliseconds:(NSTimeInterval)timeInMs {
    NSInteger totalMs = MAX(0, (NSInteger)llround(timeInMs));
    return [NSString stringWithFormat:@"%02ld:%02ld.%02ld",
            (long)(totalMs / 60000),
            (long)((totalMs % 60000) / 1000),
            (long)((totalMs % 1000) / 10)];
}

- (BOOL)isNetEaseCreditLine:(NSString *)text timeInMs:(NSTimeInterval)timeInMs {
    if (timeInMs > 12000) return NO;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) return NO;
    // The role can carry a suffix before the colon: "混音工程师 : …",
    // "母带工程师 : …", "吉他手 : …". A song NetEase has no words for can come
    // back as these lines alone, which used to show as two lines of synced
    // "lyrics" (ひるのおと by Inlet) while LRCLIB had the words.
    return YTMUNetEaseRegexTest(trimmed, @"^(?:作词|作詞|词|詞|作曲|曲|编曲|編曲|制作人|制作|製作|监制|監製|出品|发行|發行|企划|企劃|策划|策劃|和声|和聲|和音|混音|缩混|縮混|母带|母帶|录音|錄音|人声|人聲|调教|調教|调音|調音|吉他|贝斯|貝斯|鼓|钢琴|鋼琴|键盘|鍵盤|弦乐|弦樂|编程|編程|OP|SP|Lyricist|Composer|Arranger|Producer|Mix(?:ing|ed)?|Master(?:ing|ed)?|Vocal|Guitar|Bass|Drums)(?:工程师|工程師|师|師|编写|編寫|者|人|手|\\s*by)?\\s*[:：]");
}

- (NSArray<YTMULyricLine *> *)normalizedNetEaseLines:(NSArray<YTMULyricLine *> *)sourceLines {
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray arrayWithCapacity:sourceLines.count];
    for (YTMULyricLine *line in sourceLines ?: @[]) {
        if (line) [lines addObject:[line copy]];
    }

    [lines sortUsingComparator:^NSComparisonResult(YTMULyricLine *a, YTMULyricLine *b) {
        if (a.timeInMs < b.timeInMs) return NSOrderedAscending;
        if (a.timeInMs > b.timeInMs) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    for (NSUInteger idx = 0; idx < lines.count; idx++) {
        YTMULyricLine *line = lines[idx];
        if (idx + 1 < lines.count) {
            line.durationMs = MAX(0, lines[idx + 1].timeInMs - line.timeInMs);
        } else if (!isfinite(line.durationMs) || line.durationMs <= 0) {
            line.durationMs = 3500;
        }
    }
    if (lines.firstObject && lines.firstObject.timeInMs > 300) {
        YTMULyricLine *empty = [YTMULyricLine lineWithTime:@"00:00.00"
                                                  timeInMs:0
                                                durationMs:lines.firstObject.timeInMs
                                                      text:@""];
        [lines insertObject:empty atIndex:0];
    }
    return lines;
}

- (NSArray<YTMULyricLine *> *)parseNetEaseJSONLyrics:(NSString *)lyrics {
    if (!lyrics.length) return @[];
    NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray array];
    for (NSString *rawLine in [lyrics componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!line.length || ![line hasPrefix:@"{"]) continue;
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSError *error = nil;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
        if (![json isKindOfClass:[NSDictionary class]]) continue;
        NSNumber *time = YTMULyricsJSONNumberAtPath(json, @[@"t"]);
        NSArray *segments = YTMULyricsJSONArrayAtPath(json, @[@"c"]);
        if (!time || ![segments isKindOfClass:[NSArray class]]) continue;

        NSMutableString *text = [NSMutableString string];
        for (id segment in segments) {
            NSString *piece = YTMULyricsJSONStringAtPath(segment, @[@"tx"]);
            if (piece.length) [text appendString:piece];
        }
        NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSTimeInterval timeInMs = time.doubleValue;
        if ([self isNetEaseCreditLine:trimmed timeInMs:timeInMs]) continue;
        [lines addObject:[YTMULyricLine lineWithTime:[self timeStringForMilliseconds:timeInMs]
                                            timeInMs:timeInMs
                                          durationMs:INFINITY
                                                text:trimmed]];
    }
    return [self normalizedNetEaseLines:lines];
}

- (NSArray<YTMULyricLine *> *)parseNetEaseLyrics:(NSString *)lyrics {
    NSArray<YTMULyricLine *> *lrcLines = [YTMULRCParser parseLRC:[YTMULRCParser stripNetEaseMetadata:lyrics]];
    NSMutableArray<YTMULyricLine *> *kept = [NSMutableArray array];
    BOOL hasText = NO;
    for (YTMULyricLine *line in lrcLines ?: @[]) {
        NSString *text = [line.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([self isNetEaseCreditLine:line.text timeInMs:line.timeInMs]) continue;
        [kept addObject:line];
        if (text.length) hasText = YES;
    }
    if (hasText) return [self normalizedNetEaseLines:kept];
    return [self parseNetEaseJSONLyrics:lyrics];
}

- (NSString *)plainLyricsFromLines:(NSArray<YTMULyricLine *> *)lines {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:lines.count];
    for (YTMULyricLine *line in lines) {
        NSString *text = [line.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length) [parts addObject:text];
    }
    return [parts componentsJoinedByString:@"\n"];
}

- (NSArray<NSString *> *)romanizedTextsFromLyrics:(NSString *)romanizedLyrics sourceLines:(NSArray<YTMULyricLine *> *)sourceLines {
    if (!romanizedLyrics.length || !sourceLines.count) return @[];
    NSArray<YTMULyricLine *> *romanizedLines = [YTMULRCParser parseLRC:romanizedLyrics];
    if (!romanizedLines.count) return @[];

    NSMutableArray<NSString *> *aligned = [NSMutableArray arrayWithCapacity:sourceLines.count];
    for (NSUInteger i = 0; i < sourceLines.count; i++) [aligned addObject:@""];

    if (romanizedLines.count == sourceLines.count) {
        for (NSUInteger i = 0; i < sourceLines.count; i++) {
            aligned[i] = romanizedLines[i].text ?: @"";
        }
        return aligned;
    }

    NSMutableSet<NSNumber *> *used = [NSMutableSet set];
    for (NSUInteger idx = 0; idx < sourceLines.count; idx++) {
        YTMULyricLine *source = sourceLines[idx];
        if (![source.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) continue;
        NSUInteger bestIndex = NSNotFound;
        NSTimeInterval bestDelta = DBL_MAX;
        for (NSUInteger r = 0; r < romanizedLines.count; r++) {
            if ([used containsObject:@(r)]) continue;
            YTMULyricLine *roman = romanizedLines[r];
            NSString *text = [roman.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!text.length) continue;
            NSTimeInterval delta = fabs(roman.timeInMs - source.timeInMs);
            if (delta < bestDelta) {
                bestDelta = delta;
                bestIndex = r;
            }
        }
        if (bestIndex != NSNotFound && bestDelta <= 500.0) {
            aligned[idx] = romanizedLines[bestIndex].text ?: @"";
            [used addObject:@(bestIndex)];
        }
    }
    return aligned;
}

// The AMLL lyrics for a NetEase song, or none. A 404 means the library has
// no file for it; anything else that fails moves on to the next mirror.
- (void)fetchWordLibraryLinesForSongId:(NSNumber *)songId
                             baseIndex:(NSUInteger)index
                            completion:(void (^)(NSArray<YTMULyricLine *> *lines))completion {
    NSArray<NSString *> *bases = self.wordLibraryBaseURLs ?: @[];
    if (index >= bases.count) {
        completion(@[]);
        return;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"%@/ncm-lyrics/%@.ttml", bases[index], songId]];
    if (!url) {
        completion(@[]);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    // Short: NetEase's answer waits for this one.
    request.timeoutInterval = 5.0;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status == 404) {
            completion(@[]);
            return;
        }
        if (error || status < 200 || status >= 300) {
            YTMULyricsLog(@"NetEase word library unreachable base=%@ status=%ld error=%@", bases[index], (long)status, error.localizedDescription ?: @"");
            [self fetchWordLibraryLinesForSongId:songId baseIndex:index + 1 completion:completion];
            return;
        }
        NSString *ttml = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        completion(YTMUWordLyricsLinesFromTTML(ttml, NULL));
    }] resume];
}

- (void)resolveCandidateMatches:(NSArray<NSDictionary *> *)matches
                           index:(NSUInteger)index
                            info:(YTMULyricsSearchInfo *)info
                      completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    if (index >= matches.count) {
        completion(nil, nil);
        return;
    }

    NSDictionary *match = matches[index];
    NSDictionary *best = match[@"song"];
    NSNumber *songId = YTMULyricsJSONNumberAtPath(best, @[@"id"]);
    if (!songId) {
        [self resolveCandidateMatches:matches index:index + 1 info:info completion:completion];
        return;
    }

    // NetEase's lyrics and the AMLL file for the same song, side by side.
    __block NSDictionary *lyricJSON = nil;
    __block NSArray<YTMULyricLine *> *libraryLines = @[];
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_enter(group);
    [self getLyric:songId completion:^(NSDictionary *lyric) {
        lyricJSON = lyric;
        dispatch_group_leave(group);
    }];
    dispatch_group_enter(group);
    [self fetchWordLibraryLinesForSongId:songId baseIndex:0 completion:^(NSArray<YTMULyricLine *> *lines) {
        libraryLines = lines ?: @[];
        dispatch_group_leave(group);
    }];
    // The song's artist under another name than the player's: ask NetEase
    // what else it calls that artist, alongside the lyrics.
    __block NSArray<NSString *> *recordAliases = @[];
    NSMutableArray<NSNumber *> *artistIds = [NSMutableArray array];
    for (id artist in YTMULyricsJSONArrayAtPath(best, @[@"artists"]) ?: @[]) {
        NSNumber *artistId = YTMULyricsJSONNumberAtPath(artist, @[@"id"]);
        if (artistId.longLongValue > 0) [artistIds addObject:artistId];
    }
    if (info.artist.length && artistIds.count &&
        [match[@"titleScore"] doubleValue] >= YTMUNetEaseArtistAliasLookupTitleAtLeast &&
        [match[@"artistScore"] doubleValue] < YTMUNetEaseArtistAliasLookupBelow) {
        dispatch_group_enter(group);
        [self fetchAliasesForArtistIds:artistIds completion:^(NSArray<NSString *> *aliases) {
            recordAliases = aliases ?: @[];
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSDictionary *lyric = lyricJSON;
        NSString *rawLyrics = YTMULyricsJSONStringAtPath(lyric, @[@"lrc", @"lyric"]) ?: @"";
        NSArray<YTMULyricLine *> *parsedLines = [self parseNetEaseLyrics:rawLyrics];
        // The LRC lines stay what is shown (the translation and romanization
        // line up with them); AMLL or the yrc only lends them word timings,
        // whichever matches more of them (AMLL on a tie: people check it).
        NSString *wordLyrics = YTMULyricsJSONStringAtPath(lyric, @[@"yrc", @"lyric"]) ?: @"";
        NSUInteger wordSource = NSNotFound;
        if (parsedLines.count) {
            NSArray<YTMULyricLine *> *yrcLines = wordLyrics.length ? YTMUWordLyricsLinesFromNetEaseYRC(wordLyrics) : @[];
            parsedLines = YTMUWordLyricsAttachBest(parsedLines, @[libraryLines, yrcLines], &wordSource);
        }
        NSString *plainLyrics = [self plainLyricsFromLines:parsedLines];
        if (!plainLyrics.length || YTMUNetEaseLyricsAreNoLyricsNotice(plainLyrics)) {
            YTMULyricsLog(@"NetEase skipped empty lyric id=%@ title=%@ rawLength=%lu",
                          songId,
                          YTMULyricsJSONStringAtPath(best, @[@"name"]) ?: @"",
                          (unsigned long)rawLyrics.length);
            [self resolveCandidateMatches:matches index:index + 1 info:info completion:completion];
            return;
        }

        NSString *translation = [YTMULRCParser stripNetEaseMetadata:YTMULyricsJSONStringAtPath(lyric, @[@"tlyric", @"lyric"]) ?: @""];
        YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
        result.sourceName = [self providerName];
        result.title = YTMULyricsJSONStringAtPath(best, @[@"name"]) ?: info.title;
        NSMutableArray *artistNames = [NSMutableArray array];
        NSMutableArray *artistAliases = [NSMutableArray array];
        for (id artist in YTMULyricsJSONArrayAtPath(best, @[@"artists"]) ?: @[]) {
            NSString *name = YTMULyricsJSONStringAtPath(artist, @[@"name"]);
            if (name.length) [artistNames addObject:name];
            [artistAliases addObjectsFromArray:YTMUNetEaseArtistAliases(artist)];
        }
        for (NSString *alias in recordAliases) if (![artistAliases containsObject:alias]) [artistAliases addObject:alias];
        result.artistAliases = artistAliases;
        result.artists = artistNames.count ? artistNames : (info.artist.length ? @[info.artist] : @[]);
        result.plainLyrics = plainLyrics;
        result.lines = parsedLines;
        result.duration = [YTMULyricsJSONNumberAtPath(best, @[@"duration"]) doubleValue] / 1000.0;
        result.inexact = ![match[@"strict"] boolValue];

        NSString *romanized = [YTMULRCParser stripNetEaseMetadata:YTMULyricsJSONStringAtPath(lyric, @[@"romalrc", @"lyric"]) ?: @""];
        NSArray<NSString *> *romanizedTexts = [self romanizedTextsFromLyrics:romanized sourceLines:result.lines];
        if (romanizedTexts.count == result.lines.count) {
            result.romanizedLineTexts = romanizedTexts;
            NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray arrayWithCapacity:result.lines.count];
            for (NSUInteger idx = 0; idx < result.lines.count; idx++) {
                YTMULyricLine *line = [result.lines[idx] copy];
                line.romanizedText = idx < romanizedTexts.count ? romanizedTexts[idx] : @"";
                [lines addObject:line];
            }
            result.lines = lines;
        }
        if (translation.length) {
            NSArray *translatedSynced = [YTMULRCParser parseLRC:translation];
            NSMutableArray *translatedTexts = [NSMutableArray array];
            if (translatedSynced.count) {
                for (YTMULyricLine *line in translatedSynced) [translatedTexts addObject:line.text ?: @""];
            } else {
                [translatedTexts addObjectsFromArray:[YTMULRCParser plainLinesFromLyrics:translation]];
            }
            result.officialTranslatedLines = translatedTexts;
            result.officialTranslationLanguage = @"zh-CN";
            result.officialTranslationProvider = [self providerName];
        }
        YTMULyricsLog(@"NetEase match id=%@ title=%@ artists=%@ lines=%lu inexact=%d translation=%d words=%@",
                      songId,
                      result.title,
                      result.artists,
                      (unsigned long)result.lineTexts.count,
                      result.inexact,
                      result.officialTranslatedLines.count > 0,
                      wordSource == 0 ? @"amll" : (wordSource == 1 ? @"yrc" : @"none"));
        completion(result.hasText ? result : nil, nil);
    });
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    // Keyword generation and candidate scoring are regex / similarity
    // heavy: hop off the caller's (main) thread first. Every completion
    // path below already runs on a background queue, so callers see no
    // difference.
    // Paused after a 405: answer at once, as an error rather than "no lyrics".
    if ([self isPaused]) {
        completion(nil, [self rateLimitError]);
        return;
    }
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        YTMUNetEaseSearchContext *context = [self searchContextForInfo:info];
        NSArray *keywords = [self keywordsForInfo:info context:context];
        if (!keywords.count) {
            completion(nil, nil);
            return;
        }

        // Every keyword is still searched (recall is unchanged), but at most
        // six requests are in flight at once instead of all sixteen — the
        // eapi endpoint is quick to rate-limit a burst.
        // Once NetEase refuses, the keywords not yet sent are skipped.
        NSMutableArray *allSongs = [NSMutableArray array];
        __block NSError *searchError = nil;
        [YTMUConcurrencyLimiter runItems:keywords.count concurrency:6 shouldStart:^BOOL{
            return ![self isPaused];
        } work:^(NSUInteger index, dispatch_block_t done) {
            [self searchSongs:keywords[index] completion:^(NSArray<NSDictionary *> *songs, NSError *error) {
                @synchronized (allSongs) {
                    [allSongs addObjectsFromArray:songs];
                    if (error && (!searchError || YTMUNetEaseIsRefusal(error))) searchError = error;
                }
                done();
            }];
        } completion:^{
            NSMutableDictionary<NSNumber *, NSDictionary *> *unique = [NSMutableDictionary dictionary];
            for (NSDictionary *song in allSongs) {
                NSNumber *songId = YTMULyricsJSONNumberAtPath(song, @[@"id"]);
                if (songId) unique[songId] = song;
            }
            // Nothing found because the searches failed is not "no lyrics";
            // with some answers in hand, use them.
            if (!unique.count) {
                NSError *failure = searchError ?: ([self isPaused] ? [self rateLimitError] : nil);
                if (failure) {
                    completion(nil, failure);
                    return;
                }
            }
            NSArray<NSDictionary *> *matches = [self candidateSongsFromSongs:unique.allValues info:info context:context];
            if (!matches.count) {
                completion(nil, nil);
                return;
            }
            [self resolveCandidateMatches:matches index:0 info:info completion:completion];
        }];
    });
}

@end
