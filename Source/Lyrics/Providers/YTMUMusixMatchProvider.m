#import "YTMUMusixMatchProvider.h"
#import "../YTMULRCParser.h"
#import "../YTMUWordLyrics.h"
#import "../../Utils/NSBundle+YTMU.h"
#import "../../Utils/YTMUInflightCoalescer.h"
#import "../../Utils/YTMURefusalBackoff.h"
#import "../../Utils/YTMUSettings.h"

// Musixmatch is asked through the gateway its own iOS / macOS app uses, the
// way Myzel394/navidrome-musixmatch-plugin (MIT License, Copyright (c) 2026
// Myzel394) asks it: apic-appmobile.musixmatch.com, app_id mac-ios-v2.0, the
// app's version and user-agent headers, a millisecond `t` on every call, no
// cookies. track.search lists the catalog entries for a title and artist
// (metadata only, with their lengths and whether they are synced), and the
// lyrics are fetched per track_id rather than left to the server's matcher,
// which picks among duplicate entries (plain vs synced, solo vs feat.) as it
// likes. The matcher is asked only when the search lists nothing usable: a
// name written in another script finds no track by search (森津健志 lists
// nothing, Musixmatch files him as "Kento Morizu") but the matcher maps it.
//
// The apic.musixmatch.com credentials this provider used before
// (mxm-com-v1.0, android-player-v1.0, mxm-pro-web-v1.0) sit behind a WAF that
// answers 401 captcha depending on the exit IP and the hour, and
// apic-desktop.musixmatch.com resolves to 127.0.0.1 since 2026.
static NSString *const YTMUMusixMatchDefaultBaseURL = @"https://apic-appmobile.musixmatch.com";
static NSString *const YTMUMusixMatchAppId = @"mac-ios-v2.0";
static NSString *const YTMUMusixMatchAppVersion = @"10.1.1";
static NSString *const YTMUMusixMatchAppUserAgent = @"Musixmatch/2025120901 CFNetwork/3860.300.31 Darwin/25.2.0";

// Musixmatch answers unmatched lookups with this fixed placeholder track
// ("no result") instead of an error; it must never be shown as lyrics.
static const NSInteger YTMUMusixMatchPlaceholderTrackId = 115264642;

// One token is used until the API refuses it (a 401 that is not a captcha),
// then dropped and re-minted once (-invalidateToken); it is never swapped on a
// timer. token.get is the call the gateway's WAF watches: minting often is answered
// with captcha.

// When token.get fails, stop asking for a while: re-minting once per song is
// a steady beacon.
static const NSTimeInterval YTMUMusixMatchFailureCooldown = 30 * 60;

// The gateway answers a burst of requests with HTTP 403 (or 429). After one,
// nothing is asked for as long as its Retry-After says — 60 s when it says
// nothing — doubled per refusal in a row, 10 min at most, so a burst does not
// become a flagged client.
static const NSTimeInterval YTMUMusixMatchDefaultBackoff = 60;
static const NSTimeInterval YTMUMusixMatchMaxBackoff = 10 * 60;

// Each fetched entry costs a request: the closest two at most.
static const NSUInteger YTMUMusixMatchMaxTrackFetches = 2;

// Error code for "the API refused this token", which must never be reported as
// "no lyrics for this song".
static const NSInteger YTMUMusixMatchAuthErrorCode = 4;

static NSString *const YTMUMusixMatchTokenKey = @"musixmatch_userToken";
static NSString *const YTMUMusixMatchTokenExpiryKey = @"musixmatch_userTokenExpiresAt";
// The credential that minted the stored token; one minted for another (the
// old apic.musixmatch.com ones) is not reused.
static NSString *const YTMUMusixMatchAppIdKey = @"musixmatch_appId";

// Musixmatch serves generated gibberish in place of lyrics to clients it
// distrusts; every copy seen starts with these words (the plugin's check).
static BOOL YTMUMusixMatchIsPlaceholderText(NSString *text) {
    if (!text.length) return NO;
    NSRegularExpression *stamp = YTMULyricsCachedRegex(@"\\[[0-9]{1,2}:[0-9]{2}(?:[.:][0-9]{1,3})?\\]", 0);
    NSString *bare = [stamp stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@""];
    NSArray<NSString *> *words = [bare.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *joined = [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
    return [joined hasPrefix:@"wob gopini den tefe woxica fero gogoh vudob wiya"];
}

// Plain lyrics end with "******* This Lyrics is NOT for Commercial use *******"
// and a tracking number in brackets; neither is part of the song.
static NSString *YTMUMusixMatchPlainWithoutFooter(NSString *plain) {
    NSRange footer = [plain rangeOfString:@"*******"];
    if (footer.location != NSNotFound) plain = [plain substringToIndex:footer.location];
    return [plain stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSError *YTMUMusixMatchError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"YTMUMusixMatch" code:code userInfo:@{NSLocalizedDescriptionKey: message ?: @""}];
}

static NSString *YTMUMusixMatchNoTokenMessage(void) {
    return YTMULocalized(@"LYRICS_ERROR_MUSIXMATCH_NO_TOKEN", @"Musixmatch token not initialized");
}

@interface YTMUMusixMatchProvider ()
// atomic: written from NSURLSession's completion queue, read from whichever
// thread starts the next search.
@property (atomic, copy) NSString *token;
// Set after a failed token.get; no token request goes out before it passes.
@property (atomic) NSTimeInterval retryTokenAfter;
// Paused after an HTTP 403 / 429 or a captcha; no request goes out meanwhile.
@property (nonatomic, strong, readonly) YTMURefusalBackoff *backoff;
// Songs that need a token at the same moment (a lookup and the availability
// probe) share one token.get.
@property (nonatomic, strong) YTMUInflightCoalescer<void (^)(NSString *, NSError *)> *tokenRequests;
@end

@implementation YTMUMusixMatchProvider

- (instancetype)init {
    self = [super init];
    if (self) {
        // Reuse the token from the previous launch, so starting the app is
        // not itself a token.get.
        NSString *stored = YTMUSettingsString(YTMUMusixMatchTokenKey, @"");
        BOOL sameCredential = [YTMUSettingsString(YTMUMusixMatchAppIdKey, @"") isEqualToString:YTMUMusixMatchAppId];
        if (stored.length && sameCredential) {
            _token = stored;
        } else {
            _token = @"";
        }
        _endpointBaseURL = YTMUMusixMatchDefaultBaseURL;
        _tokenRequests = [[YTMUInflightCoalescer alloc] init];
        _backoff = [[YTMURefusalBackoff alloc] initWithBase:YTMUMusixMatchDefaultBackoff max:YTMUMusixMatchMaxBackoff];
    }
    return self;
}

- (NSString *)providerName {
    return YTMULyricsSourceMusixMatch;
}

// Richsync times every word.
- (BOOL)providesWordTimings {
    return YES;
}

#pragma mark - Requests

// One API call: GET <base>/ws/1.1/<action>?<params, app_id, t>, the query
// sorted by name as the plugin's url.Values encodes it. `body` is
// message.body. The HTTP status is 200 even when the API refuses a call — the
// real one is message.header.status_code, and a refused call can still carry
// a body (a macro_calls object full of 404s) that would otherwise parse as
// "no lyrics"; a 401 there means the token was refused.
- (void)callAction:(NSString *)action
            params:(NSDictionary<NSString *, NSString *> *)params
        completion:(void(^)(id body, NSError *error))completion {
    NSString *format = YTMULocalized(@"LYRICS_ERROR_HTTP_STATUS_FORMAT", @"HTTP %ld");
    if (self.backoff.isPaused) {
        completion(nil, YTMUMusixMatchError(429, [NSString stringWithFormat:format, (long)429]));
        return;
    }
    NSMutableDictionary<NSString *, NSString *> *query = [params mutableCopy];
    query[@"app_id"] = YTMUMusixMatchAppId;
    query[@"t"] = [NSString stringWithFormat:@"%lld", (long long)llround([[NSDate date] timeIntervalSince1970] * 1000.0)];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in [query.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [parts addObject:[NSString stringWithFormat:@"%@=%@", key, YTMULyricsEncodeQuery(query[key])]];
    }
    NSString *url = [NSString stringWithFormat:@"%@/ws/1.1/%@?%@", self.endpointBaseURL, action, [parts componentsJoinedByString:@"&"]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    request.timeoutInterval = 8.0;
    request.HTTPShouldHandleCookies = NO;
    [request setValue:YTMUMusixMatchAppVersion forHTTPHeaderField:@"x-mxm-app-version"];
    [request setValue:YTMUMusixMatchAppUserAgent forHTTPHeaderField:@"X-User-Agent"];
    [request setValue:@"en-US,en;q=0.9" forHTTPHeaderField:@"Accept-Language"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSInteger http = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 200;
        if (http < 200 || http >= 300) {
            if (http == 403 || http == 429) {
                NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMULyricsRetryAfter(response, YTMUMusixMatchDefaultBackoff, YTMUMusixMatchMaxBackoff)];
                if (wait > 0) YTMULyricsLog(@"musixmatch answered HTTP %ld — quiet for %.0f s", (long)http, wait);
            }
            completion(nil, YTMUMusixMatchError(http, [NSString stringWithFormat:format, (long)http]));
            return;
        }
        [self.backoff noteAnswered];
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:[NSDictionary class]]) {
            completion(nil, YTMUMusixMatchError(2, YTMULocalized(@"LYRICS_ERROR_MUSIXMATCH_BAD_JSON", @"Musixmatch returned invalid JSON")));
            return;
        }
        NSNumber *apiStatus = YTMULyricsJSONNumberAtPath(json, @[@"message", @"header", @"status_code"]);
        NSInteger status = apiStatus ? apiStatus.integerValue : 200;
        NSString *hint = YTMULyricsJSONStringAtPath(json, @[@"message", @"header", @"hint"]) ?: @"";
        NSString *call = @"";
        // macro.subtitles.get answers 200 around its sub-calls, each with its
        // own status. 200 and 404 (nothing filed) are answers — a track with
        // has_subtitles 0 comes back as track.subtitles.get 200 with an empty
        // list, which is a real "no lyrics". Anything else is that call
        // refused (401 captcha, 402 / 403 / 429 / 503) and is reported as
        // such, not read as "no lyrics".
        if (status == 200) {
            NSDictionary *macro = YTMULyricsJSONDictionaryAtPath(json, @[@"message", @"body", @"macro_calls"]);
            for (NSString *name in [macro.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                NSNumber *sub = YTMULyricsJSONNumberAtPath(macro[name], @[@"message", @"header", @"status_code"]);
                if (!sub || sub.integerValue == 200 || sub.integerValue == 404) continue;
                status = sub.integerValue;
                hint = YTMULyricsJSONStringAtPath(macro[name], @[@"message", @"header", @"hint"]) ?: @"";
                call = name;
                break;
            }
        }
        if (status != 200) {
            NSString *message = [NSString stringWithFormat:@"Musixmatch %@%ld%@", call.length ? [call stringByAppendingString:@" "] : @"", (long)status,
                                 hint.length ? [NSString stringWithFormat:@" (%@)", hint] : @""];
            YTMULyricsLog(@"musixmatch refused %@ — %@", action, message);
            // "captcha" is the WAF scoring this client, not a stale token: a
            // fresh token is refused the same way, so nothing is asked for the
            // cooldown instead of minting again.
            if (status == 401 && [hint.lowercaseString containsString:@"captcha"]) {
                NSTimeInterval until = [[NSDate date] timeIntervalSince1970] + YTMUMusixMatchFailureCooldown;
                BOOL firstToSay = self.retryTokenAfter < until - 60;
                [self.backoff pauseFor:YTMUMusixMatchFailureCooldown];
                self.retryTokenAfter = MAX(self.retryTokenAfter, until);
                if (firstToSay) YTMULyricsLog(@"musixmatch answered captcha — not asking again for %.0f min", YTMUMusixMatchFailureCooldown / 60.0);
                completion(nil, YTMUMusixMatchError(2, message));
                return;
            }
            // Usage limit, forbidden, too many requests, busy: the same pause
            // as an HTTP 403 / 429.
            if (status == 402 || status == 403 || status == 429 || status == 503) {
                NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMUMusixMatchDefaultBackoff];
                if (wait > 0) YTMULyricsLog(@"musixmatch answered API %ld — quiet for %.0f s", (long)status, wait);
            }
            completion(nil, YTMUMusixMatchError(status == 401 ? YTMUMusixMatchAuthErrorCode : 2, message));
            return;
        }
        completion(YTMULyricsJSONValueAtPath(json, @[@"message", @"body"]), nil);
    }] resume];
}

#pragma mark - Token

- (void)getToken:(void(^)(NSString *token, NSError *error))completion {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (self.token.length) {
        completion(self.token, nil);
        return;
    }
    if (self.retryTokenAfter > now) {
        // Still cooling down from a refused token.get; fail without touching
        // the network so this provider stops being a per-song beacon.
        completion(@"", YTMUMusixMatchError(3, YTMUMusixMatchNoTokenMessage()));
        return;
    }
    if (![self.tokenRequests beginOrJoinKey:@"token" completion:completion]) return;
    void (^finish)(NSString *, NSError *) = ^(NSString *token, NSError *error) {
        for (void (^waiting)(NSString *, NSError *) in [self.tokenRequests takeCompletionsForKey:@"token"]) waiting(token, error);
    };
    [self callAction:@"token.get" params:@{@"user_language": @"en"} completion:^(id body, NSError *error) {
        NSString *token = error ? nil : YTMULyricsJSONStringAtPath(body, @[@"user_token"]);
        // A retired credential is answered with a token of "UpgradeOnly…".
        if (!token.length || [token hasPrefix:@"UpgradeOnly"]) {
            self.retryTokenAfter = [[NSDate date] timeIntervalSince1970] + YTMUMusixMatchFailureCooldown;
            NSString *reason = error.localizedDescription ?: (token.length ? @"upgrade" : @"");
            YTMULyricsLog(@"musixmatch token.get refused (%@) — not asking again for %.0f min",
                          reason.length ? reason : @"<none>", YTMUMusixMatchFailureCooldown / 60.0);
            NSString *message = YTMUMusixMatchNoTokenMessage();
            if (reason.length) message = [NSString stringWithFormat:@"%@ (%@)", message, reason];
            finish(@"", YTMUMusixMatchError(1, message));
            return;
        }
        self.token = token;
        self.retryTokenAfter = 0;
        YTMUSettingsUpdate(^(NSMutableDictionary<NSString *, id> *settings) {
            settings[YTMUMusixMatchTokenKey] = token;
            settings[YTMUMusixMatchAppIdKey] = YTMUMusixMatchAppId;
            [settings removeObjectForKey:YTMUMusixMatchTokenExpiryKey];   // earlier builds' 6-hour expiry
        }, @[YTMUMusixMatchTokenKey, YTMUMusixMatchTokenExpiryKey, YTMUMusixMatchAppIdKey]);
        YTMULyricsLog(@"musixmatch token minted — kept until the API refuses it");
        finish(token, nil);
    }];
}

// Drops the cached token, including the persisted copy, so the next request
// mints a fresh one. Called when the API refuses the token we hold.
- (void)invalidateToken {
    self.token = @"";
    YTMUSettingsUpdate(^(NSMutableDictionary<NSString *, id> *settings) {
        [settings removeObjectForKey:YTMUMusixMatchTokenKey];
        [settings removeObjectForKey:YTMUMusixMatchTokenExpiryKey];
    }, @[YTMUMusixMatchTokenKey, YTMUMusixMatchTokenExpiryKey]);
}

#pragma mark - Matching

// The title to search with, from the player's title, else the video's. One
// search per song, so it has to be the title alone: search noise stripped
// ("(Official Audio)", "feat."), a 「quoted」 title taken out of what is
// around it, 【tag】 blocks dropped, and of "Artist - Title" / "Title /
// Singer" the first part that does not name the artist. Searched whole, such
// titles list nothing.
- (NSString *)queryTitleForInfo:(YTMULyricsSearchInfo *)info {
    for (NSString *source in @[info.title ?: @"", info.alternativeTitle ?: @""]) {
        NSString *title = [self titlePartOf:source info:info];
        if (title.length) return title;
    }
    return @"";
}

- (NSString *)titlePartOf:(NSString *)source info:(YTMULyricsSearchInfo *)info {
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *clean = YTMULyricsStripSearchNoise(source ?: @"");
    NSRegularExpression *quoted = YTMULyricsCachedRegex(@"[「『](.+?)[」』]", 0);
    NSTextCheckingResult *quote = [quoted firstMatchInString:clean options:0 range:NSMakeRange(0, clean.length)];
    if (quote) {
        NSString *inner = [[clean substringWithRange:[quote rangeAtIndex:1]] stringByTrimmingCharactersInSet:space];
        if (YTMULyricsCompactString(inner).length) return inner;
    }
    NSRegularExpression *tags = YTMULyricsCachedRegex(@"【[^】]*】", 0);
    NSString *untagged = [tags stringByReplacingMatchesInString:clean options:0 range:NSMakeRange(0, clean.length) withTemplate:@" "];
    untagged = [YTMULyricsCachedRegex(@"\\s+", 0) stringByReplacingMatchesInString:untagged options:0
                                                                            range:NSMakeRange(0, untagged.length) withTemplate:@" "];
    untagged = [untagged stringByTrimmingCharactersInSet:space];
    if (YTMULyricsCompactString(untagged).length) clean = untagged;

    // " - " needs spaces on both sides (a hyphenated title stays whole); "/"
    // and "|" a space on either ("。/ Singer"), so "AB/CD" stays whole too.
    NSRegularExpression *delimiter = YTMULyricsCachedRegex(@"\\s+[-–—]\\s+|\\s+[/|]\\s*|\\s*[/|]\\s+|[／｜│]", 0);
    NSString *split = [delimiter stringByReplacingMatchesInString:clean options:0 range:NSMakeRange(0, clean.length) withTemplate:@"\n"];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    // A separator left dangling by what was stripped ("ウィンディロード -") goes too.
    NSCharacterSet *dangling = [NSCharacterSet characterSetWithCharactersInString:@" \t\u3000-–—/|:：・"];
    for (NSString *part in [split componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:dangling];
        if (YTMULyricsCompactString(trimmed).length) [parts addObject:trimmed];
    }
    if (parts.count <= 1) return parts.firstObject ?: [clean stringByTrimmingCharactersInSet:space];
    for (NSString *part in parts) {
        if (![self part:part namesArtistOf:info]) return part;
    }
    return parts.firstObject;
}

// Whether a piece of a title is the artist's name (or a list of names with
// it, "Veltrix × noam").
- (BOOL)part:(NSString *)part namesArtistOf:(YTMULyricsSearchInfo *)info {
    NSMutableArray<NSString *> *artists = [NSMutableArray array];
    [artists addObjectsFromArray:YTMULyricsSplitArtists(info.artist ?: @"", nil)];
    [artists addObjectsFromArray:YTMULyricsSplitArtists(info.playerArtist ?: @"", nil)];
    NSString *compactPart = YTMULyricsCompactString(part);
    NSArray<NSString *> *names = [@[part] arrayByAddingObjectsFromArray:YTMULyricsSplitArtists(part, nil)];
    for (NSString *artist in artists) {
        for (NSString *name in names) {
            if (YTMULyricsNameSimilarity(name, artist) >= 0.6) return YES;
        }
        NSString *compactArtist = YTMULyricsCompactString(artist);
        BOOL latin = [compactArtist canBeConvertedToEncoding:NSASCIIStringEncoding];
        if (compactArtist.length >= (latin ? 4 : 2) && [compactPart containsString:compactArtist]) return YES;
    }
    return NO;
}

// Whether a catalog entry is named like the song: its title like one of the
// titles we hold (similarity 0.5, the manager's bar), and its artist like the
// player's (0.6) or credited by the video's own title or album — the player's
// artist is often just the uploading channel. A re-pass (the AI's names) also
// carries the player's own. `lenient` is the server matcher's pick, which
// already weighed the artist and the length: the old title-and-artist score
// decides it, and the manager's check after it.
- (BOOL)trackName:(NSString *)trackName artistName:(NSString *)artistName fits:(YTMULyricsSearchInfo *)info lenient:(BOOL)lenient {
    CGFloat titleScore = 0;
    for (NSString *title in @[info.title ?: @"", info.alternativeTitle ?: @"", info.playerTitle ?: @"", [self queryTitleForInfo:info]]) {
        if (title.length) titleScore = MAX(titleScore, YTMULyricsSimilarity(trackName, title));
    }
    CGFloat artistScore = 0;
    for (NSString *artist in @[info.artist ?: @"", info.playerArtist ?: @""]) {
        if (artist.length) artistScore = MAX(artistScore, YTMULyricsNameSimilarity(artistName, artist));
    }
    if (titleScore < 0.5) return NO;
    if (lenient) return titleScore * 1.5 + artistScore * 0.7 >= 0.75;
    if (artistScore >= 0.6) return YES;
    // The manager's rule for a credit: 4 Latin or 2 other characters at least.
    NSString *compactArtist = YTMULyricsCompactString(artistName ?: @"");
    BOOL latin = [compactArtist canBeConvertedToEncoding:NSASCIIStringEncoding];
    if (compactArtist.length < (latin ? 4 : 2)) return NO;
    for (NSString *credit in @[info.alternativeTitle ?: @"", info.title ?: @"", info.playerTitle ?: @"", info.album ?: @""]) {
        if ([YTMULyricsCompactString(credit) containsString:compactArtist]) return YES;
    }
    return NO;
}

// The entries worth fetching, best first: with lyrics, not instrumental, not
// the placeholder, and named like the song (strictly: a search by title finds
// other artists' songs of that name). Entries within 5 s of the video's
// length come first (a live or extended version's synced lines drift), synced
// ones first among those, then by how close the length is; an entry of
// unknown length goes last. When the video's length is unknown, the search's
// own order stands, synced first.
- (NSArray<NSDictionary *> *)candidatesFromSearchBody:(id)body info:(YTMULyricsSearchInfo *)info {
    NSArray *list = YTMULyricsJSONArrayAtPath(body, @[@"track_list"]);
    if (![list isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSDictionary *> *tracks = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (id item in list) {
        NSDictionary *track = YTMULyricsJSONDictionaryAtPath(item, @[@"track"]);
        if (![track isKindOfClass:[NSDictionary class]]) continue;
        NSNumber *trackId = YTMULyricsJSONNumberAtPath(track, @[@"track_id"]);
        if (trackId.integerValue <= 0 || trackId.integerValue == YTMUMusixMatchPlaceholderTrackId || [seen containsObject:trackId]) continue;
        if ([YTMULyricsJSONNumberAtPath(track, @[@"has_lyrics"]) integerValue] != 1) continue;
        if ([YTMULyricsJSONNumberAtPath(track, @[@"instrumental"]) integerValue] == 1) continue;
        if (![self trackName:YTMULyricsJSONStringAtPath(track, @[@"track_name"]) ?: @""
                  artistName:YTMULyricsJSONStringAtPath(track, @[@"artist_name"]) ?: @""
                        fits:info
                     lenient:NO]) continue;
        [seen addObject:trackId];
        [tracks addObject:track];
    }
    NSTimeInterval duration = info.duration;
    NSInteger (^bucket)(NSDictionary *) = ^NSInteger(NSDictionary *track) {
        NSInteger length = [YTMULyricsJSONNumberAtPath(track, @[@"track_length"]) integerValue];
        BOOL synced = [YTMULyricsJSONNumberAtPath(track, @[@"has_subtitles"]) integerValue] == 1 ||
                      [YTMULyricsJSONNumberAtPath(track, @[@"has_richsync"]) integerValue] == 1;
        BOOL close = duration <= 0 || (length > 0 && fabs(length - duration) <= 5);
        return (close ? 0 : 2) + (synced ? 0 : 1);
    };
    double (^distance)(NSDictionary *) = ^double(NSDictionary *track) {
        NSInteger length = [YTMULyricsJSONNumberAtPath(track, @[@"track_length"]) integerValue];
        if (duration <= 0) return 0;
        return length > 0 ? fabs(length - duration) : HUGE_VAL;
    };
    [tracks sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger ba = bucket(a), bb = bucket(b);
        if (ba != bb) return ba < bb ? NSOrderedAscending : NSOrderedDescending;
        double da = distance(a), db = distance(b);
        if (da != db) return da < db ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return tracks;
}

// The lyrics in one macro.subtitles.get answer, for the entry `track`. The
// LRC subtitle gives the lines; richsync, when there is one, times their
// words (a line whose text it spells differently keeps none), and stands in
// for the lines when there is no subtitle.
// `declined` is set when the answer is the generated placeholder text
// ("wob gopini den tefe …"): the plugin this is ported from calls it poisoned
// content, Musixmatch declining a client it does not trust — a refusal, not
// "no lyrics".
- (YTMULyricsResult *)resultFromMacroBody:(id)body track:(NSDictionary *)track info:(YTMULyricsSearchInfo *)info declined:(BOOL *)declined {
    if (declined) *declined = NO;
    NSDictionary *macro = YTMULyricsJSONDictionaryAtPath(body, @[@"macro_calls"]);
    if (![macro isKindOfClass:[NSDictionary class]]) return nil;
    NSString *plain = YTMULyricsJSONStringAtPath(macro, @[@"track.lyrics.get", @"message", @"body", @"lyrics", @"lyrics_body"]) ?: @"";
    NSString *lrc = YTMULyricsJSONStringAtPath(macro, @[@"track.subtitles.get", @"message", @"body", @"subtitle_list", @0, @"subtitle", @"subtitle_body"]) ?: @"";
    NSString *richsync = YTMULyricsJSONStringAtPath(macro, @[@"track.richsync.get", @"message", @"body", @"richsync", @"richsync_body"]) ?: @"";
    NSArray<YTMULyricLine *> *timed = richsync.length ? YTMUWordLyricsLinesFromMusixmatchRichsync(richsync) : @[];
    NSMutableArray<NSString *> *timedTexts = [NSMutableArray array];
    for (YTMULyricLine *line in timed) [timedTexts addObject:line.text ?: @""];
    if (YTMUMusixMatchIsPlaceholderText(plain) || YTMUMusixMatchIsPlaceholderText(lrc) ||
        YTMUMusixMatchIsPlaceholderText([timedTexts componentsJoinedByString:@" "])) {
        if (declined) *declined = YES;
        return nil;
    }
    plain = YTMUMusixMatchPlainWithoutFooter(plain);

    NSArray<YTMULyricLine *> *lines = @[];
    if (lrc.length) {
        lines = [YTMULRCParser parseLRC:lrc];
        if (timed.count) lines = YTMUWordLyricsAttach(lines, timed);
    } else if (timed.count) {
        lines = timed;
    }
    if (!plain.length && !lines.count) return nil;

    NSString *trackName = YTMULyricsJSONStringAtPath(track, @[@"track_name"]) ?: info.title;
    NSString *artistName = YTMULyricsJSONStringAtPath(track, @[@"artist_name"]) ?: info.artist;
    YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
    result.sourceName = [self providerName];
    result.title = trackName ?: @"";
    result.artists = artistName.length ? @[artistName] : @[];
    result.plainLyrics = plain;
    result.lines = lines;
    // The entry's own length when Musixmatch files one: lyrics timed for the
    // studio "線描の詩" (307 s) are not timed for its 369 s live video, and the
    // manager shows such lyrics unsynced (YTMULMResultTimingMisfits) only when
    // it knows the two lengths.
    NSInteger trackLength = [YTMULyricsJSONNumberAtPath(track, @[@"track_length"]) integerValue];
    result.duration = trackLength > 0 ? trackLength : info.duration;
    return result.hasText ? result : nil;
}

// The placeholder text is a refusal: logged, paused like a 403, reported as
// an error.
- (NSError *)noteDeclinedTrack:(NSString *)trackId {
    NSTimeInterval wait = [self.backoff noteRefusalWaiting:YTMUMusixMatchDefaultBackoff];
    YTMULyricsLog(@"musixmatch answered placeholder text for track_id=%@ (declined)%@", trackId,
                  wait > 0 ? [NSString stringWithFormat:@" — quiet for %.0f s", wait] : @"");
    return YTMUMusixMatchError(2, @"Musixmatch declined (placeholder text)");
}

#pragma mark - Search

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    [self searchWithInfo:info renewTokenOnAuthFailure:YES completion:completion];
}

- (void)searchWithInfo:(YTMULyricsSearchInfo *)info
renewTokenOnAuthFailure:(BOOL)renew
            completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    [self getToken:^(NSString *token, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        [self lookUpInfo:info token:token completion:^(YTMULyricsResult *result, NSError *searchError) {
            BOOL refusedToken = [searchError.domain isEqualToString:@"YTMUMusixMatch"] && searchError.code == YTMUMusixMatchAuthErrorCode;
            if (!refusedToken || !renew) {
                completion(result, searchError);
                return;
            }
            YTMULyricsLog(@"musixmatch refused the cached token (%@) — re-minting once", searchError.localizedDescription);
            [self invalidateToken];
            [self searchWithInfo:info renewTokenOnAuthFailure:NO completion:completion];
        }];
    }];
}

- (void)lookUpInfo:(YTMULyricsSearchInfo *)info token:(NSString *)token completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    NSString *title = [self queryTitleForInfo:info];
    if (!title.length) {
        completion(nil, nil);
        return;
    }
    NSDictionary *params = @{@"format": @"json", @"q_track": title, @"q_artist": info.artist ?: @"",
                             @"page": @"1", @"page_size": @"10", @"f_has_lyrics": @"1", @"usertoken": token ?: @""};
    [self callAction:@"track.search" params:params completion:^(id body, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSArray<NSDictionary *> *candidates = [self candidatesFromSearchBody:body info:info];
        YTMULyricsLog(@"Musixmatch search q_track=\"%@\" q_artist=\"%@\" listed=%lu candidates=%lu", title, info.artist ?: @"",
                      (unsigned long)[YTMULyricsJSONArrayAtPath(body, @[@"track_list"]) count], (unsigned long)candidates.count);
        if (!candidates.count) {
            [self matchInfo:info title:title token:token completion:completion];
            return;
        }
        NSArray<NSDictionary *> *tried = [candidates subarrayWithRange:NSMakeRange(0, MIN(candidates.count, YTMUMusixMatchMaxTrackFetches))];
        [self fetchTracks:tried index:0 info:info token:token plain:nil completion:completion];
    }];
}

// Lyrics per entry, stopping at the first synced ones. A later entry is only
// fetched when the search says it is synced, since plain lyrics are already
// in hand by then; the first plain ones are the answer when none is synced.
- (void)fetchTracks:(NSArray<NSDictionary *> *)tracks
              index:(NSUInteger)index
               info:(YTMULyricsSearchInfo *)info
              token:(NSString *)token
              plain:(YTMULyricsResult *)plain
         completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    while (index < tracks.count && plain) {
        NSDictionary *track = tracks[index];
        BOOL synced = [YTMULyricsJSONNumberAtPath(track, @[@"has_subtitles"]) integerValue] == 1 ||
                      [YTMULyricsJSONNumberAtPath(track, @[@"has_richsync"]) integerValue] == 1;
        if (synced) break;
        index += 1;
    }
    if (index >= tracks.count) {
        completion(plain, nil);
        return;
    }
    NSDictionary *track = tracks[index];
    NSString *trackId = [YTMULyricsJSONNumberAtPath(track, @[@"track_id"]) stringValue] ?: @"";
    NSDictionary *params = @{@"format": @"json", @"namespace": @"lyrics_richsynched", @"optional_calls": @"track.richsync",
                             @"subtitle_format": @"lrc", @"track_id": trackId, @"usertoken": token ?: @""};
    [self callAction:@"macro.subtitles.get" params:params completion:^(id body, NSError *error) {
        if (error) {
            // A refused token is worth re-minting (the caller starts over);
            // any other failure leaves the plain lyrics in hand, if any.
            BOOL refused = [error.domain isEqualToString:@"YTMUMusixMatch"] && error.code == YTMUMusixMatchAuthErrorCode;
            if (refused || !plain) completion(nil, error);
            else completion(plain, nil);
            return;
        }
        BOOL declined = NO;
        YTMULyricsResult *result = [self resultFromMacroBody:body track:track info:info declined:&declined];
        if (declined) {
            NSError *refusal = [self noteDeclinedTrack:trackId];
            if (plain) completion(plain, nil);
            else completion(nil, refusal);
            return;
        }
        if (result.isSynced) {
            YTMULyricsLog(@"Musixmatch match track_id=%@ title=%@ synced=1 words=%d lines=%lu length=%.0f",
                          trackId, result.title, result.hasWordTimings, (unsigned long)result.lineTexts.count, result.duration);
            completion(result, nil);
            return;
        }
        [self fetchTracks:tracks index:index + 1 info:info token:token plain:plain ?: result completion:completion];
    }];
}

// The server's matcher, for when the search lists nothing usable. Its pick is
// checked against the song's names like a search entry is.
- (void)matchInfo:(YTMULyricsSearchInfo *)info title:(NSString *)title token:(NSString *)token completion:(void (^)(YTMULyricsResult *, NSError *))completion {
    NSMutableDictionary *params = [@{@"format": @"json", @"namespace": @"lyrics_richsynched", @"optional_calls": @"track.richsync",
                                     @"subtitle_format": @"lrc", @"q_track": title, @"q_artist": info.artist ?: @"",
                                     @"usertoken": token ?: @""} mutableCopy];
    if (info.album.length) params[@"q_album"] = info.album;
    // Duration is a strong signal for the matcher, so send it only when it is
    // real; a literal q_duration=0 makes it match nothing.
    if (info.duration > 0) params[@"q_duration"] = [NSString stringWithFormat:@"%ld", (long)llround(info.duration)];
    [self callAction:@"macro.subtitles.get" params:params completion:^(id body, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        NSDictionary *track = YTMULyricsJSONDictionaryAtPath(body, @[@"macro_calls", @"matcher.track.get", @"message", @"body", @"track"]);
        NSInteger trackId = [YTMULyricsJSONNumberAtPath(track, @[@"track_id"]) integerValue];
        if (![track isKindOfClass:[NSDictionary class]] || trackId <= 0 || trackId == YTMUMusixMatchPlaceholderTrackId ||
            ![self trackName:YTMULyricsJSONStringAtPath(track, @[@"track_name"]) ?: @""
                  artistName:YTMULyricsJSONStringAtPath(track, @[@"artist_name"]) ?: @""
                        fits:info
                     lenient:YES]) {
            YTMULyricsLog(@"Musixmatch no match for q_track=\"%@\"", title);
            completion(nil, nil);
            return;
        }
        BOOL declined = NO;
        YTMULyricsResult *result = [self resultFromMacroBody:body track:track info:info declined:&declined];
        if (declined) {
            completion(nil, [self noteDeclinedTrack:[YTMULyricsJSONNumberAtPath(track, @[@"track_id"]) stringValue] ?: @"?"]);
            return;
        }
        if (!result) {
            // Named like the song, but nothing to show: say which calls came
            // back empty (404 = no lyrics filed, 401/403 = withheld).
            NSDictionary *macro = YTMULyricsJSONDictionaryAtPath(body, @[@"macro_calls"]);
            YTMULyricsLog(@"Musixmatch matcher q_track=\"%@\" track=%@ / %@ has no usable lyrics (lyrics=%@ subtitles=%@ richsync=%@)",
                          title, YTMULyricsJSONStringAtPath(track, @[@"track_name"]) ?: @"", YTMULyricsJSONStringAtPath(track, @[@"artist_name"]) ?: @"",
                          YTMULyricsJSONNumberAtPath(macro, @[@"track.lyrics.get", @"message", @"header", @"status_code"]) ?: @"-",
                          YTMULyricsJSONNumberAtPath(macro, @[@"track.subtitles.get", @"message", @"header", @"status_code"]) ?: @"-",
                          YTMULyricsJSONNumberAtPath(macro, @[@"track.richsync.get", @"message", @"header", @"status_code"]) ?: @"-");
            completion(nil, nil);
            return;
        }
        YTMULyricsLog(@"Musixmatch matcher q_track=\"%@\" title=%@ synced=%d words=%d lines=%lu",
                      title, result.title, result.isSynced, result.hasWordTimings, (unsigned long)result.lineTexts.count);
        completion(result, nil);
    }];
}

@end
