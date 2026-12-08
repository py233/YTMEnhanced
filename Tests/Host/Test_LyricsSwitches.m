// The lyrics switches, judged by what the lyrics view shows: the real
// manager pipeline, a scripted lyrics source, stand-ins for Google's
// transliteration endpoint and the translation model, and a synced lyrics
// view in a window that hears about every change the way the app's does.
//
// What these guard against: a switch that is on but whose effect stops
// showing — romanization that arrived after the lyrics was dropped by the
// view's words-only shortcut until the switch was flipped off and on.
#import <UIKit/UIKit.h>
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "YTMUTestFakeLLM.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsCache.h"
#import "Lyrics/YTMURomanizationService.h"
#import "Lyrics/YTMUSyncedLyricsView.h"
#import "Lyrics/YTMULyricsPanelSupport.h"
#import "Translation/YTMUTranslator.h"

#pragma mark - Helpers

static NSDictionary *SWBaseSettings(void) {
    return @{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsPreferredSource": @"auto",
             @"lyricsShowInexact": @YES, @"lyricsRomanization": @YES, @"lyricsTranslationEnabled": @NO,
             @"lyricsShowTimeCodes": @NO,
             @"lyricsConvertChinese": @"disabled", @"lyricsDefaultText": @"♪",
             @"translationProvider": @"fake", @"translationTargetLang": @"zh-Hans"};
}

static void SWSpin(NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

static NSString *SWToken(void) {
    return [NSUUID.UUID.UUIDString substringToIndex:8];
}

// Synced lyrics with the given texts, a second apart, each with a time code.
static YTMULyricsResult *SWLyrics(NSString *source, NSString *title, NSArray<NSString *> *texts) {
    YTMULyricsResult *result = [[YTMULyricsResult alloc] init];
    result.sourceName = source;
    result.title = title;
    result.artists = @[@"Artist"];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSUInteger i = 0; i < texts.count; i++) {
        NSString *time = [NSString stringWithFormat:@"00:%02lu.00", (unsigned long)(i + 1)];
        [lines addObject:[YTMULyricLine lineWithTime:time timeInMs:(NSTimeInterval)((i + 1) * 1000) durationMs:1000 text:texts[i]]];
    }
    result.lines = lines;
    return result;
}

static NSArray<NSString *> *SWJapaneseA(void) {
    return @[@"灯りが消えても歩いてゆこう", @"白い鳥が遠くの空へ飛んだ", @"まだ眠れないままで", @"小さな声で名前を呼んでた"];
}

static NSArray<NSString *> *SWJapaneseB(void) {
    return @[@"遠い街の灯りがひとつずつ消えてく", @"今でも君の歌を口ずさんでいる", @"置いてきた傘を取りに戻るよ", @"古い写真の色が褪せてく"];
}

// Google's transliteration endpoint: "romaji-<length of the line>", after
// `delay` so the lyrics are on screen before it lands.
static YTMUTestHTTPServer *SWRomajiServer(NSTimeInterval delay) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responseDelay = delay;
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        NSURLComponents *components = [NSURLComponents componentsWithString:[@"http://x" stringByAppendingString:request.path]];
        NSString *q = @"";
        for (NSURLQueryItem *item in components.queryItems) if ([item.name isEqualToString:@"q"]) q = item.value;
        headers[@"Content-Type"] = @"application/json";
        return [NSJSONSerialization dataWithJSONObject:@{@"sentences": @[@{@"src_translit": [NSString stringWithFormat:@"romaji-%lu", (unsigned long)q.length]}]}
                                               options:0 error:nil];
    };
    return server;
}

@interface SWHarness : NSObject
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) YTMUSyncedLyricsView *view;
@property (nonatomic, strong) YTMUTestFakeLyricsProvider *provider;
@property (nonatomic, strong) YTMUTestFakeLLM *llm;
@property (nonatomic, strong) YTMUTestHTTPServer *romaji;
@property (nonatomic, copy) NSString *savedRomajiEndpoint;
@property (nonatomic, strong) id savedTranslators;
@end

@implementation SWHarness

+ (instancetype)harnessWithSettings:(NSDictionary *)extra romajiDelay:(NSTimeInterval)delay {
    SWHarness *h = [[SWHarness alloc] init];
    NSMutableDictionary *settings = [SWBaseSettings() mutableCopy];
    [settings addEntriesFromDictionary:extra ?: @{}];
    YTMUTestSetSettings(settings);

    h.romaji = SWRomajiServer(delay);
    YTMURomanizationService *service = [YTMURomanizationService sharedService];
    h.savedRomajiEndpoint = service.endpointBaseURL;
    service.endpointBaseURL = h.romaji.baseURL;
    [service clearMemoryCache];

    h.llm = [[YTMUTestFakeLLM alloc] init];
    h.llm.translationHandler = ^NSArray<NSString *> *(YTMUTranslationRequest *request, NSError **error) {
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *line in request.lines) [out addObject:[@"T: " stringByAppendingString:line]];
        return out;
    };
    h.savedTranslators = [[YTMUTranslator sharedTranslator] valueForKey:@"providers"];
    [[YTMUTranslator sharedTranslator] setValue:@{@"fake": h.llm} forKey:@"providers"];

    h.provider = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"SW"];
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
    [manager setValue:@[h.provider] forKey:@"providers"];

    h.window = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    h.view = [[YTMUSyncedLyricsView alloc] initWithFrame:CGRectMake(0, 0, 390, 700)];
    [h.window addSubview:h.view];
    h.window.hidden = NO;
    return h;
}

// Plays a song whose lyrics are `texts`.
- (void)playSong:(NSString *)videoId texts:(NSArray<NSString *> *)texts {
    NSString *title = [@"Song " stringByAppendingString:videoId];
    self.provider.result = SWLyrics(@"SW", title, texts);
    [[YTMULyricsManager sharedManager] refreshWithInfo:YTMUTestInfo(videoId, title, @"Artist")];
}

- (NSArray *)lineViews {
    return [self.view valueForKey:@"lineViews"] ?: @[];
}

- (NSString *)line:(NSUInteger)index text:(NSString *)key {
    NSArray *lines = [self lineViews];
    return index < lines.count ? ([lines[index] valueForKey:key] ?: @"") : nil;
}

- (BOOL)shows:(NSArray<NSString *> *)texts {
    NSArray *lines = [self lineViews];
    if (lines.count != texts.count) return NO;
    for (NSUInteger i = 0; i < texts.count; i++) {
        if (![[lines[i] valueForKey:@"mainText"] isEqualToString:texts[i]]) return NO;
    }
    return YES;
}

// Every line shows its romanization ("romaji-<length>").
- (BOOL)showsRomanizationFor:(NSArray<NSString *> *)texts {
    if (![self shows:texts]) return NO;
    for (NSUInteger i = 0; i < texts.count; i++) {
        NSString *expected = [NSString stringWithFormat:@"romaji-%lu", (unsigned long)texts[i].length];
        if (![[self line:i text:@"romanText"] isEqualToString:expected]) return NO;
    }
    return YES;
}

- (BOOL)showsNoRomanization {
    NSArray *lines = [self lineViews];
    if (!lines.count) return NO;
    for (id line in lines) if ([[line valueForKey:@"romanText"] length]) return NO;
    return YES;
}

- (BOOL)showsTranslationFor:(NSArray<NSString *> *)texts {
    if (![self shows:texts]) return NO;
    for (NSUInteger i = 0; i < texts.count; i++) {
        if (![[self line:i text:@"translationText"] isEqualToString:[@"T: " stringByAppendingString:texts[i]]]) return NO;
    }
    return YES;
}

- (BOOL)showsNoTranslation {
    NSArray *lines = [self lineViews];
    if (!lines.count) return NO;
    for (id line in lines) if ([[line valueForKey:@"translationText"] length]) return NO;
    return YES;
}

- (void)tearDown {
    [self.view removeFromSuperview];
    self.window.hidden = YES;
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];
    [manager setValue:@[] forKey:@"providers"];
    [manager clearCurrent];
    [[YTMUTranslator sharedTranslator] setValue:self.savedTranslators forKey:@"providers"];
    [YTMURomanizationService sharedService].endpointBaseURL = self.savedRomajiEndpoint;
    [[YTMURomanizationService sharedService] clearMemoryCache];
    [self.romaji stop];
}

@end

#pragma mark - Romanization

// The report: romanization on, but a song's romaji never showed until the
// switch went off and on again.
YTMU_TEST(Switches_romanization_showsWhenItArrives_withoutTouchingTheSwitch) {
    SWHarness *h = [SWHarness harnessWithSettings:nil romajiDelay:0.3];
    NSArray *texts = SWJapaneseA();
    [h playSong:[@"sw-ro-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return [h shows:texts]; }), "lyrics never shown");
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:texts]; }),
                "romanization arrived (%@) but the view shows %@",
                [YTMULyricsManager sharedManager].currentResult.romanizedLineTexts, [h line:0 text:@"romanText"]);
    [h tearDown];
}

YTMU_TEST(Switches_romanization_staysOnSongAfterSong) {
    SWHarness *h = [SWHarness harnessWithSettings:nil romajiDelay:0.2];
    NSArray *first = SWJapaneseA(), *second = SWJapaneseB();
    [h playSong:[@"sw-next1-" stringByAppendingString:SWToken()] texts:first];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:first]; }), "first song: no romanization shown");
    [h playSong:[@"sw-next2-" stringByAppendingString:SWToken()] texts:second];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:second]; }), "next song: no romanization shown (line 0: %@)", [h line:0 text:@"romanText"]);
    // And back to the first one (its romaji now cached).
    [h playSong:[@"sw-next3-" stringByAppendingString:SWToken()] texts:first];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:first]; }), "third song: no romanization shown");
    YTMU_ASSERT(YTMULyricsSettingsBool(@"lyricsRomanization", NO), "the switch was turned off along the way");
    [h tearDown];
}

YTMU_TEST(Switches_romanization_switch_hidesAndShowsAtOnce_withoutSearchingAgain) {
    SWHarness *h = [SWHarness harnessWithSettings:nil romajiDelay:0.0];
    NSArray *texts = SWJapaneseA();
    [h playSong:[@"sw-rosw-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:texts]; }), "no romanization shown");
    NSUInteger searches = h.provider.searchCount;

    YTMULyricsPageSetSetting(@"lyricsRomanization", @NO);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h showsNoRomanization]; }), "switched off, still shown");
    YTMULyricsPageSetSetting(@"lyricsRomanization", @YES);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h showsRomanizationFor:texts]; }), "switched on, not shown");
    SWSpin(0.3);
    YTMU_ASSERT_EQ_INT(h.provider.searchCount, searches);
    [h tearDown];
}

// Switched on while the song plays, with nothing fetched for it yet.
YTMU_TEST(Switches_romanization_switchedOnMidSong_fetchesAndShows) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsRomanization": @NO} romajiDelay:0.1];
    NSArray *texts = SWJapaneseB();
    [h playSong:[@"sw-romid-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return [h shows:texts]; }), "lyrics never shown");
    SWSpin(0.3);
    YTMU_ASSERT([h showsNoRomanization], "romanization shown while off");
    YTMU_ASSERT_EQ_INT(h.romaji.requests.count, 0);
    YTMULyricsPageSetSetting(@"lyricsRomanization", @YES);
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:texts]; }), "switched on mid-song, never shown");
    [h tearDown];
}

#pragma mark - Translation

YTMU_TEST(Switches_translation_showsWhenItArrives_andTheSwitchHidesIt) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsTranslationEnabled": @YES} romajiDelay:0.2];
    NSArray *texts = SWJapaneseA();
    [h playSong:[@"sw-tr-" stringByAppendingString:SWToken()] texts:texts];
    // Both decorations arrive after the lyrics, in either order: both show.
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsTranslationFor:texts] && [h showsRomanizationFor:texts]; }),
                "translation %@ / romanization %@", [h line:0 text:@"translationText"], [h line:0 text:@"romanText"]);

    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @NO);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h showsNoTranslation]; }), "switched off, still shown");
    YTMU_ASSERT([h showsRomanizationFor:texts], "hiding the translation took the romanization with it");
    YTMULyricsPageSetSetting(@"lyricsTranslationEnabled", @YES);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h showsTranslationFor:texts]; }), "switched on, not shown");
    YTMU_ASSERT([h showsRomanizationFor:texts], "showing the translation took the romanization with it");
    [h tearDown];
}

YTMU_TEST(Switches_translation_staysOnSongAfterSong) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsTranslationEnabled": @YES, @"lyricsRomanization": @NO} romajiDelay:0.0];
    NSArray *first = SWJapaneseA(), *second = SWJapaneseB();
    [h playSong:[@"sw-trn1-" stringByAppendingString:SWToken()] texts:first];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsTranslationFor:first]; }), "first song: no translation");
    [h playSong:[@"sw-trn2-" stringByAppendingString:SWToken()] texts:second];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsTranslationFor:second]; }), "next song: no translation");
    [h tearDown];
}

#pragma mark - Display switches

YTMU_TEST(Switches_timeCodes_switch_showsAndHidesThem) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsRomanization": @NO} romajiDelay:0.0];
    NSArray *texts = @[@"First line", @"Second line", @"Third line"];
    [h playSong:[@"sw-tc-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return [h shows:texts]; }), "lyrics never shown");
    UILabel *(^timeLabel)(NSUInteger) = ^UILabel *(NSUInteger i) { return [[h lineViews][i] valueForKey:@"timeLabel"]; };
    YTMU_ASSERT(timeLabel(0).hidden, "time codes shown while off");

    YTMULyricsPageSetSetting(@"lyricsShowTimeCodes", @YES);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h lineViews].count == 3 && !timeLabel(1).hidden; }), "switched on, not shown");
    YTMU_ASSERT_EQ_STR(timeLabel(1).text, @"[00:02.00]");
    YTMULyricsPageSetSetting(@"lyricsShowTimeCodes", @NO);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h lineViews].count == 3 && timeLabel(1).hidden; }), "switched off, still shown");
    [h tearDown];
}

YTMU_TEST(Switches_chineseConversion_appliesAndReverts) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsRomanization": @NO} romajiDelay:0.0];
    NSArray *texts = @[@"我爱你", @"后来的日子"];
    [h playSong:[@"sw-cc-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return [h shows:texts]; }), "lyrics never shown");
    YTMULyricsPageSetSetting(@"lyricsConvertChinese", @"simplifiedToTraditional");
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h shows:@[@"我愛你", @"後來的日子"]]; }), "not converted: %@", [h line:0 text:@"mainText"]);
    YTMULyricsPageSetSetting(@"lyricsConvertChinese", @"disabled");
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h shows:texts]; }), "not reverted: %@", [h line:0 text:@"mainText"]);
    [h tearDown];
}

YTMU_TEST(Switches_emptyLineText_followsTheSetting) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsRomanization": @NO} romajiDelay:0.0];
    NSArray *texts = @[@"Before the break", @"", @"After the break", @"The end"];
    [h playSong:[@"sw-dt-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(5.0, ^BOOL{ return [[h line:1 text:@"mainText"] isEqualToString:@"♪"]; }), "empty line shows %@", [h line:1 text:@"mainText"]);
    YTMULyricsPageSetSetting(@"lyricsDefaultText", @"dash");
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [[h line:1 text:@"mainText"] isEqualToString:@"———"]; }), "empty line shows %@", [h line:1 text:@"mainText"]);
    YTMU_ASSERT_EQ_STR([h line:0 text:@"mainText"], @"Before the break");
    [h tearDown];
}

// Focus blur and the line effect restyle the lines; neither may take the
// romanization or the translation with it.
YTMU_TEST(Switches_lineStyleSwitches_keepRomanizationAndTranslation) {
    SWHarness *h = [SWHarness harnessWithSettings:@{@"lyricsTranslationEnabled": @YES} romajiDelay:0.0];
    NSArray *texts = SWJapaneseB();
    [h playSong:[@"sw-style-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsTranslationFor:texts] && [h showsRomanizationFor:texts]; }), "decorations never shown");
    NSArray *built = [h lineViews];
    YTMULyricsPageSetSetting(@"lyricsFocusBlur", @NO);
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h lineViews].count && [h lineViews].firstObject != built.firstObject; }), "focus blur switch did nothing");
    YTMU_ASSERT([h showsTranslationFor:texts] && [h showsRomanizationFor:texts], "focus blur switch dropped a decoration");
    built = [h lineViews];
    YTMULyricsPageSetSetting(@"lyricsLineEffect", @"scale");
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [h lineViews].count && [h lineViews].firstObject != built.firstObject; }), "line effect switch did nothing");
    YTMU_ASSERT([h showsTranslationFor:texts] && [h showsRomanizationFor:texts], "line effect switch dropped a decoration");
    [h tearDown];
}

#pragma mark - Word times next to the other decorations

// Word times borrowed from another source, landing after the lyrics, update
// the lines in place — and keep the romanization; romanization landing after
// word times shows too.
YTMU_TEST(Switches_wordTimesAndRomanization_landInEitherOrder) {
    SWHarness *h = [SWHarness harnessWithSettings:nil romajiDelay:0.0];
    NSArray *texts = SWJapaneseA();
    [h playSong:[@"sw-wr-" stringByAppendingString:SWToken()] texts:texts];
    YTMU_ASSERT(YTMUTestWaitUntil(8.0, ^BOOL{ return [h showsRomanizationFor:texts]; }), "no romanization shown");
    YTMULyricsManager *manager = [YTMULyricsManager sharedManager];

    // Word times after the romanization: in place, romanization kept.
    NSArray *built = [h lineViews];
    YTMULyricsResult *withWords = [manager.currentResult copy];
    NSMutableArray *lines = [NSMutableArray array];
    for (YTMULyricLine *line in withWords.lines) {
        YTMULyricLine *copy = [line copy];
        copy.words = @[[YTMULyricWord wordWithRange:NSMakeRange(0, 2) startMs:line.timeInMs endMs:line.timeInMs + 300]];
        [lines addObject:copy];
    }
    withWords.lines = lines;
    withWords.wordTimingsSource = @"Other";
    [manager setValue:withWords forKey:@"currentResult"];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsDidUpdateNotification object:manager];
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [[[h lineViews][0] valueForKey:@"words"] count] == 1; }), "words never reached the lines");
    YTMU_ASSERT([h lineViews].firstObject == built.firstObject, "a words-only change rebuilt the lines");
    YTMU_ASSERT([h showsRomanizationFor:texts], "word times took the romanization away");

    // New romanization on the same lines: shown, words kept.
    YTMULyricsResult *reromanized = [manager.currentResult copy];
    NSMutableArray *romanized = [NSMutableArray array];
    NSMutableArray *romanLines = [NSMutableArray array];
    for (YTMULyricLine *line in reromanized.lines) {
        YTMULyricLine *copy = [line copy];
        copy.romanizedText = [@"new-" stringByAppendingString:line.text];
        [romanized addObject:copy.romanizedText];
        [romanLines addObject:copy];
    }
    reromanized.lines = romanLines;
    reromanized.romanizedLineTexts = romanized;
    [manager setValue:reromanized forKey:@"currentResult"];
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsDidUpdateNotification object:manager];
    YTMU_ASSERT(YTMUTestWaitUntil(3.0, ^BOOL{ return [[h line:0 text:@"romanText"] hasPrefix:@"new-"]; }), "new romanization not shown: %@", [h line:0 text:@"romanText"]);
    YTMU_ASSERT([[[h lineViews][0] valueForKey:@"words"] count] == 1, "the words were lost");
    [h tearDown];
}
