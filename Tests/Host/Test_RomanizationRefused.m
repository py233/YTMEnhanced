// Google's transliteration endpoint refuses some networks outright. A refusal
// pauses Google and the system reads the lines instead; those readings are shown but not kept, so a later
// play asks Google again.
#import <UIKit/UIKit.h>
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsCache.h"
#import "Lyrics/YTMULyricsTabOverlayView.h"
#import "Lyrics/YTMURomanizationService.h"

static NSArray<NSString *> *RRLines(void) {
    return @[@"空は青い", @"遠くの街へ歩いていこう", @"さよなら、またね！", @"小さな声で呼んでいた", @"青空"];
}

static YTMULyricsResult *RRPlainResult(NSString *source, NSUInteger count) {
    YTMULyricsResult *r = [[YTMULyricsResult alloc] init];
    r.sourceName = source; r.title = @"Made Up Song"; r.artists = @[@"Made Up Artist"];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) [lines addObject:RRLines()[i % RRLines().count]];
    r.plainLyrics = [lines componentsJoinedByString:@"\n"];
    return r;
}

static YTMUTestHTTPServer *RRRefusingGoogle(void) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setTextResponse:@"<html><title>Sorry...</title>your computer or network may be sending automated queries</html>"
                contentType:@"text/html" status:429];
    return server;
}

static YTMUTestHTTPServer *RRAnsweringGoogle(void) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        headers[@"Content-Type"] = @"application/json";
        return [NSJSONSerialization dataWithJSONObject:@{@"sentences": @[@{@"src_translit": @"romaji-from-google"}]} options:0 error:nil];
    };
    return server;
}

static YTMULyricsManager *RRManager(YTMUTestFakeLyricsProvider *provider) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @YES, @"lyricsPreferredSource": @"auto", @"translationProvider": @"google-translate"});
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent]; [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:@[provider] forKey:@"providers"];
    return m;
}

static BOOL RRAllFilled(YTMULyricsManager *m, NSUInteger count) {
    NSArray<NSString *> *r = m.currentResult.romanizedLineTexts;
    if (r.count != count) return NO;
    for (NSString *line in r) if (!line.length) return NO;
    return YES;
}

YTMU_TEST(Romanization_systemReading_ofMadeUpLines) {
    YTMURomanizationService *service = [YTMURomanizationService sharedService];
    YTMU_ASSERT_EQ_STR([service systemRomanizationOfText:@"空は青い" sourceLanguage:@"ja"], @"sora wa aoi");
    YTMU_ASSERT_EQ_STR([service systemRomanizationOfText:@"遠くの街へ" sourceLanguage:@"ja"], @"tooku no machi e");
    YTMU_ASSERT_EQ_STR([service systemRomanizationOfText:@"青空" sourceLanguage:@"ja"], @"aozora");
    NSString *marks = [service systemRomanizationOfText:@"「さよなら」、またね！" sourceLanguage:@"ja"];
    YTMU_ASSERT([marks hasPrefix:@"sayonara,"] && [marks hasSuffix:@"!"], "punctuation kept at the word before it: %@", marks);
    YTMU_ASSERT_EQ_STR([service systemRomanizationOfText:@"안녕하세요" sourceLanguage:@"auto"], @"annyeonghaseyo");
    YTMU_ASSERT_EQ_STR([service systemRomanizationOfText:@"  " sourceLanguage:@"ja"], @"");
}

YTMU_TEST(Romanization_googleRefusal_pausesIt_andTheSystemReadsTheLines) {
    YTMUTestHTTPServer *refusing = RRRefusingGoogle();
    YTMURomanizationService *service = [YTMURomanizationService sharedService];
    NSString *savedEndpoint = service.endpointBaseURL;
    service.endpointBaseURL = refusing.baseURL;
    [service clearMemoryCache];

    YTMUTestFakeLyricsProvider *p = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"RR"];
    p.result = RRPlainResult(@"RR", 20);
    YTMULyricsManager *m = RRManager(p);
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"v-rr", @"Made Up Song", @"Made Up Artist");
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return RRAllFilled(m, 20); }),
                "lines not read by the system after the refusal (have %@)", m.currentResult.romanizedLineTexts);
    YTMU_ASSERT_EQ_STR(m.currentResult.romanizedLineTexts[0], @"sora wa aoi");
    YTMU_ASSERT(service.paused, "a refusal must pause Google");
    // The six sent alongside the first are all it got; the other lines
    // were read without asking.
    YTMU_ASSERT(refusing.requests.count <= 6, "kept asking through the refusal: %lu requests", (unsigned long)refusing.requests.count);

    // Shown, not kept: neither the lyrics cache nor the romanization cache
    // holds the system's readings.
    YTMUTestWaitUntil(0.3, ^BOOL{ return NO; });
    YTMULyricsResult *cached = [[YTMULyricsCache sharedCache] resultForKey:[YTMULyricsCache cacheKeyForInfo:info source:@"RR"]];
    YTMU_ASSERT(cached.romanizedLineTexts.count == 0, "system readings were kept in the lyrics cache: %@", cached.romanizedLineTexts);

    // Played again while paused: read again, still nothing sent.
    NSUInteger sent = refusing.requests.count;
    [m clearCurrent];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{ return RRAllFilled(m, 20); }), "replay while paused not read");
    YTMU_ASSERT_EQ_INT(refusing.requests.count, sent);

    // Google answering again (here: the endpoint set anew, which ends the
    // pause): the next play has Google's readings.
    YTMUTestHTTPServer *answering = RRAnsweringGoogle();
    service.endpointBaseURL = answering.baseURL;
    YTMU_ASSERT(!service.paused, "a new endpoint is not paused");
    [m clearCurrent];
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{
        NSArray *r = m.currentResult.romanizedLineTexts;
        return r.count == 20 && [r[0] isEqualToString:@"romaji-from-google"] && [r[19] isEqualToString:@"romaji-from-google"];
    }), "Google's readings never replaced the system's (have %@)", m.currentResult.romanizedLineTexts.firstObject);

    service.endpointBaseURL = savedEndpoint;
    [refusing stop];
    [answering stop];
    [m clearCurrent];
}

// The panel shows plain lyrics (lyrics from a video's description) as one
// text view; the romanization that lands after them must appear in it.
YTMU_TEST(Romanization_refused_plainLyricsInThePanel_showTheSystemReading) {
    YTMUTestHTTPServer *refusing = RRRefusingGoogle();
    YTMURomanizationService *service = [YTMURomanizationService sharedService];
    NSString *savedEndpoint = service.endpointBaseURL;
    service.endpointBaseURL = refusing.baseURL;
    [service clearMemoryCache];

    YTMUTestFakeLyricsProvider *p = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"RRPanel"];
    p.result = RRPlainResult(@"RRPanel", 5);
    YTMULyricsManager *m = RRManager(p);

    UIWindow *window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 1180, 820)];
    window.hidden = NO;
    YTMULyricsTabOverlayView *overlay = [[YTMULyricsTabOverlayView alloc] initWithFrame:window.bounds];
    [window addSubview:overlay];

    [m refreshWithInfo:YTMUTestInfo(@"v-rr-panel", @"Made Up Song", @"Made Up Artist")];
    YTMU_ASSERT(YTMUTestWaitUntil(8, ^BOOL{
        [overlay ytmu_renderTabOverlay];
        return [overlay.lyricsTextView.attributedText.string containsString:@"sora wa aoi"];
    }), "the panel never showed the reading: %@", overlay.lyricsTextView.attributedText.string);
    YTMU_ASSERT(!overlay.lyricsTextView.hidden, "plain lyrics are shown as text");

    [overlay removeFromSuperview];
    window.hidden = YES;
    service.endpointBaseURL = savedEndpoint;
    [refusing stop];
    [m clearCurrent];
}

// A redraw is skipped only when nothing changed, and "changed" is counted,
// not read off an address another result may reuse.
YTMU_TEST(LyricsManager_revisions_countReplacements_notAddresses) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES});
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent];
    YTMULyricsResult *a = RRPlainResult(@"Rev", 3);
    [m setValue:a forKey:@"currentResult"];
    NSUInteger afterA = m.resultRevision;
    [m setValue:a forKey:@"currentResult"];
    YTMU_ASSERT_EQ_INT(m.resultRevision, afterA);                   // the same result again
    YTMULyricsResult *b = [a copy];
    b.romanizedLineTexts = @[@"x", @"y", @"z"];
    [m setValue:b forKey:@"currentResult"];
    YTMU_ASSERT_EQ_INT(m.resultRevision, afterA + 1);

    NSUInteger t = m.translationRevision;
    [m setValue:@[@"one", @"two"] forKey:@"translatedLines"];
    YTMU_ASSERT_EQ_INT(m.translationRevision, t + 1);
    [m setValue:[@[@"one", @"two"] mutableCopy] forKey:@"translatedLines"];
    YTMU_ASSERT_EQ_INT(m.translationRevision, t + 1);              // equal lines again
    [m clearCurrent];
}
