#import "YTMULyricsManager.h"
#import "YTMULyricsWideLayout.h"
#import "YTMULyricsCache.h"
#import "YTMULyricsTextProcessor.h"
#import "YTMULyricsTitleNormalizer.h"
#import "YTMUInnerTubeDescriptionFetcher.h"
#import "YTMULyricsDescriptionExtractor.h"
#import "../Translation/YTMUTranslationCache.h"
#import "../Translation/YTMUTranslator.h"
#import "../Translation/YTMUPromptBuilder.h"
#import "../Translation/YTMUTranslationTypes.h"
#import "Providers/YTMUYTMusicProvider.h"
#import "Providers/YTMULRCLibProvider.h"
#import "Providers/YTMUNetEaseProvider.h"
#import "Providers/YTMUMusixMatchProvider.h"
#import "Providers/YTMUGeniusProvider.h"
#import "Providers/YTMUDescriptionProvider.h"
#import "Providers/YTMUUnisonProvider.h"
#import "Providers/YTMUBetterLyricsProvider.h"
#import "../Utils/NSBundle+YTMU.h"
#import "YTMURomanizationService.h"
#import "YTMUWordLyrics.h"
#import <NaturalLanguage/NaturalLanguage.h>

static NSString *YTMULyricsManagerLocalized(NSString *key, NSString *fallback) {
    return [NSBundle.ytmu_defaultBundle localizedStringForKey:key value:fallback table:nil] ?: (fallback ?: key);
}

@interface YTMULyricsManager ()
@property (nonatomic, strong) NSMutableSet<NSString *> *localizedRepassVideoIds;   // videos already searched by their localized names
@property (nonatomic, strong) NSArray<id<YTMULyricsProvider>> *providers;
@property (nonatomic, readonly) NSDictionary<NSString *, id<YTMULyricsProvider>> *providersByName;
@property (nonatomic, readwrite) YTMULyricsFetchState state;
@property (nonatomic, copy, readwrite) NSString *activeVideoId;
@property (nonatomic, strong, readwrite) YTMULyricsResult *currentResult;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *translatedLines;
@property (nonatomic, copy, readwrite) NSString *translationAttribution;
@property (nonatomic, copy, readwrite) NSString *lastErrorMessage;
@property (nonatomic, copy, readwrite) NSDictionary<NSString *, NSString *> *sourceAvailability;
@property (nonatomic) NSUInteger requestGeneration;
@property (nonatomic, strong, readwrite) YTMULyricsSearchInfo *lastSearchInfo;
// How long one provider may hold up a pass before it is skipped. Every
// provider bounds its own requests (≈8 s each), but NetEase's
// candidate-by-candidate lyric fetch and Genius's two legs can stack
// several of those; this keeps the chain moving regardless. A late answer
// is still cached and still updates the availability chip.
@property (nonatomic) NSTimeInterval providerBudgetSeconds;
// How long after a lookup that found nothing because a source failed on the
// network (a timeout, a dropped or switched connection) those sources are
// asked once more. See -scheduleNetworkRetryForInfo:providers:generation:.
@property (nonatomic) NSTimeInterval networkRetrySeconds;
@property (nonatomic, strong) NSMutableSet<NSString *> *networkRetriedVideoIds;   // videos already asked again
// How long after a result lands (or the chain is exhausted) the remaining
// providers are probed for the status chips. See
// -scheduleProbeOfRemainingProviders:generation:afterDelay:.
@property (nonatomic) NSTimeInterval probeDelaySeconds;
// Per provider: when it last answered with lyrics and when it last failed
// (network/API error or timeout; "no match" is not a failure). Main thread
// only. Logged when a lookup is exhausted so a broken reverse-engineered
// endpoint is obvious from the log instead of looking like "no lyrics".
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *providerHealth;
// The translation that was on screen when translation was switched off,
// with what it was for ("videoId|source|lines"), so switching it back on
// shows it again at once.
@property (nonatomic, copy) NSArray<NSString *> *stashedTranslatedLines;
@property (nonatomic, copy) NSString *stashedTranslationAttribution;
@property (nonatomic, copy) NSString *stashedTranslationKey;
@end

// Result of a single provider pass. provider/result are set together
// — if result is nil the pass exhausted every provider with no match.
typedef void (^YTMULyricsTryProvidersCompletion)(YTMULyricsResult *_Nullable result,
                                                 id<YTMULyricsProvider> _Nullable provider,
                                                 NSArray<NSString *> *_Nonnull errors);

// One walk over an ordered provider list for one search. Carries the
// cursor and the running fallback so the recursion below does not have to
// thread nine parameters through every step.
@interface YTMULyricsProviderPass : NSObject
@property (nonatomic, copy) NSArray<id<YTMULyricsProvider>> *providers;
@property (nonatomic) NSUInteger index;
@property (nonatomic, copy) YTMULyricsSearchInfo *info;
@property (nonatomic) NSUInteger generation;
@property (nonatomic, strong) NSMutableArray<NSString *> *errors;
@property (nonatomic, strong, nullable) YTMULyricsResult *fallbackResult;     // best imperfect-but-similar so far
@property (nonatomic, strong, nullable) id<YTMULyricsProvider> fallbackProvider;
@property (nonatomic) BOOL updateAvailability;                                  // raw pass drives the status chips; re-pass is silent
@property (nonatomic, copy) YTMULyricsTryProvidersCompletion completion;
// Results already taken as this video's song, and those turned away as
// another song with the provider that sent each: a later source can confirm
// one of the latter (see YTMULMResultConfirmedBy).
@property (nonatomic, strong) NSMutableArray<YTMULyricsResult *> *confirmedResults;
@property (nonatomic, strong) NSMutableArray<NSArray *> *rejectedResults;          // @[result, provider]
// Sources that failed on the network rather than answering (see
// YTMULMErrorIsTransientNetwork) or ran past the budget.
@property (nonatomic, strong) NSMutableArray<id<YTMULyricsProvider>> *networkFailures;
@end
@implementation YTMULyricsProviderPass
- (instancetype)init {
    self = [super init];
    if (self) {
        _confirmedResults = [NSMutableArray array];
        _rejectedResults = [NSMutableArray array];
        _networkFailures = [NSMutableArray array];
    }
    return self;
}
@end

static BOOL YTMULMResultTimingMisfits(YTMULyricsResult *result, YTMULyricsSearchInfo *info);
static YTMULyricsSearchInfo *YTMULMInfoAsPlayed(YTMULyricsSearchInfo *info);

@implementation YTMULyricsManager

// Results are never changed once set (a change is a copy), so the same
// object again is no change; the same translations again neither.
- (void)setCurrentResult:(YTMULyricsResult *)currentResult {
    if (currentResult == _currentResult) return;
    _currentResult = currentResult;
    _resultRevision++;
}

- (void)setTranslatedLines:(NSArray<NSString *> *)translatedLines {
    if (translatedLines == _translatedLines || [translatedLines isEqualToArray:_translatedLines]) return;
    _translatedLines = [translatedLines copy];
    _translationRevision++;
}

- (NSString *)translationProviderDisplayName {
    NSString *provider = YTMULyricsSettingsString(@"translationProvider", YTMUTranslationProviderGoogle);
    NSString *name = nil;
    NSString *model = nil;
    if ([provider isEqualToString:YTMUTranslationProviderGoogle]) {
        name = YTMULyricsManagerLocalized(@"PROVIDER_GOOGLE", @"Google Translate");
        model = @"google-translate";
    } else if ([provider isEqualToString:YTMUTranslationProviderAnthropic]) {
        name = YTMULyricsManagerLocalized(@"PROVIDER_ANTHROPIC", @"Anthropic");
        model = YTMULyricsSettingsString(@"translationModel_anthropic", YTMUTranslationDefaultModelForProvider(provider));
    } else if ([provider isEqualToString:YTMUTranslationProviderGemini]) {
        name = YTMULyricsManagerLocalized(@"PROVIDER_GEMINI", @"Gemini");
        model = YTMULyricsSettingsString(@"translationModel_gemini", YTMUTranslationDefaultModelForProvider(provider));
    } else if ([provider isEqualToString:YTMUTranslationProviderOpenAI]) {
        name = YTMULyricsManagerLocalized(@"PROVIDER_OPENAI", @"OpenAI-compatible");
        model = YTMULyricsSettingsString(@"translationModel_openai-compatible", YTMUTranslationDefaultModelForProvider(provider));
    } else if ([provider isEqualToString:YTMUTranslationProviderOpenCode]) {
        name = YTMULyricsManagerLocalized(@"PROVIDER_OPENCODE", @"OpenCode");
        model = YTMULyricsSettingsString(@"translationModel_opencode", YTMUTranslationDefaultModelForProvider(provider));
    }

    if (!name.length) name = provider.length ? provider : YTMULyricsManagerLocalized(@"LYRICS_PROVIDER_FALLBACK", @"translator");
    return model.length ? [NSString stringWithFormat:@"%@ (%@)", name, model] : name;
}

+ (instancetype)sharedManager {
    static YTMULyricsManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [[self alloc] init];
    });
    return manager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // Order matters here:
        //   YTMusic / NetEase / MusixMatch / Genius — fast, cheap, run first.
        //   Description — runs AFTER the cheap DBs but BEFORE LRCLib.
        //     Description has two short-circuit guards: (a) if the
        //     description string isn't in the search info yet, it
        //     returns an instant miss; (b) if there's no LLM provider
        //     configured, same. So in raw pass (description still
        //     fetching from InnerTube) it costs ~0ms. In re-refresh
        //     (after InnerTube completes), it usually hits and saves
        //     us LRCLib's 6-8s timeout.
        //   LRCLib — last because its fallback path can take up to its
        //     8s deadline before giving up; placing it after Description
        //     means a successful Description hit returns the result
        //     without waiting on LRCLib.
        //   Unison / BetterLyrics — word-timed sources with thin coverage,
        //     after the big databases. Their word times (and NetEase's and
        //     Musixmatch's) are also borrowed by lyrics that time only lines: see
        //     -borrowWordTimingsForInfo:generation:notify:.
        _providers = @[
            [[YTMUYTMusicProvider alloc] init],
            [[YTMUNetEaseProvider alloc] init],
            [[YTMUMusixMatchProvider alloc] init],
            [[YTMUGeniusProvider alloc] init],
            [[YTMUUnisonProvider alloc] init],
            [[YTMUBetterLyricsProvider alloc] init],
            [[YTMUDescriptionProvider alloc] init],
            [[YTMULRCLibProvider alloc] init],
        ];
        [self registerVideoKeyedSources];
        _state = YTMULyricsFetchStateIdle;
        _activeVideoId = @"";
        _translatedLines = @[];
        _translationAttribution = @"";
        _lastErrorMessage = @"";
        _sourceAvailability = @{};
        _providerBudgetSeconds = 20.0;
        _networkRetrySeconds = 6.0;
        _probeDelaySeconds = 1.5;
        _providerHealth = [NSMutableDictionary dictionary];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(settingsDidChange:)
                                                     name:YTMULyricsSettingsDidChangeNotification
                                                   object:nil];
    }
    return self;
}

- (NSDictionary<NSString *,id<YTMULyricsProvider>> *)providersByName {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (id<YTMULyricsProvider> provider in self.providers) dict[[provider providerName]] = provider;
    return dict;
}

- (void)notify {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsStateDidChangeNotification object:self];
        [[NSNotificationCenter defaultCenter] postNotificationName:YTMULyricsDidUpdateNotification object:self];
    });
}

static BOOL YTMULyricsProviderTimesWords(id<YTMULyricsProvider> provider) {
    return [provider respondsToSelector:@selector(providesWordTimings)] && [provider providesWordTimings];
}

- (NSArray<id<YTMULyricsProvider>> *)orderedProviders {
    NSString *preferred = YTMULyricsSettingsString(@"lyricsPreferredSource", @"auto");
    NSDictionary *byName = self.providersByName;
    NSMutableArray<id<YTMULyricsProvider>> *ordered = [NSMutableArray array];
    // When the user pins a preferred source we put it first so the
    // pipeline asks it before everything else — but we still keep the
    // other providers as fallback. A pinned source that returns a
    // wrong-song match (e.g. NetEase confidently serving THE PALLET for
    // a Keoru video) is still wrong; the quality gate further down will
    // discard it and the rest of the chain (incl. Description) gets a
    // shot. "Preferred" means "preferred", not "exclusive".
    if (![preferred isEqualToString:@"auto"]) {
        id<YTMULyricsProvider> pinned = byName[preferred];
        if (pinned) [ordered addObject:pinned];
    }
    for (id<YTMULyricsProvider> provider in self.providers) {
        if (![ordered containsObject:provider]) [ordered addObject:provider];
    }
    return ordered;
}

// The sources that time words, in the order a tie between them goes:
// Unison (keyed by this very video), NetEase, BetterLyrics, then the rest
// (Musixmatch) in provider order.
- (NSArray<id<YTMULyricsProvider>> *)wordTimingProviders {
    NSDictionary *byName = self.providersByName;
    NSMutableArray<id<YTMULyricsProvider>> *sources = [NSMutableArray array];
    for (NSString *name in @[YTMULyricsSourceUnison, YTMULyricsSourceNetEase, YTMULyricsSourceBetterLyrics]) {
        id<YTMULyricsProvider> provider = byName[name];
        if (provider && YTMULyricsProviderTimesWords(provider)) [sources addObject:provider];
    }
    for (id<YTMULyricsProvider> provider in self.providers) {
        if (YTMULyricsProviderTimesWords(provider) && ![sources containsObject:provider]) [sources addObject:provider];
    }
    return sources;
}

- (void)setAvailability:(NSString *)availability forProvider:(id<YTMULyricsProvider>)provider notify:(BOOL)notify {
    NSString *source = [provider providerName];
    if (!source.length || !availability.length) return;
    NSMutableDictionary *status = [NSMutableDictionary dictionaryWithDictionary:self.sourceAvailability ?: @{}];
    if ([status[source] isEqualToString:availability]) return;
    status[source] = availability;
    self.sourceAvailability = status;
    if (notify) [self notify];
}

- (BOOL)isLyricsEnabled {
    return YTMULyricsSettingsBool(@"YTMUltimateIsEnabled", NO) &&
           (YTMULyricsSettingsBool(@"syncedLyricsEnabled", NO) || YTMULyricsSettingsBool(@"bilingualLyrics", NO));
}

- (void)settingsDidChange:(NSNotification *)notification {
    NSString *key = notification.userInfo[YTMULyricsSettingChangedKey] ?: @"";
    YTMULyricsLog(@"settings notification key=%@", key.length ? key : @"<unknown>");

    if ([key isEqualToString:@"lyricsTimingOffsetMs"]) {
        return;
    }
    // How the lyrics panel is arranged on a large screen changes nothing
    // about which lyrics are shown; the panel restyles itself.
    NSSet *panelLayoutKeys = [NSSet setWithObjects:
                              YTMULyricsWideLayoutKey,
                              YTMULyricsWideAlignmentKey,
                              YTMULyricsWideBackgroundKey,
                              YTMULyricsWideControlsKey,
                              YTMULyricsWideImmersiveKey,
                              YTMULyricsKeepScreenOnKey,
                              nil];
    if ([panelLayoutKeys containsObject:key]) {
        return;
    }

    // Showing or hiding the translation / romanization changes how the
    // lyrics on screen are dressed, not which lyrics they are: decorate the
    // current result instead of searching every provider again (which is
    // what made the translate button take a second or two).
    if (([key isEqualToString:@"lyricsTranslationEnabled"] || [key isEqualToString:@"lyricsRomanization"]) &&
        [self isLyricsEnabled] && [self canRedecorateCurrentResult]) {
        if ([key isEqualToString:@"lyricsTranslationEnabled"]) {
            [self applyTranslationToggle];
        } else {
            [self notify];
            [self fetchRomanizationIfNeededForInfo:self.lastSearchInfo generation:self.requestGeneration];
        }
        return;
    }

    NSSet *visualKeys = [NSSet setWithObjects:
                         @"lyricsLineEffect",
                         @"lyricsFontSize",
                         @"lyricsFontPointSize",
                         @"lyricsDefaultText",
                         @"lyricsConvertChinese",
                         @"lyricsShowTimeCodes",
                         @"lyricsFocusBlur",
                         @"translationDebugLogs",
                         nil];
    if ([visualKeys containsObject:key]) {
        [self notify];
        return;
    }

    if (![self isLyricsEnabled]) {
        [self clearCurrent];
        return;
    }

    if (self.lastSearchInfo.videoId.length || self.lastSearchInfo.title.length) {
        [self refreshWithInfo:self.lastSearchInfo];
    } else {
        [self notify];
    }
}

// The lyrics on screen are the finished answer for the song last asked
// about, so they can be re-dressed in place.
- (BOOL)canRedecorateCurrentResult {
    if (self.state != YTMULyricsFetchStateDone || !self.currentResult.hasText) return NO;
    // The translation and romanization completions check the video id, so
    // a title-only lookup takes the full refresh as before.
    NSString *videoId = self.lastSearchInfo.videoId;
    return videoId.length > 0 && [videoId isEqualToString:self.activeVideoId ?: @""];
}

- (NSString *)translationStashKey {
    return [NSString stringWithFormat:@"%@|%@|%lu",
            self.activeVideoId ?: @"",
            self.currentResult.sourceName ?: @"",
            (unsigned long)self.currentResult.lineTexts.count];
}

- (void)applyTranslationToggle {
    if (![self translationEnabled]) {
        if (self.translatedLines.count) {
            self.stashedTranslatedLines = self.translatedLines;
            self.stashedTranslationAttribution = self.translationAttribution;
            self.stashedTranslationKey = [self translationStashKey];
        }
        self.translatedLines = @[];
        self.translationAttribution = @"";
        YTMULyricsLog(@"translation hidden in place videoId=%@", self.activeVideoId);
        [self notify];
        return;
    }
    if (self.stashedTranslatedLines.count && [self.stashedTranslationKey isEqualToString:[self translationStashKey]]) {
        self.translatedLines = self.stashedTranslatedLines;
        self.translationAttribution = self.stashedTranslationAttribution ?: @"";
        YTMULyricsLog(@"translation shown again from memory videoId=%@ lines=%lu", self.activeVideoId, (unsigned long)self.translatedLines.count);
        [self notify];
        return;
    }
    [self fetchTranslationForInfo:self.lastSearchInfo generation:self.requestGeneration];
}

- (void)setStateAndNotify:(YTMULyricsFetchState)state {
    self.state = state;
    [self notify];
}

- (void)clearCurrent {
    self.requestGeneration++;
    self.state = YTMULyricsFetchStateIdle;
    self.activeVideoId = @"";
    self.currentResult = nil;
    self.translatedLines = @[];
    self.translationAttribution = @"";
    self.lastErrorMessage = @"";
    self.sourceAvailability = @{};
    [self notify];
}

- (void)clearRomanizationCache {
    [[YTMURomanizationService sharedService] clearMemoryCache];
}

- (void)forgetCurrentSongWithCompletion:(void (^)(NSUInteger, BOOL))completion {
    YTMULyricsSearchInfo *info = [self.lastSearchInfo copy];
    NSString *videoId = info.videoId.length ? info.videoId : (self.activeVideoId ?: @"");
    if (!videoId.length) {
        if (completion) completion(0, NO);
        return;
    }
    // Every source's key for the song as it plays now (raw and as played),
    // so entries stored before the lyrics cache kept a per-video index go
    // too; the index covers the names a re-pass searched with.
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    YTMULyricsSearchInfo *asPlayed = info ? YTMULMInfoAsPlayed(info) : nil;
    for (id<YTMULyricsProvider> provider in self.providers) {
        if (info) [keys addObject:[YTMULyricsCache cacheKeyForInfo:info source:[provider providerName]]];
        if (asPlayed && asPlayed != info) [keys addObject:[YTMULyricsCache cacheKeyForInfo:asPlayed source:[provider providerName]]];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger removed = [[YTMULyricsCache sharedCache] removeEntriesForVideoId:videoId keys:keys];
        removed += [[YTMUTranslationCache sharedCache] removeEntriesForVideoId:videoId];
        if ([[YTMULyricsTitleNormalizer sharedNormalizer] removeCacheForVideoId:videoId]) removed++;
        if ([[YTMULyricsDescriptionExtractor sharedExtractor] removeCacheForVideoId:videoId]) removed++;
        if ([[YTMUInnerTubeDescriptionFetcher sharedFetcher] removeCacheForVideoId:videoId]) removed++;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.localizedRepassVideoIds removeObject:videoId];
            [self.networkRetriedVideoIds removeObject:videoId];
            [[YTMURomanizationService sharedService] clearMemoryCache];
            YTMULyricsLog(@"forgot song videoId=%@ entries=%lu — looking it up again", videoId, (unsigned long)removed);
            // Same video: a refresh would keep the old lyrics on screen while
            // it looks; clear them so what shows is the new answer.
            if (info && [videoId isEqualToString:self.activeVideoId ?: @""]) {
                [self clearCurrent];
                [self refreshWithInfo:info];
            }
            if (completion) completion(removed, YES);
        });
    });
}

- (NSArray<NSString *> *)displayLineTexts {
    return [self.currentResult lineTexts] ?: @[];
}

- (BOOL)isChineseTarget {
    NSString *target = [YTMUPromptBuilder effectiveTargetCode:YTMULyricsSettingsString(@"translationTargetLang", @"auto")];
    return [target.lowercaseString hasPrefix:@"zh"];
}

- (NSString *)normalizedLanguageFamily:(NSString *)language {
    NSString *normalized = [[language ?: @"" lowercaseString] stringByReplacingOccurrencesOfString:@"_" withString:@"-"];
    if (!normalized.length) return @"";
    NSString *primary = [normalized componentsSeparatedByString:@"-"].firstObject ?: normalized;
    if ([primary isEqualToString:@"cmn"] || [primary isEqualToString:@"yue"] || [primary isEqualToString:@"zh"]) return @"zh";
    if ([primary isEqualToString:@"nb"] || [primary isEqualToString:@"nn"]) return @"no";
    if ([primary isEqualToString:@"tl"]) return @"fil";
    return primary;
}

- (NSDictionary<NSString *, id> *)detectLyricsLanguageForLines:(NSArray<NSString *> *)lines {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *line in lines ?: @[]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) [parts addObject:trimmed];
    }

    NSString *text = [parts componentsJoinedByString:@"\n"];
    if (text.length < 24) return nil;

    NLLanguageRecognizer *recognizer = [[NLLanguageRecognizer alloc] init];
    [recognizer processString:text];
    NSDictionary<NLLanguage, NSNumber *> *hypotheses = [recognizer languageHypothesesWithMaximum:1];
    NLLanguage bestLanguage = recognizer.dominantLanguage;
    NSNumber *accuracy = bestLanguage.length ? hypotheses[bestLanguage] : nil;
    if (!bestLanguage.length || [bestLanguage isEqualToString:NLLanguageUndetermined]) {
        bestLanguage = hypotheses.allKeys.firstObject;
        accuracy = bestLanguage.length ? hypotheses[bestLanguage] : nil;
    }
    if (!bestLanguage.length || [bestLanguage isEqualToString:NLLanguageUndetermined]) return nil;
    if (accuracy.doubleValue < 0.55) return nil;

    return @{@"language": bestLanguage, @"accuracy": accuracy};
}

- (NSDictionary<NSString *, id> *)sourceLanguageMatchesTargetForLines:(NSArray<NSString *> *)lines targetLanguage:(NSString *)targetLanguage {
    NSDictionary<NSString *, id> *detected = [self detectLyricsLanguageForLines:lines];
    if (!detected) return nil;

    NSString *sourceFamily = [self normalizedLanguageFamily:detected[@"language"]];
    NSString *targetFamily = [self normalizedLanguageFamily:targetLanguage];
    if (!sourceFamily.length || !targetFamily.length || ![sourceFamily isEqualToString:targetFamily]) return nil;

    return detected;
}

- (BOOL)translationEnabled {
    return YTMULyricsSettingsBool(@"lyricsTranslationEnabled", YTMULyricsSettingsBool(@"bilingualLyrics", NO));
}

- (void)applyRomanizedLines:(NSArray<NSString *> *)romanized
                 generation:(NSUInteger)generation
                       info:(YTMULyricsSearchInfo *)info
                   cacheKey:(NSString *)cacheKey
            requestedSource:(NSString *)requestedSource
         requestedLineCount:(NSUInteger)requestedLineCount
                       keep:(BOOL)keep {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
        YTMULyricsResult *current = [self.currentResult copy];
        if (!current) return;   // nothing to decorate (and never write nil back)
        NSArray<NSString *> *sourceLines = [current lineTexts] ?: @[];
        // The romanized array is indexed by the line order of the result the
        // batch was started for. The generation only ticks on song change,
        // but within one song the AI normalize re-pass can swap the source
        // (Description → NetEase, with a different line count). Applying the
        // old batch onto the new lines would render misaligned romanization
        // and persist it under the new source's cache key — the same drift
        // the translation path already guards against.
        if (![current.sourceName ?: @"" isEqualToString:requestedSource ?: @""] || sourceLines.count != requestedLineCount) {
            YTMULyricsLog(@"romanization discarded: source changed during request videoId=%@ requested=%@/%lu current=%@/%lu",
                          info.videoId,
                          requestedSource,
                          (unsigned long)requestedLineCount,
                          current.sourceName,
                          (unsigned long)sourceLines.count);
            return;
        }
        NSString *sourceLanguage = [[YTMURomanizationService sharedService] sourceLanguageForLines:current.lineTexts];

        // Render whatever we got — DON'T gate on every line being filled.
        // Google's per-segment transliteration endpoint occasionally
        // returns empty for an individual line (rate-limit, weird kanji,
        // empty/punctuation-only line, etc.) and the old behavior was to
        // wipe ALL lines if even one came back blank, which is why users
        // saw zero romanization on long lyrics. Now: hit lines render,
        // miss lines stay empty, the user sees the partial result.
        NSUInteger filled = 0;
        NSUInteger needed = 0;
        NSMutableArray<NSString *> *lineTexts = [NSMutableArray arrayWithCapacity:sourceLines.count];
        for (NSUInteger idx = 0; idx < sourceLines.count; idx++) {
            NSString *text = [sourceLines[idx] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            BOOL needsRomanization = [YTMULyricsTextProcessor needsRomanizationForText:text preferredLanguage:sourceLanguage];
            NSString *value = idx < romanized.count ? romanized[idx] : @"";
            value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length ? value : @"";
            if (needsRomanization) {
                needed++;
                if (value.length) filled++;
            }
            [lineTexts addObject:value];
        }
        current.romanizedLineTexts = lineTexts;

        NSMutableArray<YTMULyricLine *> *lines = [NSMutableArray arrayWithCapacity:current.lines.count];
        for (NSUInteger idx = 0; idx < current.lines.count; idx++) {
            YTMULyricLine *line = [current.lines[idx] copy];
            NSString *value = idx < romanized.count ? romanized[idx] : @"";
            value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length ? value : @"";
            line.romanizedText = value;
            [lines addObject:line];
        }
        current.lines = lines;
        self.currentResult = current;

        // Cache the partial result too — re-running 28 HTTP roundtrips
        // every replay just to recover the same partial set is what made
        // the old "complete=NO ⇒ delete cache" behavior so painful.
        // Empty arrays still don't get cached (nothing to remember), and
        // neither do lines the system read while Google refused: the next
        // play asks Google again.
        BOOL anyFilled = filled > 0;
        if (keep) [[YTMURomanizationService sharedService] storeLines:anyFilled ? lineTexts : nil forKey:cacheKey];
        if (keep && current.sourceName.length && anyFilled) {
            NSString *lyricsCacheKey = [YTMULyricsCache cacheKeyForInfo:info source:current.sourceName];
            [[YTMULyricsCache sharedCache] storeResult:current forKey:lyricsCacheKey];
        }
        YTMULyricsLog(@"%@ romanization applied videoId=%@ filled=%lu/%lu lines=%lu",
                      keep ? @"google" : @"system",
                      info.videoId,
                      (unsigned long)filled,
                      (unsigned long)needed,
                      (unsigned long)romanized.count);
        [self notify];
    });
}

- (void)fetchRomanizationIfNeededForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation {
    if (!YTMULyricsSettingsBool(@"lyricsRomanization", YES)) return;
    YTMULyricsResult *result = self.currentResult;
    NSArray<NSString *> *source = [result lineTexts] ?: @[];
    if (!source.count) return;

    YTMURomanizationService *service = [YTMURomanizationService sharedService];
    NSString *sourceLanguage = [service sourceLanguageForLines:source];
    NSArray<NSDictionary *> *items = [service romanizableItemsForLines:source existing:result.romanizedLineTexts sourceLanguage:sourceLanguage];
    if (!items.count) return;

    NSString *cacheKey = [service cacheKeyForVideoId:info.videoId source:result.sourceName lines:source];
    NSString *requestedSource = result.sourceName ?: @"";
    NSUInteger requestedLineCount = source.count;
    NSArray<NSString *> *cached = [service cachedLinesForKey:cacheKey];
    if (cached.count == source.count) {
        [self applyRomanizedLines:cached generation:generation info:info cacheKey:cacheKey
                  requestedSource:requestedSource requestedLineCount:requestedLineCount keep:YES];
        return;
    }

    NSMutableArray<NSString *> *romanized = [NSMutableArray arrayWithCapacity:source.count];
    for (NSUInteger idx = 0; idx < source.count; idx++) {
        NSString *existing = idx < result.romanizedLineTexts.count ? result.romanizedLineTexts[idx] : @"";
        [romanized addObject:existing ?: @""];
    }

    // Stop issuing requests once the song has changed; applyRomanizedLines'
    // generation check then drops whatever partial result comes back.
    __weak typeof(self) weakSelf = self;
    // One request per line; 160 covers even very long songs in one batch
    // (the old 80 left the tail of long lyrics un-romanized for a session).
    NSUInteger limit = MIN(items.count, (NSUInteger)160);
    [service romanizeItems:items limit:limit sourceLanguage:sourceLanguage into:romanized
            shouldContinue:^BOOL{ typeof(self) strongSelf = weakSelf; return strongSelf != nil && generation == strongSelf.requestGeneration; }
                completion:^(NSArray<NSString *> *values, NSIndexSet *systemRead) {
        [self applyRomanizedLines:values generation:generation info:info cacheKey:cacheKey
                  requestedSource:requestedSource requestedLineCount:requestedLineCount keep:systemRead.count == 0];
    }];
}

- (void)applyOfficialTranslationIfAvailableForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation {
    if (![self translationEnabled] || ![self isChineseTarget]) return;
    NSArray *source = [self.currentResult lineTexts];
    NSArray *official = self.currentResult.officialTranslatedLines ?: @[];
    if (!official.count || !source.count) return;

    NSMutableArray *aligned = [NSMutableArray arrayWithCapacity:source.count];
    if (official.count == source.count) {
        [aligned addObjectsFromArray:official];
    } else {
        NSArray *nonEmpty = [official filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *line, NSDictionary *bindings) {
            return [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
        }]];
        NSMutableArray<NSNumber *> *sourceNonEmptyIndexes = [NSMutableArray array];
        [source enumerateObjectsUsingBlock:^(NSString *line, NSUInteger idx, BOOL *stop) {
            if ([line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0) {
                [sourceNonEmptyIndexes addObject:@(idx)];
            }
        }];
        if (nonEmpty.count == sourceNonEmptyIndexes.count) {
            for (NSUInteger i = 0; i < source.count; i++) [aligned addObject:@""];
            [sourceNonEmptyIndexes enumerateObjectsUsingBlock:^(NSNumber *idx, NSUInteger i, BOOL *stop) {
                aligned[idx.unsignedIntegerValue] = nonEmpty[i];
            }];
        }
    }
    if (aligned.count != source.count) return;

    self.translatedLines = aligned;
    self.translationAttribution = [NSString stringWithFormat:@"%@ official", self.currentResult.officialTranslationProvider.length ? self.currentResult.officialTranslationProvider : self.currentResult.sourceName];
    YTMULyricsLog(@"official translation applied videoId=%@ source=%@ lines=%lu",
                  info.videoId,
                  self.currentResult.sourceName,
                  (unsigned long)aligned.count);
    [self notify];
}

- (void)fetchTranslationForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation {
    if (![self translationEnabled]) {
        self.translatedLines = @[];
        self.translationAttribution = @"";
        [self notify];
        return;
    }

    NSArray *sourceLines = [self displayLineTexts];
    if (!sourceLines.count) return;

    NSString *targetLanguage = [YTMUPromptBuilder effectiveTargetCode:YTMULyricsSettingsString(@"translationTargetLang", @"auto")];
    NSDictionary<NSString *, id> *sameLanguage = [self sourceLanguageMatchesTargetForLines:sourceLines targetLanguage:targetLanguage];
    if (sameLanguage) {
        self.translatedLines = @[];
        self.translationAttribution = @"";
        YTMULyricsLog(@"translation skipped: source language matches target videoId=%@ source=%@ detected=%@ accuracy=%.2f target=%@",
                      info.videoId,
                      self.currentResult.sourceName,
                      sameLanguage[@"language"],
                      [sameLanguage[@"accuracy"] doubleValue],
                      targetLanguage);
        [self notify];
        return;
    }

    [self applyOfficialTranslationIfAvailableForInfo:info generation:generation];
    if (self.translatedLines.count == sourceLines.count && self.translatedLines.count) return;

    NSString *title = self.currentResult.title.length ? self.currentResult.title : info.title;
    NSString *artist = self.currentResult.artists.count ? [self.currentResult.artists componentsJoinedByString:@", "] : info.artist;
    // Snapshot what the translation request was issued FOR. The
    // generation counter only ticks on song-change refreshWithInfo:
    // calls, but within a single song the source can still flip out
    // from under us — e.g. Description fallback (lines=46) → AI
    // normalize re-pass discovers NetEase (lines=42). If the slow AI
    // translation we kicked off for the Description rows lands AFTER
    // the NetEase source took over, the old completion would overwrite
    // NetEase's official tlyric and we'd render 42 lyric rows against
    // 46 translation rows misaligned. The completion bails when either
    // sourceName or line count has drifted.
    NSString *requestedForSource = self.currentResult.sourceName ?: @"";
    NSUInteger requestedLineCount = sourceLines.count;
    YTMULyricsLog(@"translation requested for lyrics source=%@ videoId=%@ lines=%lu",
                  self.currentResult.sourceName,
                  info.videoId,
                  (unsigned long)sourceLines.count);
    [[YTMUTranslator sharedTranslator] translateLines:sourceLines
                                              videoId:info.videoId
                                                title:title
                                               artist:artist
                                           completion:^(NSArray<NSString *> *translatedLines, NSError *error) {
        if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
        NSString *currentSource = self.currentResult.sourceName ?: @"";
        NSUInteger currentLineCount = self.currentResult.lineTexts.count;
        if (![currentSource isEqualToString:requestedForSource] || currentLineCount != requestedLineCount) {
            YTMULyricsLog(@"translation discarded: source changed during request videoId=%@ requested=%@/%lu current=%@/%lu",
                          info.videoId,
                          requestedForSource,
                          (unsigned long)requestedLineCount,
                          currentSource,
                          (unsigned long)currentLineCount);
            return;
        }
        if (error || translatedLines.count != sourceLines.count) {
            YTMULyricsLog(@"translation failed for lyrics source=%@ videoId=%@ error=%@ returned=%lu expected=%lu",
                          self.currentResult.sourceName,
                          info.videoId,
                          error.localizedDescription ?: @"<line-count>",
                          (unsigned long)translatedLines.count,
                          (unsigned long)sourceLines.count);
            return;
        }
        self.translatedLines = translatedLines;
        self.translationAttribution = [self translationProviderDisplayName];
        [self notify];
    }];
}

- (void)finishWithResult:(YTMULyricsResult *)result info:(YTMULyricsSearchInfo *)info provider:(id<YTMULyricsProvider>)provider generation:(NSUInteger)generation {
    if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
    [self setAvailability:@"hit" forProvider:provider notify:NO];
    if (YTMULMResultTimingMisfits(result, info)) {
        YTMULyricsLog(@"lyrics timed for another version videoId=%@ source=%@ title=%@ length=%.0fs video=%@ %.0fs — shown unsynced",
                      info.videoId, result.sourceName, result.title, result.duration, YTMULMInfoAsPlayed(info).title, info.duration);
        result = [result unsyncedCopy];
    }
    self.currentResult = result;
    self.translatedLines = @[];
    self.translationAttribution = @"";
    self.lastErrorMessage = @"";
    self.state = YTMULyricsFetchStateDone;
    [self borrowWordTimingsForInfo:info generation:generation notify:NO];
    YTMULyricsLog(@"lyrics ready videoId=%@ source=%@ title=%@ synced=%d lines=%lu",
                  info.videoId,
                  result.sourceName,
                  result.title,
                  result.isSynced,
                  (unsigned long)result.lineTexts.count);
    [self notify];
    [self fetchRomanizationIfNeededForInfo:info generation:generation];
    [self fetchTranslationForInfo:info generation:generation];
    [self scheduleProbeOfRemainingProvidersForInfo:info generation:generation];
}

// The availability probes only feed the source picker's status chips, yet
// they cost up to five provider searches per song. Waiting a moment before
// firing them means a song the user skips straight past never pays for
// them; the generation check drops the probe when the song has changed.
- (void)scheduleProbeOfRemainingProviders:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation afterDelay:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf probeRemainingProvidersForInfo:info generation:generation];
    });
}

- (void)scheduleProbeOfRemainingProvidersForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation {
    [self scheduleProbeOfRemainingProviders:info generation:generation afterDelay:self.probeDelaySeconds];
}

- (void)noteProvider:(id<YTMULyricsProvider>)provider succeeded:(BOOL)succeeded message:(NSString *)message {
    NSString *name = [provider providerName] ?: @"?";
    NSMutableDictionary *entry = self.providerHealth[name] ?: [NSMutableDictionary dictionary];
    NSNumber *now = @([NSDate timeIntervalSinceReferenceDate]);
    if (succeeded) {
        entry[@"lastSuccess"] = now;
    } else {
        entry[@"lastError"] = now;
        entry[@"lastErrorMessage"] = message ?: @"";
    }
    self.providerHealth[name] = entry;
}

static NSString *YTMULyricsAgeString(NSNumber *stamp) {
    if (!stamp) return @"never";
    NSTimeInterval age = [NSDate timeIntervalSinceReferenceDate] - stamp.doubleValue;
    if (age < 90) return [NSString stringWithFormat:@"%.0fs ago", age];
    if (age < 5400) return [NSString stringWithFormat:@"%.0fm ago", age / 60];
    if (age < 172800) return [NSString stringWithFormat:@"%.0fh ago", age / 3600];
    return [NSString stringWithFormat:@"%.0fd ago", age / 86400];
}

- (NSString *)providerHealthSummary {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id<YTMULyricsProvider> provider in self.providers) {
        NSDictionary *entry = self.providerHealth[[provider providerName] ?: @"?"];
        NSString *errorText = entry[@"lastError"]
            ? [NSString stringWithFormat:@"%@ (%@)", YTMULyricsAgeString(entry[@"lastError"]), entry[@"lastErrorMessage"] ?: @""]
            : @"-";
        [parts addObject:[NSString stringWithFormat:@"%@: ok=%@ err=%@", [provider providerName], YTMULyricsAgeString(entry[@"lastSuccess"]), errorText]];
    }
    return [parts componentsJoinedByString:@" | "];
}

- (void)probeRemainingProvidersForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation {
    if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
    // Fire every unsettled provider in parallel so a slow one (LRCLib's
    // multi-query fallback path can take 30s+ on a poor connection)
    // doesn't block the others' status indicators. Each provider's
    // completion is independent — they only update sourceAvailability
    // for themselves and notify, so racing is safe.
    for (id<YTMULyricsProvider> provider in self.providers) {
        [self probeSingleProvider:provider info:info generation:generation];
    }
}

- (void)probeSingleProvider:(id<YTMULyricsProvider>)provider
                       info:(YTMULyricsSearchInfo *)info
                 generation:(NSUInteger)generation {
    if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;

    NSString *status = self.sourceAvailability[[provider providerName]];
    if ([status isEqualToString:@"hit"] || [status isEqualToString:@"miss"]) return;

    NSString *cacheKey = [YTMULyricsCache cacheKeyForInfo:info source:[provider providerName]];
    YTMULyricsResult *cached = [[YTMULyricsCache sharedCache] resultForKey:cacheKey];
    if (cached.hasText) {
        [self setAvailability:@"hit" forProvider:provider notify:YES];
        return;
    }

    [self setAvailability:@"checking" forProvider:provider notify:YES];
    YTMULyricsLog(@"lyrics availability probe videoId=%@ source=%@", info.videoId, [provider providerName]);
    [provider searchWithInfo:info completion:^(YTMULyricsResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
            if (result.hasText) {
                [[YTMULyricsCache sharedCache] storeResult:result forKey:cacheKey];
                [self setAvailability:@"hit" forProvider:provider notify:YES];
                if (result.hasWordTimings) [self borrowWordTimingsForInfo:info generation:generation notify:YES];
            } else {
                [self setAvailability:@"miss" forProvider:provider notify:YES];
            }
        });
    }];
}



// True if the matched track's title and artist look reasonably close to
// what the caller searched for. Provider-reported `inexact` is unreliable
// — NetEase returns inexact=NO for any track sharing a title even if the
// artist is completely different (THE PALLET / ペーパーランプ returned
// for a Keoru search). We do our own check based on string similarity so
// the same logic applies whether the provider claims exact or inexact.
//
// Note on the duration escape hatch: a previous iteration accepted
// artist-mismatched results when title sim was high and duration was
// within ~5s. That assumption was wrong — Japanese vocaloid cover
// culture means a same-title-same-length cover by a different artist
// is often genuinely a different track with completely different lyrics
// (e.g. 黒川's cover of ito noco's 「以下、n番停留所から…」). Better
// to reject and let the AI normalize re-pass try again than show
// confidently-wrong lyrics.
- (void)setProviders:(NSArray<id<YTMULyricsProvider>> *)providers {
    _providers = [providers copy];
    [self registerVideoKeyedSources];
}

- (void)registerVideoKeyedSources {
    for (id<YTMULyricsProvider> provider in _providers) {
        if ([provider respondsToSelector:@selector(answersByVideoId)] && [provider answersByVideoId]) {
            [YTMULyricsCache registerVideoKeyedSource:[provider providerName]];
        }
    }
}

static CGFloat YTMULMBestArtistSimilarity(NSArray<NSString *> *artists, NSString *expected);

// How alike a result's artist must be to the player's (or the AI's) to count
// as the same one. Results taken at 0.3–0.6 were other
// artists' songs of the same title. A spelling variant still clears it, and
// other scripts are compared by reading.
static const CGFloat YTMULMMinArtistSimilarity = 0.6;

// The result's artists plus the other names its source knows them by.
static NSArray<NSString *> *YTMULMResultArtistNames(YTMULyricsResult *result) {
    if (!result.artistAliases.count) return result.artists ?: @[];
    return [(result.artists ?: @[]) arrayByAddingObjectsFromArray:result.artistAliases];
}

// The video itself credits one of the result's artists: in its title
// ("揺れる、n番線の灯。／ あかるいラジオ工房" on a channel named
// "fuyunoeru"), its album or its description ("ルーフトップ / lilackiriha
// Ver." for NetEase's "Lilac Kiriha"). Uploaders, labels and cover
// singers name the song's artist there far more often than in the channel
// name the player reports as the artist. Names too short to be telling
// ("M", "ZE") don't count.
// The info with the player's own title and artist, for a re-pass that
// searches with other names (`playerTitle` / `playerArtist`); the info itself
// otherwise.
static YTMULyricsSearchInfo *YTMULMInfoAsPlayed(YTMULyricsSearchInfo *info) {
    if (!info.playerTitle.length && !info.playerArtist.length) return info;
    YTMULyricsSearchInfo *asPlayed = [info copy];
    if (info.playerTitle.length) asPlayed.title = info.playerTitle;
    if (info.playerArtist.length) asPlayed.artist = info.playerArtist;
    asPlayed.playerTitle = @"";
    asPlayed.playerArtist = @"";
    return asPlayed;
}

static BOOL YTMULMResultArtistCreditedByVideo(YTMULyricsResult *result, YTMULyricsSearchInfo *info) {
    NSMutableArray<NSString *> *haystacks = [NSMutableArray array];
    for (NSString *field in @[info.title ?: @"", info.alternativeTitle ?: @"", info.album ?: @"", info.shortDescription ?: @""]) {
        NSString *compact = YTMULyricsCompactString(field);
        if (compact.length) [haystacks addObject:compact];
    }
    if (!haystacks.count) return NO;
    for (NSString *artist in YTMULMResultArtistNames(result)) {
        if (![artist isKindOfClass:[NSString class]]) continue;
        NSString *needle = YTMULyricsCompactString(artist);
        BOOL latinOnly = [needle canBeConvertedToEncoding:NSASCIIStringEncoding];
        if (needle.length < (latinOnly ? 4 : 2)) continue;
        for (NSString *haystack in haystacks) {
            if ([haystack rangeOfString:needle].location != NSNotFound) return YES;
        }
    }
    return NO;
}

// How well the result's artists match `expected`: 1 when the video credits
// one of them, otherwise the best name or alias similarity.
static CGFloat YTMULMResultArtistMatch(YTMULyricsResult *result, NSString *expected, YTMULyricsSearchInfo *info) {
    if (YTMULMResultArtistCreditedByVideo(result, info)) return 1.0;
    return YTMULMBestArtistSimilarity(YTMULMResultArtistNames(result), expected);
}

// A version without the singing is only the song searched for when the
// search asked for one.
static BOOL YTMULMResultIsUnwantedInstrumental(YTMULyricsResult *result, NSArray<NSString *> *titles) {
    if (!YTMULyricsTitleIsInstrumentalVersion(result.title)) return NO;
    for (NSString *title in titles) {
        if (YTMULyricsTitleIsInstrumentalVersion(title)) return NO;
    }
    return YES;
}

// Another version of the song (a remix, a cover, a live take) where the song
// itself was searched for: the words, sung to other timings. Lyrics found by
// the video's id are this video's own, whatever their title names.
static BOOL YTMULMResultIsUnaskedVersion(YTMULyricsResult *result, YTMULyricsSearchInfo *info) {
    if (result.matchedByVideoId) return NO;
    YTMULyricsSearchInfo *asPlayed = YTMULMInfoAsPlayed(info);
    return YTMULyricsTitleIsUnaskedVersion(result.title, @[info.title ?: @"", info.alternativeTitle ?: @"", asPlayed.title ?: @""]);
}

// Synced lyrics timed for another version than the one playing: the video
// names a version and the lyrics' own track does not, or the other way round,
// and the two lengths are more than 10 s apart. The lines would light up at
// the wrong moments (LRCLIB's studio "線描の詩", 307 s, for the 369 s "Live
// Version"; "梅の子", 242 s, for a 203 s remix), so such lyrics are shown
// unsynced. LRCLIB, NetEase and Musixmatch report their own track's length;
// the other sources answer for the video itself and never misfit.
static const NSTimeInterval YTMULMMaxVersionLengthGap = 10;

static BOOL YTMULMResultTimingMisfits(YTMULyricsResult *result, YTMULyricsSearchInfo *info) {
    if (!result.isSynced || result.matchedByVideoId) return NO;
    if (!(result.duration > 0) || !(info.duration > 0)) return NO;
    if (fabs(result.duration - info.duration) <= YTMULMMaxVersionLengthGap) return NO;
    YTMULyricsSearchInfo *asPlayed = YTMULMInfoAsPlayed(info);
    BOOL videoNamesVersion = NO;
    for (NSString *title in @[info.title ?: @"", info.alternativeTitle ?: @"", asPlayed.title ?: @""]) {
        if (YTMULyricsTitleNamesVersion(title)) videoNamesVersion = YES;
    }
    return videoNamesVersion != YTMULyricsTitleNamesVersion(result.title);
}

// A title without the bracketed parts that only name it another way:
// "冬が始まる (Start of the Winter)" and "影法師みたい (feat. 歌愛ユキ)" are
// "冬が始まる" and "影法師みたい". A bracket naming a version ("(Morrow Remix)",
// "(cover)", "(Live)") stays: another version is sung to other timings.
static NSString *YTMULMBareTitle(NSString *title) {
    NSString *source = title ?: @"";
    NSRegularExpression *brackets = YTMULyricsCachedRegex(@"\\s*[\\(（\\[［【〔]([^\\)）\\]］】〕]*)[\\)）\\]］】〕]", 0);
    NSMutableString *bare = [source mutableCopy];
    for (NSTextCheckingResult *match in [[brackets matchesInString:source options:0 range:NSMakeRange(0, source.length)] reverseObjectEnumerator]) {
        NSString *inner = [source substringWithRange:[match rangeAtIndex:1]];
        if (YTMULyricsTitleMentionsVersion(inner)) continue;
        [bare replaceCharactersInRange:match.range withString:@""];
    }
    NSString *compact = YTMULyricsCompactString(bare);
    return compact.length ? compact : YTMULyricsCompactString(source);
}

// The result's title is the searched one with more words run on, outside any
// bracket and with no separator between: Nubeo's "Dusk" is not "Dusk on us",
// though containment alone takes it. Run-on words that name a version
// ("Spiral remake") or one of the artists ("TOKAMERIC Forward") leave it the
// same song; a separator ("Pixelbrook - Hana") is a credit, not a new title.
// Words in front count as well as words after: Varnelle's "Silent Tower and
// Pale Gray Rain Pt. 1" is not velisa's "Gray rain".
static BOOL YTMULMTitleRunsOn(NSString *resultTitle, NSString *title, NSArray<NSString *> *artists) {
    NSString *(^words)(NSString *) = ^NSString *(NSString *value) {
        NSString *bare = [YTMULyricsCachedRegex(@"[\\(（\\[［【〔][^\\)）\\]］】〕]*[\\)）\\]］】〕]", 0)
                          stringByReplacingMatchesInString:value ?: @"" options:0 range:NSMakeRange(0, value.length) withTemplate:@" "];
        bare = [YTMULyricsCachedRegex(@"\\s(?:feat\\.?|ft\\.?|featuring)\\s.*$", NSRegularExpressionCaseInsensitive)
                stringByReplacingMatchesInString:bare options:0 range:NSMakeRange(0, bare.length) withTemplate:@""];
        bare = [YTMULyricsCachedRegex(@"\\s+", 0) stringByReplacingMatchesInString:bare options:0 range:NSMakeRange(0, bare.length) withTemplate:@" "];
        return [bare stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    };
    NSString *longer = words(resultTitle), *shorter = words(title);
    if (!shorter.length || longer.length <= shorter.length) return NO;
    // The searched title as whole words of the result's: the words before it
    // and the words after it are what the result runs on with.
    NSString *padded = [NSString stringWithFormat:@" %@ ", longer];
    NSRange at = [padded rangeOfString:[NSString stringWithFormat:@" %@ ", shorter]];
    if (at.location == NSNotFound) return NO;
    NSCharacterSet *spaces = [NSCharacterSet whitespaceCharacterSet];
    NSString *before = [[padded substringToIndex:at.location] stringByTrimmingCharactersInSet:spaces];
    NSString *after = [[padded substringFromIndex:NSMaxRange(at)] stringByTrimmingCharactersInSet:spaces];
    BOOL (^runsOnWith)(NSString *) = ^BOOL(NSString *extra) {
        if (!extra.length || !YTMULyricsRegexMatches(extra, @"^[\\p{L}\\p{N}'’ ]+$", 0)) return NO;
        if (YTMULyricsRegexMatches(extra, @"remix|remake|\\bver\\b|version|\\blive\\b|acoustic|cover|slowed|sped|nightcore|\\bedit\\b|arrange|\\binst\\b|instrumental|karaoke|\\bshort\\b|extended", NSRegularExpressionCaseInsensitive)) return NO;
        NSString *compactExtra = YTMULyricsCompactString(extra);
        for (NSString *artist in artists) {
            if ([artist isKindOfClass:[NSString class]] && [YTMULyricsCompactString(artist) isEqualToString:compactExtra]) return NO;
        }
        return YES;
    };
    return runsOnWith(before) || runsOnWith(after);
}

// Another source's lyrics, already taken as this video's song, have the
// same title and an artist this result has: then this result is that song
// too. Genius files 冬が始まる under "モモツカゼ (Momotsukaze)", which the
// channel "Momotsukaze" matches, while NetEase and LRCLIB file the same
// song under "モモツカゼ" alone and were turned away for it.
static BOOL YTMULMResultConfirmedBy(YTMULyricsResult *candidate, YTMULyricsResult *confirmed) {
    if (!candidate.hasText || !confirmed.hasText || candidate == confirmed) return NO;
    if (!candidate.title.length || !confirmed.title.length) return NO;
    if (YTMULyricsTitleIsInstrumentalVersion(candidate.title) != YTMULyricsTitleIsInstrumentalVersion(confirmed.title)) return NO;
    NSString *candidateTitle = YTMULMBareTitle(candidate.title);
    NSString *confirmedTitle = YTMULMBareTitle(confirmed.title);
    if (!candidateTitle.length || !confirmedTitle.length) return NO;
    if (![candidateTitle isEqualToString:confirmedTitle] && YTMULyricsSimilarity(candidateTitle, confirmedTitle) < 0.85) return NO;
    NSMutableArray<NSString *> *confirmedNames = [NSMutableArray array];
    for (NSString *name in YTMULMResultArtistNames(confirmed)) {
        NSString *compact = [name isKindOfClass:[NSString class]] ? YTMULyricsCompactString(name) : @"";
        if (compact.length) [confirmedNames addObject:compact];
    }
    for (NSString *artist in YTMULMResultArtistNames(candidate)) {
        if (![artist isKindOfClass:[NSString class]]) continue;
        NSString *needle = YTMULyricsCompactString(artist);
        BOOL latinOnly = [needle canBeConvertedToEncoding:NSASCIIStringEncoding];
        if (needle.length < (latinOnly ? 4 : 2)) continue;
        for (NSString *name in confirmedNames) {
            if ([name rangeOfString:needle].location != NSNotFound) return YES;
        }
    }
    return NO;
}

- (BOOL)result:(YTMULyricsResult *)result similarToInfo:(YTMULyricsSearchInfo *)info {
    if (!result.hasText) return NO;
    // Looked up by this video's id: it is this video's song, whatever a
    // later, better title says.
    if (result.matchedByVideoId) return YES;
    // Build the candidate (title, artist) pairs to test against. Start
    // with the raw info, then fold in any normalize-cache candidates
    // for this videoId. On second-or-later replays of a song where the
    // player's channel-name artist (e.g. "Aki") doesn't match the
    // actual track artist (e.g. "秋央"), a NetEase cache hit looks
    // like a wrong-song match by raw info alone — and we re-discover
    // the same NetEase hit via normalize re-pass anyway, paying the
    // full LRCLib-timeout penalty in between. Including normalized
    // candidates here short-circuits that round trip.
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableArray<NSString *> *artists = [NSMutableArray array];
    if (info.title.length) [titles addObject:info.title];
    if (info.artist.length) [artists addObject:info.artist];
    // A re-pass searches with other names; the player's own count too, and
    // the AI's answer for this video is filed under them.
    YTMULyricsSearchInfo *asPlayed = YTMULMInfoAsPlayed(info);
    if (asPlayed != info) {
        if (asPlayed.title.length && ![titles containsObject:asPlayed.title]) [titles addObject:asPlayed.title];
        if (asPlayed.artist.length && ![artists containsObject:asPlayed.artist]) [artists addObject:asPlayed.artist];
    }
    if (info.videoId.length) {
        NSString *lookupModel = YTMULLMModelIdentity([[YTMUTranslator sharedTranslator] lyricsLookupLLMProvider]);
        YTMULyricsTitleNormalization *normalized = [[YTMULyricsTitleNormalizer sharedNormalizer] cachedNormalizationForInfo:asPlayed requireRawMetadataMatch:YES model:lookupModel];
        for (NSString *t in normalized.titleCandidates) {
            if (t.length && ![titles containsObject:t]) [titles addObject:t];
        }
        for (NSString *a in normalized.artistCandidates) {
            if (a.length && ![artists containsObject:a]) [artists addObject:a];
        }
    }
    if (YTMULMResultIsUnwantedInstrumental(result, titles)) return NO;
    if (!titles.count) [titles addObject:@""];
    if (!artists.count) [artists addObject:@""];
    BOOL credited = YTMULMResultArtistCreditedByVideo(result, info) || (asPlayed != info && YTMULMResultArtistCreditedByVideo(result, asPlayed));
    NSArray<NSString *> *resultArtists = YTMULMResultArtistNames(result);
    NSArray<NSString *> *allArtists = [artists arrayByAddingObjectsFromArray:resultArtists];
    for (NSString *title in titles) {
        // Brackets that only credit or translate are left out first: a
        // two-character title (星砂) is too short to count as contained in
        // "星砂 (feat. 灯)", and the edit distance alone gives 0.29.
        BOOL titleOK = !title.length || !result.title.length ||
                       ((YTMULyricsSimilarity(result.title, title) >= 0.5 && !YTMULMTitleRunsOn(result.title, title, allArtists)) ||
                        [YTMULMBareTitle(result.title) isEqualToString:YTMULMBareTitle(title)]);
        if (!titleOK) continue;
        if (credited) return YES;
        for (NSString *artist in artists) {
            BOOL artistOK = !artist.length || !resultArtists.count ||
                            YTMULMBestArtistSimilarity(resultArtists, artist) >= YTMULMMinArtistSimilarity;
            if (artistOK) return YES;
        }
    }
    return NO;
}

// Pick the better of two candidate fallbacks by quality score against
// the search info. Prefers `incoming` on ties so we get the most-recent
// provider's view (which has its own data freshness benefits).
- (void)pickBetterFallback:(YTMULyricsResult **)bestResultPtr
                  provider:(id<YTMULyricsProvider> *)bestProviderPtr
                  incoming:(YTMULyricsResult *)incoming
          incomingProvider:(id<YTMULyricsProvider>)incomingProvider
                      info:(YTMULyricsSearchInfo *)info {
    if (!incoming.hasText) return;
    if (!*bestResultPtr) {
        *bestResultPtr = incoming;
        *bestProviderPtr = incomingProvider;
        return;
    }
    double currentScore = [self qualityScoreForResult:*bestResultPtr forInfo:info];
    double incomingScore = [self qualityScoreForResult:incoming forInfo:info];
    if (incomingScore >= currentScore) {
        *bestResultPtr = incoming;
        *bestProviderPtr = incomingProvider;
    }
}

// The network failed rather than the source answering: no connection, a
// timeout, a connection dropped or switched (Wi-Fi to cellular). Refusals
// (HTTP 403 / 429, a 200 body saying no) are not this — they pause the
// source through YTMURefusalBackoff instead.
static BOOL YTMULMErrorIsTransientNetwork(NSError *error) {
    for (NSError *e = error; e; e = e.userInfo[NSUnderlyingErrorKey]) {
        if (![e isKindOfClass:[NSError class]]) break;
        if (![e.domain isEqualToString:NSURLErrorDomain]) continue;
        switch (e.code) {
            case NSURLErrorTimedOut:
            case NSURLErrorNetworkConnectionLost:
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorCannotFindHost:
            case NSURLErrorDNSLookupFailed:
            case NSURLErrorDataNotAllowed:
            case NSURLErrorInternationalRoamingOff:
            case NSURLErrorCallIsActive:
                return YES;
            default:
                return NO;
        }
    }
    return NO;
}

- (void)runProviderPass:(YTMULyricsProviderPass *)pass {
    YTMULyricsSearchInfo *info = pass.info;
    if (pass.generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
    if (pass.index >= pass.providers.count) {
        if (pass.fallbackResult.hasText) {
            pass.completion(pass.fallbackResult, pass.fallbackProvider, pass.errors);
            return;
        }
        pass.completion(nil, nil, pass.errors);
        return;
    }

    id<YTMULyricsProvider> provider = pass.providers[pass.index];
    BOOL updateAvailability = pass.updateAvailability;
    if (updateAvailability) [self setAvailability:@"checking" forProvider:provider notify:YES];
    BOOL syncedRequested = YTMULyricsSettingsBool(@"syncedLyricsEnabled", NO) ||
                           YTMULyricsSettingsBool(@"bilingualLyrics", NO) ||
                           YTMULyricsSettingsBool(@"lyricsTranslationEnabled", NO);

    // Is the current provider the source the user explicitly pinned?
    // When the user picks "YTMusic" / "Genius" / "LRCLib" / etc. in
    // the Lyrics source sheet, we put that provider first in
    // `orderedProviders` and want to respect their choice for the
    // gate logic below. "auto" means "no explicit preference, do
    // whatever's best", which is the historical default.
    NSString *preferred = YTMULyricsSettingsString(@"lyricsPreferredSource", @"auto");
    BOOL providerIsPinned = ![preferred isEqualToString:@"auto"] &&
                            [[provider providerName] isEqualToString:preferred];

    // Common acceptance check shared by cache-hit and live-response paths.
    // Similarity (right-song-ness) is always enforced — a wrong-song
    // match is wrong in any mode. The synced-only check, however, is
    // skipped for the user's pinned source: if they explicitly asked
    // for YTMusic / Genius / LRCLib and that source returned a
    // matching plain-text result, the picker UI labelled it
    // "Matched" and the user expects clicking it to actually surface
    // that source's lyrics — not silently fall through to NetEase
    // because synced lyrics are also requested in the settings.
    // "Preferred" means "preferred", not "best-effort if synced".
    void (^acceptOrContinue)(YTMULyricsResult *, BOOL) = ^(YTMULyricsResult *result, BOOL fromCache) {
        BOOL similar = [self result:result similarToInfo:info];
        if (!similar) {
            for (YTMULyricsResult *confirmed in pass.confirmedResults) {
                if (!YTMULMResultConfirmedBy(result, confirmed)) continue;
                YTMULyricsLog(@"lyrics candidate videoId=%@ source=%@ confirmed by %@ (same title and artist)",
                              info.videoId, [provider providerName], confirmed.sourceName ?: @"another source");
                similar = YES;
                break;
            }
        }
        // Lyrics timed for another version are shown unsynced, so they are
        // only a fallback when synced lyrics are wanted.
        BOOL syncedOK = !syncedRequested || (result.isSynced && !YTMULMResultTimingMisfits(result, info)) || providerIsPinned;
        // Another version of the song is only a fallback: a later source may
        // have the song itself (NetEase lists "Tightrope (VELTO Remix)"
        // first, LRCLIB has "Tightrope").
        BOOL isPerfect = similar && syncedOK && (providerIsPinned || !YTMULMResultIsUnaskedVersion(result, info));
        BOOL hasMore = (pass.index + 1 < pass.providers.count);

        if (isPerfect) {
            pass.completion(result, provider, pass.errors);
            return;
        }

        // This result is the song: any earlier one turned away that has the
        // same title and artist is the song too, and may be the better one.
        YTMULyricsResult *rescued = nil;
        id<YTMULyricsProvider> rescuedProvider = nil;
        if (similar) {
            [pass.confirmedResults addObject:result];
            for (NSArray *rejected in [pass.rejectedResults copy]) {
                YTMULyricsResult *earlier = rejected[0];
                if (!YTMULMResultConfirmedBy(earlier, result)) continue;
                YTMULyricsLog(@"lyrics candidate videoId=%@ source=%@ confirmed by %@ (same title and artist)",
                              info.videoId, [rejected[1] providerName], [provider providerName]);
                [pass.rejectedResults removeObject:rejected];
                [pass.confirmedResults addObject:earlier];
                if (updateAvailability) [self setAvailability:@"hit" forProvider:rejected[1] notify:YES];
                if (!syncedRequested || earlier.isSynced) {
                    pass.completion(earlier, rejected[1], pass.errors);
                    return;
                }
                if (!rescued) { rescued = earlier; rescuedProvider = rejected[1]; }
            }
        } else {
            [pass.rejectedResults addObject:@[result, provider]];
        }

        // Imperfect — only consider as fallback when the title and artist
        // actually match what the caller searched for. A wrong-artist
        // result (NetEase returning THE PALLET for a Keoru search) just
        // misleads the user if we surface it; drop it so the rest of the
        // chain (other providers, AI normalizer re-pass) can try. If no
        // provider produces a similar match, we return nil from this pass
        // and the UI shows "no lyrics found" rather than the wrong song.
        YTMULyricsResult *bestFallback = pass.fallbackResult;
        id<YTMULyricsProvider> bestProvider = pass.fallbackProvider;
        if (similar) {
            [self pickBetterFallback:&bestFallback provider:&bestProvider
                            incoming:result incomingProvider:provider info:info];
            if (rescued) {
                [self pickBetterFallback:&bestFallback provider:&bestProvider
                                incoming:rescued incomingProvider:rescuedProvider info:info];
            }
        } else {
            // The cache-hit and live-response paths above optimistically
            // set availability=hit before we knew if the result was for
            // the right song. Now that we've decided to discard, flip it
            // back to "miss" so the UI status indicator doesn't lie about
            // a NetEase response that we threw away.
            if (updateAvailability) [self setAvailability:@"miss" forProvider:provider notify:YES];
        }

        YTMULyricsLog(@"lyrics low-confidence candidate videoId=%@ source=%@ similar=%@ synced=%@ %@; %@",
                      info.videoId,
                      [provider providerName],
                      similar ? @"YES" : @"NO",
                      result.isSynced ? @"YES" : @"NO",
                      fromCache ? @"(cache)" : @"(net)",
                      similar ? @"kept as fallback, continuing" : @"discarded (wrong song), continuing");

        if (!hasMore) {
            // Exhausted — return whatever fallback won (may be nil if every
            // provider's match was a wrong-song hit, which is the desired
            // behavior: better to say "not found" than show wrong lyrics).
            pass.completion(bestFallback, bestProvider, pass.errors);
            return;
        }
        pass.fallbackResult = bestFallback;
        pass.fallbackProvider = bestProvider;
        pass.index += 1;
        [self runProviderPass:pass];
    };

    NSString *cacheKey = [YTMULyricsCache cacheKeyForInfo:info source:[provider providerName]];
    YTMULyricsResult *cached = [[YTMULyricsCache sharedCache] resultForKey:cacheKey];
    if (cached.hasText) {
        if (updateAvailability) [self setAvailability:@"hit" forProvider:provider notify:NO];
        YTMULyricsLog(@"lyrics cache hit videoId=%@ source=%@", info.videoId, [provider providerName]);
        acceptOrContinue(cached, YES);
        return;
    }

    YTMULyricsLog(@"lyrics source request videoId=%@ source=%@ title=%@ artist=%@ duration=%.1f",
                  info.videoId,
                  [provider providerName],
                  info.title,
                  info.artist,
                  info.duration);
    NSUInteger generation = pass.generation;
    // `settled` (main-thread only) makes sure exactly one of {answer, budget
    // timeout} advances the pass; the other just records what it learned.
    __block BOOL settled = NO;
    NSTimeInterval budget = self.providerBudgetSeconds;
    if (budget > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(budget * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (settled) return;
            if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
            settled = YES;
            YTMULyricsLog(@"lyrics source budget exceeded videoId=%@ source=%@ after %.0fs — moving on", info.videoId, [provider providerName], budget);
            [self noteProvider:provider succeeded:NO message:@"timed out"];
            [pass.networkFailures addObject:provider];
            [pass.errors addObject:[NSString stringWithFormat:@"%@: %@", [provider providerName],
                                    YTMULyricsManagerLocalized(@"LYRICS_PROVIDER_TIMEOUT", @"timed out")]];
            pass.index += 1;
            [self runProviderPass:pass];
        });
    }
    [provider searchWithInfo:info completion:^(YTMULyricsResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
            if (result.hasText) {
                [self noteProvider:provider succeeded:YES message:nil];
                if (updateAvailability) [self setAvailability:@"hit" forProvider:provider notify:NO];
                [[YTMULyricsCache sharedCache] storeResult:result forKey:cacheKey];
                if (settled) return;          // answered after the budget: cached for next time
                settled = YES;
                acceptOrContinue(result, NO);
                return;
            }
            if (settled) return;
            settled = YES;
            NSString *message = error.localizedDescription ?: YTMULyricsManagerLocalized(@"LYRICS_PROVIDER_NO_MATCH", @"no match");
            if (error) [self noteProvider:provider succeeded:NO message:message];
            if (YTMULMErrorIsTransientNetwork(error)) [pass.networkFailures addObject:provider];
            if (updateAvailability) [self setAvailability:@"miss" forProvider:provider notify:YES];
            [pass.errors addObject:[NSString stringWithFormat:@"%@: %@", [provider providerName], message]];
            YTMULyricsLog(@"lyrics source miss videoId=%@ source=%@ reason=%@", info.videoId, [provider providerName], message);
            pass.index += 1;
            [self runProviderPass:pass];
        });
    }];
}

- (void)refreshWithInfo:(YTMULyricsSearchInfo *)info {
    YTMULyricsLog(@"refreshWithInfo videoId=%@ title=%@ enabled=%@",
                  info.videoId ?: @"",
                  info.title ?: @"",
                  [self isLyricsEnabled] ? @"YES" : @"NO");

    if (!info.videoId.length && !info.title.length) {
        [self clearCurrent];
        return;
    }

    NSString *incomingTitle = info.title ?: @"";
    NSString *incomingArtist = info.artist ?: @"";
    NSString *lastTitle = self.lastSearchInfo.title ?: @"";
    NSString *lastArtist = self.lastSearchInfo.artist ?: @"";
    BOOL sameSongIdentity = (info.videoId.length && [info.videoId isEqualToString:self.activeVideoId]) ||
                            (!info.videoId.length &&
                             [incomingTitle isEqualToString:lastTitle] &&
                             [incomingArtist isEqualToString:lastArtist]);
    BOOL sameActiveSong = self.currentResult.hasText && sameSongIdentity;
    self.lastSearchInfo = [info copy];

    if (![self isLyricsEnabled]) {
        YTMULyricsLog(@"feature disabled - enable Synced lyrics or Bilingual lyrics in Translation settings");
        [self clearCurrent];
        return;
    }

    self.requestGeneration++;
    NSUInteger generation = self.requestGeneration;
    self.activeVideoId = info.videoId ?: @"";
    if (!sameSongIdentity) {
        NSMutableDictionary *initial = [NSMutableDictionary dictionary];
        for (id<YTMULyricsProvider> provider in self.providers) {
            initial[[provider providerName]] = @"checking";
        }
        self.sourceAvailability = initial;
    }
    YTMULyricsActivateTimingOffsetForInfo(info, NO);
    if (!sameActiveSong) {
        self.currentResult = nil;
        self.translatedLines = @[];
        self.translationAttribution = @"";
    }
    self.lastErrorMessage = @"";
    [self setStateAndNotify:YTMULyricsFetchStateFetching];

    NSArray *providers = [self orderedProviders];
    YTMULyricsLog(@"lyrics refresh videoId=%@ title=%@ artist=%@ preferred=%@ providers=%lu",
                  info.videoId,
                  info.title,
                  info.artist,
                  YTMULyricsSettingsString(@"lyricsPreferredSource", @"auto"),
                  (unsigned long)providers.count);
    YTMULyricsSearchInfo *infoCopy = [info copy];
    YTMULyricsProviderPass *rawPass = [[YTMULyricsProviderPass alloc] init];
    __weak YTMULyricsProviderPass *weakRawPass = rawPass;
    rawPass.providers = providers;
    rawPass.info = infoCopy;
    rawPass.generation = generation;
    rawPass.errors = [NSMutableArray array];
    rawPass.updateAvailability = YES;
    rawPass.completion = ^(YTMULyricsResult *rawResult, id<YTMULyricsProvider> rawProvider, NSArray<NSString *> *errors) {
        if (generation != self.requestGeneration || ![infoCopy.videoId isEqualToString:self.activeVideoId]) return;
        if (rawResult.hasText) {
            [self finishWithResult:rawResult info:infoCopy provider:rawProvider generation:generation];
        } else {
            self.state = YTMULyricsFetchStateError;
            self.lastErrorMessage = errors.count ? [errors componentsJoinedByString:@" | "] : YTMULyricsManagerLocalized(@"LYRICS_STATE_NO_LYRICS", @"No lyrics found");
            YTMULyricsLog(@"lyrics lookup exhausted videoId=%@ errors=%@ health=%@", infoCopy.videoId, self.lastErrorMessage, [self providerHealthSummary]);
            [self notify];
            [self scheduleProbeOfRemainingProvidersForInfo:infoCopy generation:generation];
            [self scheduleNetworkRetryForInfo:infoCopy providers:weakRawPass.networkFailures generation:generation];
        }

        // Quality gate: if raw is already a confident synced+exact match,
        // skip AI. Otherwise (inexact match, plain-only, or all-miss) hand
        // off to the title normalizer for an AI re-pass — see
        // -maybeAttemptAINormalize... for full criteria.
        [self maybeAttemptAINormalizeForInfo:infoCopy
                                  rawResult:rawResult
                                rawProvider:rawProvider
                                 generation:generation];
    };
    [self runProviderPass:rawPass];
}

#pragma mark - Network retry

// A lookup that found nothing while some source failed on the network (not
// "no match", not a refusal) asks those sources once more a few seconds
// later, once per video: on a phone a lookup often lands in a Wi-Fi /
// cellular handover or a dead spot, and without this the song stayed without
// lyrics until it was played again. Anything else that finds the song in the
// meantime (the AI re-pass, a second refresh) wins; the retry then does
// nothing.
- (void)scheduleNetworkRetryForInfo:(YTMULyricsSearchInfo *)info
                          providers:(NSArray<id<YTMULyricsProvider>> *)failed
                         generation:(NSUInteger)generation {
    if (!failed.count || !info.videoId.length || self.networkRetrySeconds <= 0) return;
    if ([self.networkRetriedVideoIds containsObject:info.videoId]) return;
    NSMutableArray<id<YTMULyricsProvider>> *sources = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id<YTMULyricsProvider> provider in failed) {
        if ([sources containsObject:provider]) continue;
        [sources addObject:provider];
        [names addObject:[provider providerName] ?: @"?"];
    }
    YTMULyricsLog(@"lyrics network retry in %.0fs videoId=%@ sources=%@", self.networkRetrySeconds, info.videoId,
                  [names componentsJoinedByString:@","]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.networkRetrySeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
        if (self.currentResult.hasText) return;
        if ([self.networkRetriedVideoIds containsObject:info.videoId]) return;
        if (!self.networkRetriedVideoIds || self.networkRetriedVideoIds.count > 500) self.networkRetriedVideoIds = [NSMutableSet set];
        [self.networkRetriedVideoIds addObject:info.videoId];
        YTMULyricsProviderPass *pass = [[YTMULyricsProviderPass alloc] init];
        pass.providers = sources;
        pass.info = info;
        pass.generation = generation;
        pass.errors = [NSMutableArray array];
        pass.updateAvailability = YES;
        pass.completion = ^(YTMULyricsResult *result, id<YTMULyricsProvider> provider, NSArray<NSString *> *errors) {
            if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
            if (self.currentResult.hasText) return;
            if (!result.hasText) {
                YTMULyricsLog(@"lyrics network retry found nothing videoId=%@ errors=%@", info.videoId, [errors componentsJoinedByString:@" | "]);
                return;
            }
            YTMULyricsLog(@"lyrics network retry found videoId=%@ source=%@", info.videoId, [provider providerName]);
            [self finishWithResult:result info:info provider:provider generation:generation];
        };
        [self runProviderPass:pass];
    });
}

#pragma mark - Borrowed word timings

// Lyrics that time only their lines light word by word wherever another
// source that times words has the same song and the same line: only that
// source's word times are borrowed, moved onto these lines' timing. The
// lines on screen — their text, translation and romanization — stay what
// they are, so a source holding another version of the song (a different
// edit, an English version) changes nothing: its lines don't match these.
// Asking such sources first instead and showing their lyrics swapped right
// lyrics for wrong ones. Reads only the lyrics cache, which the provider
// pass and the availability probe fill anyway, so it costs no request; runs
// when lyrics land and again whenever a probe brings a word-timed source.
- (void)borrowWordTimingsForInfo:(YTMULyricsSearchInfo *)info generation:(NSUInteger)generation notify:(BOOL)notify {
    if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
    YTMULyricsResult *current = self.currentResult;
    if (self.state != YTMULyricsFetchStateDone || !current.isSynced) return;
    BOOL borrowed = current.wordTimingsSource.length > 0;
    if (current.hasWordTimings && !borrowed) return;   // the source's own

    NSMutableArray<NSArray<YTMULyricLine *> *> *sets = [NSMutableArray array];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id<YTMULyricsProvider> provider in [self wordTimingProviders]) {
        NSString *name = [provider providerName];
        if ([name isEqualToString:current.sourceName]) continue;
        YTMULyricsResult *other = [[YTMULyricsCache sharedCache] resultForKey:[YTMULyricsCache cacheKeyForInfo:info source:name]];
        if (!other.hasWordTimings || ![self result:other similarToInfo:info]) continue;
        [sets addObject:other.lines];
        [names addObject:name];
    }
    if (!sets.count) return;

    NSMutableArray<YTMULyricLine *> *plain = [NSMutableArray arrayWithCapacity:current.lines.count];
    for (YTMULyricLine *line in current.lines) {
        YTMULyricLine *copy = [line copy];
        copy.words = @[];
        [plain addObject:copy];
    }
    NSUInteger chosen = NSNotFound;
    NSArray<YTMULyricLine *> *lines = YTMUWordLyricsBorrow(plain, sets, &chosen);
    if (chosen == NSNotFound) return;
    NSUInteger timed = 0, timedBefore = 0;
    for (YTMULyricLine *line in lines) if (line.words.count) timed++;
    for (YTMULyricLine *line in current.lines) if (line.words.count) timedBefore++;
    if (borrowed && timed <= timedBefore) return;   // what is on screen is as good

    YTMULyricsResult *updated = [current copy];
    updated.lines = lines;
    updated.wordTimingsSource = names[chosen];
    self.currentResult = updated;
    YTMULyricsLog(@"word timings borrowed videoId=%@ lyrics=%@ words=%@ lines=%lu/%lu",
                  info.videoId, current.sourceName, names[chosen], (unsigned long)timed, (unsigned long)lines.count);
    if (notify) [self notify];
}

#pragma mark - AI title normalize re-pass

// Best-of similarity between a candidate string and an array of
// alternates. Returns 0 if either side is empty.
// Two names written in Latin letters that are only alike by spelling must be
// closer than YTMULMMinArtistSimilarity: Genius's 2025 "Reverie" by
// "ILMERIA" is not ilermia.'s 2023 "reverie", though the two names are the
// same letters in another order (0.71). A spelling variant ("Kenshi
// Moridzu", 0.92) or one long vowel ("Saaki" / "Saki", 0.8) still counts.
static const CGFloat YTMULMMinLatinArtistSimilarity = 0.8;

static BOOL YTMULMIsLatinName(NSString *name) {
    return YTMULyricsRegexMatches(name, @"\\p{L}", 0) && !YTMULyricsRegexMatches(name, @"[^\\p{Latin}\\P{L}]", 0);
}

static CGFloat YTMULMBestArtistSimilarity(NSArray<NSString *> *artists, NSString *expected) {
    if (!expected.length || !artists.count) return 0.0;
    CGFloat best = 0.0;
    for (NSString *artist in artists) {
        if (![artist isKindOfClass:[NSString class]] || !artist.length) continue;
        CGFloat sim = YTMULyricsNameSimilarity(artist, expected);
        if (sim < YTMULMMinLatinArtistSimilarity && YTMULMIsLatinName(artist) && YTMULMIsLatinName(expected)) sim = 0;
        if (sim > best) best = sim;
    }
    return best;
}

- (BOOL)isHighQualityResult:(YTMULyricsResult *)result forInfo:(YTMULyricsSearchInfo *)info {
    if (!result.hasText) return NO;
    if (result.inexact) return NO;
    BOOL syncedRequested = YTMULyricsSettingsBool(@"syncedLyricsEnabled", NO) ||
                           YTMULyricsSettingsBool(@"bilingualLyrics", NO);
    if (syncedRequested && !result.isSynced) return NO;
    if (syncedRequested && YTMULMResultTimingMisfits(result, info)) {
        YTMULyricsLog(@"quality gate fail: timed for another version result=\"%@\" %.0fs vs info=\"%@\" %.0fs",
                      result.title, result.duration, info.title, info.duration);
        return NO;
    }

    // Even when the provider reports inexact=NO, the matched track can be
    // a different song that just shares a title (NetEase routinely returns
    // "ペーパーランプ" by THE PALLET for a YT video that's actually
    // Keoru's track of the same name; LRCLib has done the same with
    // "Ex Nova Scientia"). Cross-check the matched metadata against the
    // YT input — if either side diverges hard, skip the high-quality
    // shortcut so the AI normalizer gets a chance to re-pass.
    if (info.title.length && result.title.length) {
        CGFloat titleSim = YTMULyricsSimilarity(result.title, info.title);
        if (titleSim < 0.5) {
            YTMULyricsLog(@"quality gate fail: title sim %.2f result=\"%@\" vs info=\"%@\"",
                          (double)titleSim, result.title, info.title);
            return NO;
        }
    }
    if (YTMULMResultIsUnwantedInstrumental(result, @[info.title ?: @""])) return NO;
    if (YTMULMResultIsUnaskedVersion(result, info)) {
        YTMULyricsLog(@"quality gate fail: another version result=\"%@\" vs info=\"%@\"", result.title, info.title);
        return NO;
    }
    if (info.artist.length && result.artists.count) {
        CGFloat best = YTMULMResultArtistMatch(result, info.artist, info);
        if (best < YTMULMMinArtistSimilarity) {
            YTMULyricsLog(@"quality gate fail: artist sim %.2f result=[%@] vs info=\"%@\"",
                          (double)best,
                          [result.artists componentsJoinedByString:@", "],
                          info.artist);
            return NO;
        }
    }
    return YES;
}

- (double)qualityScoreForResult:(YTMULyricsResult *)result forInfo:(YTMULyricsSearchInfo *)info {
    if (!result.hasText) return 0.0;
    double score = 0.5;                    // baseline for "has any text"
    // Synced is way better than plain, unless the lines are timed for
    // another version and will be shown unsynced.
    if (result.isSynced && !YTMULMResultTimingMisfits(result, info)) score += 0.3;
    if (!result.inexact) score += 0.15;    // exact title/artist match
    if (result.lines.count > 8) score += 0.05; // long enough to be a real song

    // Penalty for matched-track metadata that doesn't look like what the
    // caller searched for. Without this a wrong-song-same-title hit can
    // score 1.0 and drown out the AI re-pass's correct match.
    // A re-pass's result is also measured against the player's own names.
    YTMULyricsSearchInfo *asPlayed = YTMULMInfoAsPlayed(info);
    if (info.title.length && result.title.length) {
        // Same bare title is the same title, as in the right-song check: the
        // AI's short title and NetEase's same title with a featuring credit are
        // far apart by edit distance, which used to sink NetEase's synced
        // lyrics below a video description's plain ones.
        CGFloat (^titleMatch)(NSString *) = ^CGFloat(NSString *title) {
            return [YTMULMBareTitle(result.title) isEqualToString:YTMULMBareTitle(title)] ? 1.0 : YTMULyricsSimilarity(result.title, title);
        };
        CGFloat titleSim = titleMatch(info.title);
        if (asPlayed != info && asPlayed.title.length) titleSim = MAX(titleSim, titleMatch(asPlayed.title));
        if (titleSim < 0.5) score -= 0.4;
        else if (titleSim < 0.8) score -= 0.1;
    }
    if (YTMULMResultIsUnwantedInstrumental(result, @[info.title ?: @""])) score -= 0.4;
    // Another version of the song (a remix, a live take) has the words but
    // other timings: NetEase's "Hana (Pelto & Riri Remix)" used to replace
    // LRCLIB's "Hana" in a re-pass, at 1.00 against 0.85.
    else if (YTMULMResultIsUnaskedVersion(result, info)) score -= 0.3;
    if (info.artist.length && result.artists.count) {
        CGFloat best = YTMULMResultArtistMatch(result, info.artist, info);
        if (asPlayed != info && asPlayed.artist.length) best = MAX(best, YTMULMResultArtistMatch(result, asPlayed.artist, asPlayed));
        if (best < YTMULMMinArtistSimilarity) score -= 0.3;
    }
    return MAX(0.0, MIN(1.0, score));
}

- (void)maybeAttemptAINormalizeForInfo:(YTMULyricsSearchInfo *)info
                             rawResult:(YTMULyricsResult *)rawResult
                           rawProvider:(id<YTMULyricsProvider>)rawProvider
                            generation:(NSUInteger)generation {
    if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
    if ([self isHighQualityResult:rawResult forInfo:info]) {
        return; // raw is good, no need to ask AI
    }

    id<YTMULLMCompletionProvider> llm = [[YTMUTranslator sharedTranslator] lyricsLookupLLMProvider];
    if (!llm) {
        YTMULyricsLog(@"normalize skipped videoId=%@ reason=no LLM provider configured", info.videoId);
        return;
    }
    if (![info.videoId length]) return;

    NSString *providerName = [[YTMUTranslator sharedTranslator] lyricsLookupProviderName];
    YTMULyricsTitleNormalizer *normalizer = [YTMULyricsTitleNormalizer sharedNormalizer];

    void (^fire)(void) = ^{
        [normalizer normalizeForInfo:info
                            provider:llm
                        providerName:providerName
             requireRawMetadataMatch:YES
                          completion:^(YTMULyricsTitleNormalization * _Nullable normalized, NSError * _Nullable error) {
            if (generation != self.requestGeneration || ![info.videoId isEqualToString:self.activeVideoId]) return;
            if (error || !normalized) {
                YTMULyricsLog(@"normalize unavailable videoId=%@ err=%@", info.videoId, error.localizedDescription ?: @"<no result>");
                return;
            }
            [self runNormalizedRepassForOriginalInfo:info
                                       normalization:normalized
                                           rawResult:rawResult
                                         rawProvider:rawProvider
                                          generation:generation];
        }];
    };

    // Cache hit path runs immediately — no need to wait, the result is on
    // disk. Cache miss path debounces 500ms: YouTube Music's player
    // metadata can flicker for 1–2s after a song change (we receive the
    // previous song's title with the new videoId, then the real one).
    // Without the wait we'd burn an AI request on the wrong title and
    // race the correct request after it. If a fresher refresh comes in
    // during the wait, the generation check inside fire() drops the
    // stale call.
    if ([normalizer cachedNormalizationForInfo:info requireRawMetadataMatch:YES model:YTMULLMModelIdentity(llm)]) {
        fire();
        return;
    }

    NSUInteger savedGeneration = generation;
    NSString *savedVideoId = info.videoId ?: @"";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (savedGeneration != self.requestGeneration ||
            ![savedVideoId isEqualToString:self.activeVideoId]) {
            YTMULyricsLog(@"normalize debounce dropped videoId=%@ — newer refresh in flight", savedVideoId);
            return;
        }
        fire();
    });
}

- (void)runNormalizedRepassForOriginalInfo:(YTMULyricsSearchInfo *)originalInfo
                             normalization:(YTMULyricsTitleNormalization *)normalized
                                 rawResult:(YTMULyricsResult *)rawResult
                               rawProvider:(id<YTMULyricsProvider>)rawProvider
                                generation:(NSUInteger)generation {
    if (generation != self.requestGeneration || ![originalInfo.videoId isEqualToString:self.activeVideoId]) return;

    YTMULyricsSearchInfo *candidate = [originalInfo copy];
    candidate.title = normalized.titleCandidates.firstObject ?: originalInfo.title;
    candidate.artist = normalized.artistCandidates.firstObject ?: originalInfo.artist;
    candidate.playerTitle = originalInfo.title;
    candidate.playerArtist = originalInfo.artist;
    candidate.alternativeTitle = normalized.titleCandidates.count > 1
        ? normalized.titleCandidates[1]
        : originalInfo.alternativeTitle;

    YTMULyricsLog(@"normalize re-pass start videoId=%@ title=\"%@\" artist=\"%@\" rawScore=%.2f",
                  originalInfo.videoId, candidate.title, candidate.artist,
                  [self qualityScoreForResult:rawResult forInfo:originalInfo]);

    NSArray *providers = [self orderedProviders];
    YTMULyricsProviderPass *repass = [[YTMULyricsProviderPass alloc] init];
    repass.providers = providers;
    repass.info = candidate;
    repass.generation = generation;
    repass.errors = [NSMutableArray array];
    repass.updateAvailability = NO;
    repass.completion = ^(YTMULyricsResult *normalizedResult, id<YTMULyricsProvider> normalizedProvider, NSArray<NSString *> *errors) {
        if (generation != self.requestGeneration || ![originalInfo.videoId isEqualToString:self.activeVideoId]) return;
        // Score raw against the original YT metadata, normalized against
        // the AI-cleaned candidate metadata: that way a wrong-song raw
        // hit takes the title/artist mismatch penalty while a correctly
        // re-located normalized hit doesn't. A raw hit the AI's names
        // match as well is measured by them too: LRCLIB's "Lantern" lost
        // 0.4 against the video's "Hollis Marrow & Kesset - Lantern
        // (Official Video) (Short Film …)" and was replaced by the re-pass's
        // "Lantern (Live)", which the clean "Lantern" did not mark down.
        double rawScore = MAX([self qualityScoreForResult:rawResult forInfo:originalInfo],
                              [self qualityScoreForResult:rawResult forInfo:candidate]);
        double newScore = [self qualityScoreForResult:normalizedResult forInfo:candidate];
        if (!normalizedResult.hasText || newScore <= rawScore) {
            YTMULyricsLog(@"normalize re-pass kept raw videoId=%@ rawScore=%.2f newScore=%.2f",
                          originalInfo.videoId, rawScore, newScore);
            if (!rawResult.isSynced && !normalizedResult.isSynced) {
                [self runLocalizedRepassForOriginalInfo:originalInfo normalization:normalized
                                             bestResult:rawResult bestScore:rawScore generation:generation];
            }
            return;
        }
        // Replace currentResult with the normalized hit. Mark it under the
        // *original* info so cache keys for downstream translation/probe
        // stay aligned with the player's actual videoId.
        normalizedResult.title = normalizedResult.title.length ? normalizedResult.title : candidate.title;
        YTMULyricsLog(@"normalize re-pass replaced raw videoId=%@ source=%@ newScore=%.2f title=\"%@\"",
                      originalInfo.videoId,
                      [normalizedProvider providerName],
                      newScore,
                      normalizedResult.title);
        // The pass cached this hit under the *candidate* metadata's key. The
        // next replay of this video runs its raw pass with the original
        // metadata, so store it under that key too — otherwise every replay
        // re-runs the whole raw chain and the AI re-pass just to rediscover it.
        [[YTMULyricsCache sharedCache] storeResult:normalizedResult
                                            forKey:[YTMULyricsCache cacheKeyForInfo:originalInfo source:[normalizedProvider providerName]]];
        [self finishWithResult:normalizedResult info:originalInfo provider:normalizedProvider generation:generation];
    };
    [self runProviderPass:repass];
}

#pragma mark - Localized names re-pass

// English YouTube Music writes a Japanese artist in Latin letters ("sato
// noco" for 伊藤乃子) and no reading of a kanji name gets back to it, so the
// right song, filed under the original name, fails the artist check, and a
// search by the Latin name finds nothing. When neither pass found synced
// lyrics for a song the AI says is Japanese, Chinese or Korean and the
// player's artist is in Latin letters, ask YouTube Music for the names it
// shows in that language and search once more with them. They are YouTube
// Music's own names for the same song, not a guess. Once per video and run.
- (void)runLocalizedRepassForOriginalInfo:(YTMULyricsSearchInfo *)originalInfo
                            normalization:(YTMULyricsTitleNormalization *)normalized
                               bestResult:(YTMULyricsResult *)bestResult
                                bestScore:(double)bestScore
                               generation:(NSUInteger)generation {
    NSString *hl = @{@"ja": @"ja", @"zh": @"zh-CN", @"ko": @"ko"}[normalized.language.lowercaseString ?: @""];
    if (!hl || !originalInfo.videoId.length || !originalInfo.artist.length) return;
    if (YTMULyricsRegexMatches(originalInfo.artist, @"[\\p{Hiragana}\\p{Katakana}\\p{Han}\\p{Hangul}]", 0)) return;
    @synchronized (self) {
        if (!self.localizedRepassVideoIds || self.localizedRepassVideoIds.count > 500) self.localizedRepassVideoIds = [NSMutableSet set];
        if ([self.localizedRepassVideoIds containsObject:originalInfo.videoId]) return;
        [self.localizedRepassVideoIds addObject:originalInfo.videoId];
    }
    [[YTMUInnerTubeDescriptionFetcher sharedFetcher] fetchLocalizedNamesForVideoId:originalInfo.videoId language:hl completion:^(NSString *title, NSString *artist) {
        if (generation != self.requestGeneration || ![originalInfo.videoId isEqualToString:self.activeVideoId]) return;
        NSString *aiTitle = normalized.titleCandidates.firstObject ?: @"";
        NSString *compactTitle = YTMULyricsCompactString(title ?: @"");
        BOOL newArtist = artist.length && ![YTMULyricsCompactString(artist) isEqualToString:YTMULyricsCompactString(originalInfo.artist)];
        BOOL newTitle = compactTitle.length && ![compactTitle isEqualToString:YTMULyricsCompactString(originalInfo.title ?: @"")] &&
                        ![compactTitle isEqualToString:YTMULyricsCompactString(aiTitle)];
        if (!newArtist && !newTitle) {
            YTMULyricsLog(@"localized re-pass skipped videoId=%@ hl=%@ — same names", originalInfo.videoId, hl);
            return;
        }
        YTMULyricsSearchInfo *candidate = [originalInfo copy];
        candidate.title = title.length ? title : (aiTitle.length ? aiTitle : originalInfo.title);
        candidate.artist = artist.length ? artist : originalInfo.artist;
        candidate.playerTitle = originalInfo.title;
        candidate.playerArtist = originalInfo.artist;
        if (aiTitle.length && ![YTMULyricsCompactString(aiTitle) isEqualToString:YTMULyricsCompactString(candidate.title)]) candidate.alternativeTitle = aiTitle;
        YTMULyricsLog(@"localized re-pass start videoId=%@ hl=%@ title=\"%@\" artist=\"%@\"", originalInfo.videoId, hl, candidate.title, candidate.artist);
        YTMULyricsProviderPass *pass = [[YTMULyricsProviderPass alloc] init];
        pass.providers = [self orderedProviders];
        pass.info = candidate;
        pass.generation = generation;
        pass.errors = [NSMutableArray array];
        pass.updateAvailability = NO;
        pass.completion = ^(YTMULyricsResult *result, id<YTMULyricsProvider> provider, NSArray<NSString *> *errors) {
            if (generation != self.requestGeneration || ![originalInfo.videoId isEqualToString:self.activeVideoId]) return;
            double score = [self qualityScoreForResult:result forInfo:candidate];
            if (!result.hasText || (bestResult.hasText && score <= bestScore)) {
                YTMULyricsLog(@"localized re-pass found nothing better videoId=%@ score=%.2f best=%.2f", originalInfo.videoId, score, bestScore);
                return;
            }
            YTMULyricsLog(@"localized re-pass found videoId=%@ source=%@ synced=%@ score=%.2f", originalInfo.videoId,
                          [provider providerName], result.isSynced ? @"YES" : @"NO", score);
            result.title = result.title.length ? result.title : candidate.title;
            [[YTMULyricsCache sharedCache] storeResult:result
                                                forKey:[YTMULyricsCache cacheKeyForInfo:originalInfo source:[provider providerName]]];
            [self finishWithResult:result info:originalInfo provider:provider generation:generation];
        };
        [self runProviderPass:pass];
    }];
}

@end
