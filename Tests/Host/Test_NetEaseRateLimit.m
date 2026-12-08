// NetEase answers a client that searches too often with "API error 405" for a
// while. The provider used to treat that like "this song is not on NetEase"
// and keep sending every keyword of every song. Now a refused search pauses
// NetEase (the lookup reports the error instead of "no lyrics"), and a
// keyword's answer is reused for a while, since a song's two refreshes and
// the availability probe ask for many of the same keywords.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "Lyrics/Providers/YTMUNetEaseProvider.h"
#import <CommonCrypto/CommonCryptor.h>

static YTMULyricsSearchInfo *RateLimitInfo(NSString *title) {
    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.videoId = @"vid-netease";
    info.title = title;
    info.artist = @"ソラミネ";
    info.duration = 240;
    return info;
}

static void SearchSync(YTMUNetEaseProvider *provider, YTMULyricsSearchInfo *info, YTMULyricsResult **outResult, NSError **outError) {
    __block YTMULyricsResult *result = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider searchWithInfo:info completion:^(YTMULyricsResult *r, NSError *e) { result = r; error = e; done = YES; }];
    YTMUTestWaitUntil(10, ^BOOL{ return done; });
    if (outResult) *outResult = result;
    if (outError) *outError = error;
}

static NSUInteger SearchRequests(YTMUTestHTTPServer *server) {
    NSUInteger n = 0;
    for (YTMUTestHTTPRequest *request in server.requests) if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) n++;
    return n;
}

static YTMUTestHTTPServer *NetEaseServer(NSString *searchAnswer) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *body = [request.path hasPrefix:@"/eapi/cloudsearch/"] ? searchAnswer : @"{\"code\":200}";
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    return server;
}

YTMU_TEST(NetEase_refusedSearch_isAnErrorAndPausesNetEase) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = NetEaseServer(@"{\"code\":405,\"message\":\"too frequent\"}");
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;

    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"だから僕は空を見た"), &result, &error);
    YTMU_ASSERT(result == nil, "a refused search found lyrics?");
    YTMU_ASSERT(error != nil && error.code == 405, "a refusal must be reported as one, not as no lyrics (got %@)", error);
    NSUInteger sent = SearchRequests(server);
    YTMU_ASSERT(sent >= 1 && sent <= 6, "only the first batch of keywords goes out before the pause (sent %lu)", (unsigned long)sent);

    // Another song while paused: answered at once, nothing sent.
    SearchSync(provider, RateLimitInfo(@"ただ君と雨"), &result, &error);
    YTMU_ASSERT(error != nil && error.code == 405, "paused lookups report the refusal (got %@)", error);
    YTMU_ASSERT_EQ_INT((long)SearchRequests(server), (long)sent);
    [server stop];
}

// A burst can be refused with code 406 before NetEase moves to 405; that
// pauses NetEase too instead of reading as an ordinary failed search.
YTMU_TEST(NetEase_code406_pausesLikeA405) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = NetEaseServer(@"{\"code\":406,\"message\":\"too frequent\"}");
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;

    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"だから僕は空を見た"), &result, &error);
    YTMU_ASSERT(result == nil && error != nil, "a refused search must be reported as an error (got %@)", error);
    NSUInteger sent = SearchRequests(server);
    YTMU_ASSERT(sent >= 1 && sent <= 6, "only the first batch of keywords goes out before the pause (sent %lu)", (unsigned long)sent);
    SearchSync(provider, RateLimitInfo(@"ただ君と雨"), &result, &error);
    YTMU_ASSERT(error != nil, "paused lookups report the refusal");
    YTMU_ASSERT_EQ_INT((long)SearchRequests(server), (long)sent);
    [server stop];
}

YTMU_TEST(NetEase_sameKeywords_areAskedOnce) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = NetEaseServer(@"{\"code\":200,\"result\":{\"songs\":[]}}");
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;

    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"秋時計"), &result, &error);
    YTMU_ASSERT(result == nil && error == nil, "no songs is a plain miss (got %@ / %@)", result, error);
    NSUInteger first = SearchRequests(server);
    YTMU_ASSERT(first >= 1, "the first lookup searches");

    // The second refresh of the same song asks the same keywords again.
    SearchSync(provider, RateLimitInfo(@"秋時計"), &result, &error);
    YTMU_ASSERT(result == nil && error == nil, "still a plain miss");
    YTMU_ASSERT_EQ_INT((long)SearchRequests(server), (long)first);
    [server stop];
}

// NetEase files a song without words under a stock "纯音乐，请欣赏" lyric. That
// means "no lyrics": it must not be shown, nor accepted for another song.
YTMU_TEST(NetEase_instrumentalNotice_isNoLyrics) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"lyricsShowInexact": @YES});
    NSString *search = @"{\"code\":200,\"result\":{\"songs\":[{\"id\":42,\"name\":\"朝焼けの曲\","
                       "\"artists\":[{\"id\":1,\"name\":\"ソラミネ\"}],\"duration\":240000}]}}";
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *body = @"{\"code\":200}";
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) body = search;
        else if ([request.path hasPrefix:@"/eapi/song/lyric"]) body = @"{\"code\":200,\"lrc\":{\"lyric\":\"[00:00.00]纯音乐，请欣赏\\n\"}}";
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];

    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"朝焼けの曲"), &result, &error);
    BOOL askedForLyrics = NO;
    for (YTMUTestHTTPRequest *request in server.requests) if ([request.path hasPrefix:@"/eapi/song/lyric"]) askedForLyrics = YES;
    YTMU_ASSERT(askedForLyrics, "the song was never matched, so this test proves nothing");
    YTMU_ASSERT(result == nil, "the instrumental notice was taken for lyrics: %@", result.plainLyrics);
    [server stop];
}

// A lyric of credit lines alone ("混音工程师 : …", "母带工程师 : …") is no lyrics
// either: Inlet's ひるのおと showed two credit lines as synced lyrics while
// LRCLIB had the words. A song's own lines with a credit on top keep the words.
YTMU_TEST(NetEase_creditLinesOnly_isNoLyrics) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"lyricsShowInexact": @YES});
    NSString *search = @"{\"code\":200,\"result\":{\"songs\":[{\"id\":43,\"name\":\"ひるのおと\","
                       "\"artists\":[{\"id\":1,\"name\":\"ソラミネ\"}],\"duration\":240000}]}}";
    __block NSString *lyric = @"[00:00.00] 母带工程师 : 某人\\n[00:01.00] 混音工程师 : 某人\\n[00:02.00] 吉他手 : 某人\\n";
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *body = @"{\"code\":200}";
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) body = search;
        else if ([request.path hasPrefix:@"/eapi/song/lyric"]) body = [NSString stringWithFormat:@"{\"code\":200,\"lrc\":{\"lyric\":\"%@\"}}", lyric];
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];

    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"ひるのおと"), &result, &error);
    BOOL askedForLyrics = NO;
    for (YTMUTestHTTPRequest *request in server.requests) if ([request.path hasPrefix:@"/eapi/song/lyric"]) askedForLyrics = YES;
    YTMU_ASSERT(askedForLyrics, "the song was never matched, so this test proves nothing");
    YTMU_ASSERT(result == nil, "credit lines were taken for lyrics: %@", result.plainLyrics);

    lyric = @"[00:00.00] 作词 : 某人\\n[00:12.00]first line\\n[00:16.00]second line\\n";
    provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];
    result = nil; error = nil;
    SearchSync(provider, RateLimitInfo(@"ひるのおと"), &result, &error);
    YTMU_ASSERT(result.isSynced, "the song's own lines were lost");
    YTMU_ASSERT(![result.plainLyrics containsString:@"作词"], "the credit stayed: %@", result.plainLyrics);
    [server stop];
}

// The JSON an eapi request carries ("params=<hex AES>" of
// "/api<path>-36cd479b6b5-<json>-36cd479b6b5-<md5>"), so a fake can answer
// what the request asked for.
static NSDictionary *EapiRequestData(YTMUTestHTTPRequest *request) {
    NSString *form = [[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding];
    NSString *hex = [form hasPrefix:@"params="] ? [form substringFromIndex:7] : @"";
    NSMutableData *cipher = [NSMutableData data];
    for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
        unsigned int byte = 0;
        [[NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&byte];
        uint8_t b = (uint8_t)byte;
        [cipher appendBytes:&b length:1];
    }
    NSMutableData *plain = [NSMutableData dataWithLength:cipher.length + kCCBlockSizeAES128];
    size_t length = 0;
    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding | kCCOptionECBMode, "e82ckenh8dichen8", kCCKeySizeAES128, NULL,
                cipher.bytes, cipher.length, plain.mutableBytes, plain.length, &length) != kCCSuccess) return nil;
    plain.length = length;
    NSArray *parts = [[[NSString alloc] initWithData:plain encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"-36cd479b6b5-"];
    if (parts.count != 3) return nil;
    return [NSJSONSerialization JSONObjectWithData:[parts[1] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}

static NSString *HeaderValue(YTMUTestHTTPRequest *request, NSString *name) {
    for (NSString *key in request.headers) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return request.headers[key];
    }
    return nil;
}

// No request registers or carries a guest, an id or a stored cookie,
// including the ones an earlier build left in the shared cookie storage and
// the ones NetEase sets in its answers. The only Cookie header is the client
// fields the eapi `header` repeats, as api-enhanced sends them.
YTMU_TEST(NetEase_requests_carryNoGuestOrCookies) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"lyricsShowInexact": @YES});
    NSString *search = @"{\"code\":200,\"result\":{\"songs\":[{\"id\":42,\"name\":\"朝焼けの曲\","
                       "\"artists\":[{\"id\":1,\"name\":\"ソラミネ\"}],\"duration\":240000}]}}";
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        headers[@"Set-Cookie"] = @"MUSIC_A=guest; Path=/; Max-Age=3600";
        NSString *body = @"{\"code\":200}";
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) body = search;
        else if ([request.path hasPrefix:@"/eapi/song/lyric"]) body = @"{\"code\":200,\"lrc\":{\"lyric\":\"[00:01.00]一行目\\n[00:05.00]二行目\\n\"}}";
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    NSURL *base = [NSURL URLWithString:server.baseURL];
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    NSHTTPCookie *stale = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"MUSIC_A", NSHTTPCookieValue: @"old-guest",
                                                               NSHTTPCookieDomain: base.host, NSHTTPCookiePath: @"/"}];
    [jar setCookie:stale];
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];

    // The lyric request goes out after the search's answer set a cookie.
    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"朝焼けの曲"), &result, &error);
    YTMU_ASSERT(result.hasText, "no lyrics without a guest: %@", error);
    BOOL askedForLyrics = NO;
    for (YTMUTestHTTPRequest *request in server.requests) {
        YTMU_ASSERT(![request.path containsString:@"register"], "registered a guest: %@", request.path);
        NSString *cookie = HeaderValue(request, @"Cookie");
        NSDictionary *header = EapiRequestData(request)[@"header"];
        YTMU_ASSERT([header isKindOfClass:[NSDictionary class]], "%@ carried no eapi header", request.path);
        for (NSString *identity in @[@"MUSIC_A", @"MUSIC_U", @"NMTID", @"deviceId"]) {
            YTMU_ASSERT(!header[identity], "%@ carried %@ in its eapi header", request.path, identity);
        }
        NSMutableDictionary *cookieFields = [NSMutableDictionary dictionary];
        for (NSString *part in [cookie componentsSeparatedByString:@"; "]) {
            NSRange eq = [part rangeOfString:@"="];
            if (eq.location != NSNotFound) cookieFields[[part substringToIndex:eq.location].stringByRemovingPercentEncoding] = [part substringFromIndex:NSMaxRange(eq)].stringByRemovingPercentEncoding;
        }
        YTMU_ASSERT([cookieFields isEqualToDictionary:header], "%@ sent a cookie other than its header fields: %@", request.path, cookie);
        if ([request.path hasPrefix:@"/eapi/song/lyric"]) askedForLyrics = YES;
    }
    YTMU_ASSERT(askedForLyrics, "the song was never matched, so this test proves nothing");
    for (NSHTTPCookie *cookie in [[jar cookiesForURL:base] copy]) [jar deleteCookie:cookie];
    [server stop];
}

// The requests are api-enhanced's (util/request.js, eapi; module/cloudsearch.js,
// lyric_new.js, artist_detail.js), so when NetEase changes something the fix
// can be read off that project.
YTMU_TEST(NetEase_requests_areApiEnhancedOnes) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        id answer = @{@"code": @200};
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) {
            answer = @{@"code": @200, @"result": @{@"songs": @[@{@"id": @42, @"name": @"朝焼けの曲", @"ar": @[@{@"id": @7, @"name": @"ソラミネ"}], @"dt": @240000}]}};
        } else if ([request.path hasPrefix:@"/eapi/song/lyric"]) {
            answer = @{@"code": @200, @"lrc": @{@"lyric": @"[00:01.00]一行目\n[00:05.00]二行目\n"}};
        }
        return [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
    };
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];
    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, RateLimitInfo(@"朝焼けの曲"), &result, &error);
    YTMU_ASSERT(result.hasText, "no lyrics: %@", error);

    NSDictionary *searchData = nil, *lyricData = nil;
    for (YTMUTestHTTPRequest *request in server.requests) {
        YTMU_ASSERT_EQ_STR(request.method, @"POST");
        YTMU_ASSERT(![request.path containsString:@"?"], "%@ carried a query", request.path);
        YTMU_ASSERT_EQ_STR(HeaderValue(request, @"User-Agent"), @"NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)");
        NSDictionary *data = EapiRequestData(request);
        YTMU_ASSERT([data[@"e_r"] isEqual:@NO], "%@ e_r %@", request.path, data[@"e_r"]);
        NSDictionary *header = data[@"header"];
        YTMU_ASSERT_EQ_STR(header[@"os"], @"pc");
        YTMU_ASSERT_EQ_STR(header[@"appver"], @"3.1.17.204416");
        YTMU_ASSERT_EQ_STR(header[@"osver"], @"Microsoft-Windows-10-Professional-build-19045-64bit");
        YTMU_ASSERT_EQ_STR(header[@"channel"], @"netease");
        YTMU_ASSERT_EQ_STR(header[@"versioncode"], @"140");
        YTMU_ASSERT_EQ_STR(header[@"resolution"], @"1920x1080");
        YTMU_ASSERT(fabs([header[@"buildver"] doubleValue] - [NSDate date].timeIntervalSince1970) < 60, "buildver %@", header[@"buildver"]);
        YTMU_ASSERT([header[@"requestId"] rangeOfString:@"^[0-9]{13}_[0-9]{4}$" options:NSRegularExpressionSearch].location != NSNotFound, "requestId %@", header[@"requestId"]);
        if ([request.path isEqualToString:@"/eapi/cloudsearch/pc"]) searchData = data;
        if ([request.path isEqualToString:@"/eapi/song/lyric/v1"]) lyricData = data;
    }
    YTMU_ASSERT(searchData && lyricData, "paths %@", [server.requests valueForKey:@"path"]);
    YTMU_ASSERT(([searchData[@"type"] isEqual:@1] && [searchData[@"limit"] isEqual:@30] && [searchData[@"offset"] isEqual:@0] && [searchData[@"total"] isEqual:@YES]), "search data %@", searchData);
    YTMU_ASSERT(([lyricData[@"id"] isEqual:@42] && [lyricData[@"cp"] isEqual:@NO] && [lyricData[@"yv"] isEqual:@0] && [lyricData[@"tv"] isEqual:@0] && [lyricData[@"rv"] isEqual:@0]), "lyric data %@", lyricData);
    [server stop];
}

// cloudsearch orders by popularity: for a common title the right artist's
// song came 17th (紡ギ's こっちだよ, behind other artists' songs of that name),
// so asking for ten results found only its remixes, which have no lyrics.
YTMU_TEST(NetEase_search_readsPastTheFirstTenResults) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES});
    NSMutableArray *songs = [NSMutableArray array];
    for (NSInteger i = 0; i < 30; i++) {
        BOOL right = i == 16;
        [songs addObject:@{@"id": @(1000 + i), @"name": @"こっちだよ",
                           @"ar": @[@{@"id": @(500 + i), @"name": right ? @"紡ギ" : [NSString stringWithFormat:@"Band %ld", (long)i]}],
                           @"dt": @(right ? 100000 : 200000 + i * 1000)}];
    }
    __block NSInteger askedLimit = 0;
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        id answer = @{@"code": @200};
        if ([request.path hasPrefix:@"/eapi/cloudsearch/"]) {
            NSInteger limit = [EapiRequestData(request)[@"limit"] integerValue];
            askedLimit = MAX(askedLimit, limit);
            answer = @{@"code": @200, @"result": @{@"songs": [songs subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)MAX(limit, 0), songs.count))]}};
        } else if ([request.path hasPrefix:@"/eapi/song/lyric"]) {
            answer = @{@"code": @200, @"lrc": @{@"lyric": @"[00:01.00]一行目\n[00:05.00]二行目\n"}};
        }
        return [NSJSONSerialization dataWithJSONObject:answer options:0 error:nil];
    };
    YTMUNetEaseProvider *provider = [[YTMUNetEaseProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    provider.wordLibraryBaseURLs = @[];

    YTMULyricsSearchInfo *info = [[YTMULyricsSearchInfo alloc] init];
    info.videoId = @"vid-oideyo";
    info.title = @"こっちだよ";
    info.artist = @"紡ギ";
    info.duration = 100;
    YTMULyricsResult *result = nil; NSError *error = nil;
    SearchSync(provider, info, &result, &error);
    YTMU_ASSERT(askedLimit > 0, "could not read the search request");
    YTMU_ASSERT(result.hasText, "the 17th result was never seen (asked for %ld results): %@", (long)askedLimit, error);
    YTMU_ASSERT_EQ_STR(result.artists.firstObject, @"紡ギ");
    [server stop];
}
