#import "YTMUTranslator.h"
#import "YTMUTranslationCache.h"
#import "YTMUPromptBuilder.h"
#import "Providers/YTMUGoogleTranslateProvider.h"
#import "Providers/YTMUAnthropicProvider.h"
#import "Providers/YTMUGeminiProvider.h"
#import "Providers/YTMUOpenAIProvider.h"
#import "Providers/YTMUOpenCodeProvider.h"
#import "../Utils/YTMUSettings.h"

@interface YTMUTranslator ()
@property (nonatomic, strong) NSDictionary<NSString *, id<YTMUTranslationProvider>> *providers;
@end

NSString *const YTMULyricsLookupSameAsTranslation = @"sameAsTranslation";

BOOL YTMUTranslationProviderHasAPIKey(NSString *provider) {
    NSArray<NSString *> *keyed = @[YTMUTranslationProviderAnthropic, YTMUTranslationProviderGemini,
                                   YTMUTranslationProviderOpenAI, YTMUTranslationProviderOpenCode];
    if (![keyed containsObject:provider ?: @""]) return YES;
    return YTMUSettingsString([@"translationApiKey_" stringByAppendingString:provider], @"").length > 0;
}

NSString *YTMULyricsLookupProviderAfterTranslationSwitch(NSString *previous, NSString *next, NSString *lookup) {
    NSString *current = lookup.length ? lookup : YTMULyricsLookupSameAsTranslation;
    if (![current isEqualToString:YTMULyricsLookupSameAsTranslation]) return current;
    if (![next isEqualToString:YTMUTranslationProviderGoogle]) return current;
    NSArray<NSString *> *llm = @[YTMUTranslationProviderAnthropic, YTMUTranslationProviderGemini,
                                 YTMUTranslationProviderOpenAI, YTMUTranslationProviderOpenCode];
    if (![llm containsObject:previous ?: @""] || !YTMUTranslationProviderHasAPIKey(previous)) return current;
    return previous;
}

// A provider asked with another model than its translation one: the lyrics
// lookup model. Only the model changes; the request goes through the
// provider's own code with its own key, base URL and plan.
@interface YTMULLMModelBoundProvider : NSObject <YTMULLMCompletionProvider>
@property (nonatomic, strong) id<YTMULLMCompletionProvider, YTMUTranslationProvider> provider;
@property (nonatomic, copy) NSString *model;
@end

@implementation YTMULLMModelBoundProvider

- (NSString *)llmModelIdentity {
    return [NSString stringWithFormat:@"%@:%@", [self.provider providerName], self.model];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                      completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    [self.provider completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode
                                      model:self.model completion:completion];
}

@end

static NSError *YTMUTranslatorError(YTMUTranslationErrorCode code, NSString *message) {
    return [NSError errorWithDomain:YTMUTranslationErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Translation failed"}];
}

static void YTMUCompleteOnMain(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

@implementation YTMUTranslator

+ (instancetype)sharedTranslator {
    static YTMUTranslator *translator;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        translator = [[self alloc] init];
    });
    return translator;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        id<YTMUTranslationProvider> google = [[YTMUGoogleTranslateProvider alloc] init];
        id<YTMUTranslationProvider> anthropic = [[YTMUAnthropicProvider alloc] init];
        id<YTMUTranslationProvider> gemini = [[YTMUGeminiProvider alloc] init];
        id<YTMUTranslationProvider> openai = [[YTMUOpenAIProvider alloc] init];
        id<YTMUTranslationProvider> opencode = [[YTMUOpenCodeProvider alloc] init];
        _providers = @{
            [google providerName]: google,
            [anthropic providerName]: anthropic,
            [gemini providerName]: gemini,
            [openai providerName]: openai,
            [opencode providerName]: opencode,
        };
    }
    return self;
}

- (NSString *)currentProviderName {
    return YTMUSettingsString(@"translationProvider", YTMUTranslationProviderGoogle);
}

- (id<YTMULLMCompletionProvider>)currentLLMCompletionProvider {
    NSString *name = [self currentProviderName];
    if ([name isEqualToString:YTMUTranslationProviderGoogle]) return nil; // Google Translate has no chat completion
    id<YTMUTranslationProvider> provider = self.providers[name];
    if (![provider conformsToProtocol:@protocol(YTMULLMCompletionProvider)]) return nil;
    // Make sure the provider has the credentials it needs. We can only
    // know that by reading the same UserDefaults keys each provider
    // checks; rather than duplicate that knowledge here, a missing key
    // surfaces as YTMUTranslationErrorMissingAPIKey from the actual
    // call, and the normalizer treats that as a network failure (silent
    // fallback to raw, no blacklist).
    return (id<YTMULLMCompletionProvider>)provider;
}

- (NSString *)lyricsLookupProviderName {
    NSString *name = YTMUSettingsString(@"lyricsLookupProvider", YTMULyricsLookupSameAsTranslation);
    if (!name.length || [name isEqualToString:YTMULyricsLookupSameAsTranslation]) return [self currentProviderName];
    return name;
}

- (NSString *)lyricsLookupModelForProvider:(NSString *)provider {
    NSString *model = YTMUSettingsString([@"lyricsLookupModel_" stringByAppendingString:provider ?: @""], @"");
    return [model stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (id<YTMULLMCompletionProvider>)lyricsLookupLLMProvider {
    NSString *name = YTMUSettingsString(@"lyricsLookupProvider", YTMULyricsLookupSameAsTranslation);
    if (!name.length || [name isEqualToString:YTMULyricsLookupSameAsTranslation]) return [self currentLLMCompletionProvider];
    if ([name isEqualToString:YTMUTranslationProviderGoogle]) return nil;
    id<YTMUTranslationProvider> provider = self.providers[name];
    if (![provider conformsToProtocol:@protocol(YTMULLMCompletionProvider)]) return nil;
    if (!YTMUTranslationProviderHasAPIKey(name)) return nil;
    NSString *model = [self lyricsLookupModelForProvider:name];
    if (!model.length || [model isEqualToString:[provider modelIdentifier]] ||
        ![provider respondsToSelector:@selector(completeWithSystemPrompt:userPrompt:expectJSONMode:model:completion:)]) {
        return (id<YTMULLMCompletionProvider>)provider;
    }
    YTMULLMModelBoundProvider *bound = [[YTMULLMModelBoundProvider alloc] init];
    bound.provider = (id<YTMULLMCompletionProvider, YTMUTranslationProvider>)provider;
    bound.model = model;
    return bound;
}

- (YTMUTranslationRequest *)requestWithLines:(NSArray<NSString *> *)lines
                                      title:(NSString *)title
                                     artist:(NSString *)artist
                                targetCode:(NSString *)targetCode {
    YTMUTranslationRequest *request = [[YTMUTranslationRequest alloc] init];
    request.title = title ?: @"";
    request.artists = artist.length ? @[artist] : @[];
    request.targetLanguageCode = targetCode ?: @"en";
    request.resolvedTargetLanguage = [YTMUPromptBuilder resolveLanguageName:request.targetLanguageCode];
    request.lines = lines ?: @[];
    return request;
}

- (BOOL)shouldFallbackPerLineForError:(NSError *)error lineCount:(NSUInteger)lineCount {
    if (lineCount > 8) return NO;
    // Only the model's own output problems are worth re-asking line by
    // line. Auth, rate limiting, a dead network, a truncated or blocked
    // answer would just fail up to eight more times.
    if (![error.domain isEqualToString:YTMUTranslationErrorDomain]) return NO;
    if (error.code == YTMUTranslationErrorParse || error.code == YTMUTranslationErrorLineCount) return YES;
    if (error.code != YTMUTranslationErrorUnknown) return NO;
    // localizedDescription is whatever the provider put into userInfo. The
    // providers now guarantee a string, but keep this boundary defensive: a
    // non-string here used to reach rangeOfString: and abort the process.
    id description = error.localizedDescription;
    NSString *message = [description isKindOfClass:[NSString class]] ? description : @"";
    NSRange range = [message rangeOfString:@"parse|json|line|length|number of lines"
                                   options:NSRegularExpressionSearch | NSCaseInsensitiveSearch];
    return range.location != NSNotFound;
}

// Reconcile a model-returned line count that's off by ≤1 with the
// expected source line count by scoring each candidate alignment
// against the source's blank pattern.
//
// Naïve "look at the edges" rules don't work when the song's source
// has a blank at BOTH ends (e.g. Hi Zen on LRCLib: leading and
// trailing silent intro/outro). In that case both candidates have
// blank edges and edge-only inspection guesses wrong half the time.
//
// Instead we build the two N-entry candidates (drop-leading,
// drop-trailing) and score each by: how many positions have the
// SAME blank-or-not status as the source at the same index. The
// candidate with the higher score wins; ties go to drop-trailing
// (models statistically drift toward appending an extra closing
// entry more often than prepending one). Deterministic and
// content-aware, so the song that worked yesterday works the same
// today.
//
// off-by-−1: pad an empty entry at the end. The most common cause
// is the model truncating its final entry; padding at the tail at
// worst leaves the last source line un-translated, never misaligned.
//
// Larger drift: bail.
- (nullable NSArray<NSString *> *)alignedTranslation:(NSArray<NSString *> *)translated
                                       toSourceLines:(NSArray<NSString *> *)source {
    if (translated.count == source.count) return translated;
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    BOOL (^isBlank)(id) = ^BOOL(id obj) {
        if (![obj isKindOfClass:[NSString class]]) return YES;
        return ![[(NSString *)obj stringByTrimmingCharactersInSet:ws] length];
    };

    if (translated.count == source.count + 1) {
        NSArray *dropLeading =
            [translated subarrayWithRange:NSMakeRange(1, translated.count - 1)];
        NSArray *dropTrailing =
            [translated subarrayWithRange:NSMakeRange(0, translated.count - 1)];

        NSUInteger scoreLeading = 0;
        NSUInteger scoreTrailing = 0;
        for (NSUInteger i = 0; i < source.count; i++) {
            BOOL srcBlank = isBlank(source[i]);
            if (srcBlank == isBlank(dropLeading[i])) scoreLeading++;
            if (srcBlank == isBlank(dropTrailing[i])) scoreTrailing++;
        }

        // Ties go to drop-trailing (see above).
        return scoreLeading > scoreTrailing ? dropLeading : dropTrailing;
    }
    if (translated.count + 1 == source.count) {
        NSMutableArray *padded = [translated mutableCopy];
        [padded addObject:@""];
        return padded;
    }
    return nil;
}

- (NSError *)lineCountErrorForTranslated:(NSArray<NSString *> *)translated expected:(NSUInteger)expected {
    return YTMUTranslatorError(YTMUTranslationErrorLineCount,
                               [NSString stringWithFormat:@"Translation returned %lu lines; expected %lu",
                                (unsigned long)translated.count,
                                (unsigned long)expected]);
}

// Only deterministic-looking failures are remembered: an unparseable or
// misaligned model output for this exact source usually repeats, and so
// does a safety refusal of this exact content, whereas network / HTTP /
// missing-key / truncation errors should be retried on the next play (the
// user may fix the key, the network may be back, the model may change).
- (BOOL)shouldRememberFailure:(NSError *)error {
    if (![error.domain isEqualToString:YTMUTranslationErrorDomain]) return NO;
    return error.code == YTMUTranslationErrorParse ||
           error.code == YTMUTranslationErrorLineCount ||
           error.code == YTMUTranslationErrorContentBlocked;
}

// The single automatic retry is only worth it when the next answer can
// differ: flaky model output, a 5xx, a connection that dropped mid-stream.
// A missing key, 401/403/429, a dead network, a truncated or blocked answer
// would fail identically — and the second round trip doubles the wait the
// user sees before the error.
- (BOOL)shouldRetryAfterError:(NSError *)error {
    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorTimedOut:
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorCannotFindHost:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorDNSLookupFailed:
            case NSURLErrorInternationalRoamingOff:
            case NSURLErrorDataNotAllowed:
            case NSURLErrorSecureConnectionFailed:
            case NSURLErrorServerCertificateUntrusted:
            case NSURLErrorServerCertificateHasBadDate:
            case NSURLErrorServerCertificateHasUnknownRoot:
            case NSURLErrorServerCertificateNotYetValid:
            case NSURLErrorClientCertificateRejected:
            case NSURLErrorClientCertificateRequired:
            case NSURLErrorCancelled:
            case NSURLErrorUnsupportedURL:
            case NSURLErrorBadURL:
            case NSURLErrorAppTransportSecurityRequiresSecureConnection:
                return NO;
            default:
                return YES;   // e.g. NSURLErrorNetworkConnectionLost mid-stream
        }
    }
    if (![error.domain isEqualToString:YTMUTranslationErrorDomain]) return NO;
    switch (error.code) {
        case YTMUTranslationErrorParse:
        case YTMUTranslationErrorLineCount:
        case YTMUTranslationErrorEmptyResponse:
            return YES;
        case YTMUTranslationErrorHTTPStatus: {
            NSNumber *status = error.userInfo[YTMUTranslationErrorHTTPStatusKey];
            // No status = a stream-level error event (overloaded, …): worth one more try.
            return ![status isKindOfClass:[NSNumber class]] || status.integerValue >= 500;
        }
        default:
            return NO;
    }
}

- (void)rememberFailure:(NSError *)error
               cacheKey:(NSString *)cacheKey
                videoId:(NSString *)videoId
               language:(NSString *)language
               provider:(id<YTMUTranslationProvider>)provider
                  lines:(NSArray<NSString *> *)lines {
    if (![self shouldRememberFailure:error]) return;
    YTMUTranslationCacheEntry *entry = [[YTMUTranslationCacheEntry alloc] init];
    entry.cacheKey = cacheKey;
    entry.strategyVersion = YTMUTranslationStrategyVersion;
    entry.videoId = videoId ?: @"";
    entry.targetLanguage = language ?: @"";
    entry.provider = [provider providerName] ?: @"";
    entry.model = [provider modelIdentifier] ?: @"";
    entry.sourceHash = [YTMUTranslationCache sourceHashForLines:lines];
    entry.lineCount = lines.count;
    entry.sourceLines = @[];
    entry.translatedLines = @[];
    entry.createdAt = [[NSDate date] timeIntervalSince1970];
    entry.failedAt = entry.createdAt;
    [[YTMUTranslationCache sharedCache] storeEntry:entry];
}

- (void)storeTranslatedLines:(NSArray<NSString *> *)translated
                    cacheKey:(NSString *)cacheKey
                     videoId:(NSString *)videoId
                    language:(NSString *)language
                    provider:(id<YTMUTranslationProvider>)provider
                       lines:(NSArray<NSString *> *)lines {
    YTMUTranslationCacheEntry *entry = [[YTMUTranslationCacheEntry alloc] init];
    entry.cacheKey = cacheKey;
    entry.strategyVersion = YTMUTranslationStrategyVersion;
    entry.videoId = videoId ?: @"";
    entry.targetLanguage = language ?: @"";
    entry.provider = [provider providerName] ?: @"";
    entry.model = [provider modelIdentifier] ?: @"";
    entry.sourceHash = [YTMUTranslationCache sourceHashForLines:lines];
    entry.lineCount = lines.count;
    entry.sourceLines = lines ?: @[];
    entry.translatedLines = translated ?: @[];
    entry.createdAt = [[NSDate date] timeIntervalSince1970];
    [[YTMUTranslationCache sharedCache] storeEntry:entry];
}

- (void)fallbackPerLineWithProvider:(id<YTMUTranslationProvider>)provider
                            request:(YTMUTranslationRequest *)request
                           cacheKey:(NSString *)cacheKey
                            videoId:(NSString *)videoId
                           language:(NSString *)language
                         firstError:(NSError *)firstError
                         completion:(void(^)(NSArray<NSString *> *_Nullable translatedLines, NSError *_Nullable error))completion {
    NSMutableArray *results = [NSMutableArray arrayWithCapacity:request.lines.count];
    for (NSUInteger i = 0; i < request.lines.count; i++) {
        [results addObject:@""];
    }

    __block NSError *lineError = nil;
    dispatch_group_t group = dispatch_group_create();
    [request.lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger idx, BOOL *stop) {
        dispatch_group_enter(group);
        YTMUTranslationRequest *lineRequest = [self requestWithLines:@[line]
                                                               title:request.title
                                                              artist:request.artists.firstObject
                                                          targetCode:request.targetLanguageCode];
        [provider translateRequest:lineRequest completion:^(NSArray<NSString *> *translated, NSError *error) {
            @synchronized (results) {
                if (error && !lineError) lineError = error;
                results[idx] = translated.firstObject ?: @"";
            }
            dispatch_group_leave(group);
        }];
    }];

    dispatch_group_notify(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (lineError) {
            YTMUTranslationLog(@"per-line fallback failed videoId=%@ provider=%@ error=%@",
                               videoId.length ? videoId : @"<empty>",
                               [provider providerName],
                               lineError.localizedDescription ?: @"<unknown>");
            NSError *finalError = firstError ?: lineError;
            [self rememberFailure:finalError cacheKey:cacheKey videoId:videoId language:language provider:provider lines:request.lines];
            YTMUCompleteOnMain(^{
                completion(nil, finalError);
            });
            return;
        }

        NSArray *translated = [results copy];
        YTMUTranslationLog(@"per-line fallback success videoId=%@ provider=%@ lines=%lu",
                           videoId.length ? videoId : @"<empty>",
                           [provider providerName],
                           (unsigned long)translated.count);
        [self storeTranslatedLines:translated
                          cacheKey:cacheKey
                           videoId:videoId
                          language:language
                          provider:provider
                             lines:request.lines];
        YTMUCompleteOnMain(^{
            completion(translated, nil);
        });
    });
}

// Blank and symbols-only lines (stanza breaks, YouTube Music's "♪") are not
// sent. Asked with them, qwen3.8-flash merged two lines of nagisa's "tide",
// filled the blank entry with the next line's translation and kept the count,
// so every line after it showed its neighbour's translation. Without them a
// merge can only leave a line untranslated; the break is shown to the model
// as an unnumbered blank line, and the lines left out get no translation.
- (void)translateLines:(NSArray<NSString *> *)lines
               videoId:(NSString *)videoId
                 title:(NSString *)title
                artist:(NSString *)artist
            completion:(void (^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion {
    NSMutableArray<NSString *> *sent = [NSMutableArray arrayWithCapacity:lines.count];
    NSMutableArray<NSNumber *> *positions = [NSMutableArray arrayWithCapacity:lines.count];
    NSMutableIndexSet *breaks = [NSMutableIndexSet indexSet];
    BOOL skippedSince = NO;
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = [lines[i] isKindOfClass:[NSString class]] ? lines[i] : @"";
        if ([YTMUPromptBuilder isSkippableLine:line]) { skippedSince = YES; continue; }
        if (skippedSince && sent.count) [breaks addIndex:sent.count];
        skippedSince = NO;
        [positions addObject:@(i)];
        [sent addObject:line];
    }
    if (sent.count == lines.count) {
        [self translateSentLines:lines breaksBefore:nil videoId:videoId title:title artist:artist completion:completion];
        return;
    }
    NSUInteger total = lines.count;
    void (^expand)(NSArray<NSString *> *, NSError *) = ^(NSArray<NSString *> *translated, NSError *error) {
        if (!translated) { completion(nil, error); return; }
        NSMutableArray<NSString *> *full = [NSMutableArray arrayWithCapacity:total];
        for (NSUInteger i = 0; i < total; i++) [full addObject:@""];
        [positions enumerateObjectsUsingBlock:^(NSNumber *position, NSUInteger i, BOOL *stop) {
            if (i < translated.count) full[position.unsignedIntegerValue] = translated[i];
        }];
        completion(full, nil);
    };
    if (!sent.count) {
        YTMUCompleteOnMain(^{ expand(@[], nil); });
        return;
    }
    [self translateSentLines:sent breaksBefore:breaks videoId:videoId title:title artist:artist completion:expand];
}

- (void)translateSentLines:(NSArray<NSString *> *)lines
              breaksBefore:(nullable NSIndexSet *)breaks
                   videoId:(NSString *)videoId
                     title:(NSString *)title
                    artist:(NSString *)artist
                completion:(void (^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion {
    if (!lines.count) {
        YTMUCompleteOnMain(^{ completion(@[], nil); });
        return;
    }

    NSString *providerName = YTMUSettingsString(@"translationProvider", YTMUTranslationProviderGoogle);
    id<YTMUTranslationProvider> provider = self.providers[providerName] ?: self.providers[YTMUTranslationProviderGoogle];
    if (!provider) {
        YTMUCompleteOnMain(^{
            completion(nil, YTMUTranslatorError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"Unknown provider: %@", providerName]));
        });
        return;
    }

    NSString *configuredTarget = YTMUSettingsString(@"translationTargetLang", @"auto");
    NSString *language = [YTMUPromptBuilder effectiveTargetCode:configuredTarget];
    NSString *model = [provider modelIdentifier] ?: @"";
    YTMUTranslationLog(@"request videoId=%@ provider=%@ model=%@ target=%@ lines=%lu",
                       videoId.length ? videoId : @"<empty>",
                       [provider providerName],
                       model.length ? model : @"<empty>",
                       language,
                       (unsigned long)lines.count);
    NSString *cacheKey = [YTMUTranslationCache keyForVideoId:videoId
                                                    language:language
                                                    provider:[provider providerName]
                                                       model:model
                                                       lines:lines];

    YTMUTranslationCacheEntry *cached = [[YTMUTranslationCache sharedCache] entryForKey:cacheKey];
    if (cached.translatedLines.count == lines.count && lines.count) {
        YTMUTranslationLog(@"cache hit videoId=%@ provider=%@ target=%@ lines=%lu",
                           videoId.length ? videoId : @"<empty>",
                           [provider providerName],
                           language,
                           (unsigned long)lines.count);
        YTMUCompleteOnMain(^{
            completion(cached.translatedLines, nil);
        });
        return;
    }
    if ([cached isRememberedFailure]) {
        YTMUTranslationLog(@"cache holds a recent failure videoId=%@ provider=%@ target=%@ — not retrying yet",
                           videoId.length ? videoId : @"<empty>",
                           [provider providerName],
                           language);
        YTMUCompleteOnMain(^{
            completion(nil, YTMUTranslatorError(YTMUTranslationErrorParse, @"Translation failed recently for this song; will retry later"));
        });
        return;
    }
    YTMUTranslationLog(@"cache miss videoId=%@ provider=%@ target=%@",
                       videoId.length ? videoId : @"<empty>",
                       [provider providerName],
                       language);

    YTMUTranslationRequest *request = [self requestWithLines:lines title:title artist:artist targetCode:language];
    request.breaksBefore = breaks;

    void (^handleFailure)(NSError *) = ^(NSError *error) {
        if ([self shouldFallbackPerLineForError:error lineCount:lines.count]) {
            // (the per-line path records the failure itself if it also fails)
            [self fallbackPerLineWithProvider:provider
                                      request:request
                                     cacheKey:cacheKey
                                      videoId:videoId
                                     language:language
                                   firstError:error
                                   completion:completion];
            return;
        }

        [self rememberFailure:error cacheKey:cacheKey videoId:videoId language:language provider:provider lines:lines];
        YTMUCompleteOnMain(^{
            completion(nil, error);
        });
    };

    // One attempt = ask the provider, accept an exact or ±1-aligned result.
    // Returns the aligned lines or nil (with `errorOut` filled).
    NSArray *(^alignedOrNil)(NSArray *, NSError *, NSError **, NSString *) = ^NSArray *(NSArray *translated, NSError *error, NSError **errorOut, NSString *attempt) {
        if (!error) {
            if (translated.count == lines.count) return translated;
            NSArray *candidate = [self alignedTranslation:translated toSourceLines:lines];
            if (candidate.count == lines.count) {
                YTMUTranslationLog(@"aligned line-count drift%@ videoId=%@ provider=%@ raw=%lu → %lu",
                                   attempt,
                                   videoId.length ? videoId : @"<empty>",
                                   [provider providerName],
                                   (unsigned long)translated.count,
                                   (unsigned long)candidate.count);
                return candidate;
            }
        }
        if (errorOut) *errorOut = error ?: [self lineCountErrorForTranslated:translated ?: @[] expected:lines.count];
        return nil;
    };
    void (^succeed)(NSArray *, NSString *) = ^(NSArray *aligned, NSString *attempt) {
        YTMUTranslationLog(@"provider%@ success videoId=%@ provider=%@ lines=%lu",
                           attempt,
                           videoId.length ? videoId : @"<empty>",
                           [provider providerName],
                           (unsigned long)aligned.count);
        [self storeTranslatedLines:aligned cacheKey:cacheKey videoId:videoId language:language provider:provider lines:lines];
        YTMUCompleteOnMain(^{ completion(aligned, nil); });
    };

    [provider translateRequest:request completion:^(NSArray<NSString *> *translated, NSError *error) {
        NSError *firstError = nil;
        NSArray *aligned = alignedOrNil(translated, error, &firstError, @"");
        if (aligned) { succeed(aligned, @""); return; }

        if (![self shouldRetryAfterError:firstError]) {
            YTMUTranslationLog(@"provider failed, not retrying videoId=%@ provider=%@ error=%@",
                               videoId.length ? videoId : @"<empty>",
                               [provider providerName],
                               firstError.localizedDescription ?: @"<unknown>");
            handleFailure(firstError);
            return;
        }
        YTMUTranslationLog(@"provider first attempt failed videoId=%@ provider=%@ error=%@",
                           videoId.length ? videoId : @"<empty>",
                           [provider providerName],
                           firstError.localizedDescription ?: @"<unknown>");
        [provider translateRequest:request completion:^(NSArray<NSString *> *retryTranslated, NSError *retryError) {
            NSError *finalError = nil;
            NSArray *retryAligned = alignedOrNil(retryTranslated, retryError, &finalError, @" on retry");
            if (retryAligned) { succeed(retryAligned, @" retry"); return; }

            YTMUTranslationLog(@"provider retry failed videoId=%@ provider=%@ error=%@",
                               videoId.length ? videoId : @"<empty>",
                               [provider providerName],
                               finalError.localizedDescription ?: @"<unknown>");
            handleFailure(finalError ?: firstError);
        }];
    }];
}

@end
