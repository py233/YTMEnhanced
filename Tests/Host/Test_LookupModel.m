// The lyrics lookup model: which LLM the title clean-up and the description
// extractor ask (-[YTMUTranslator lyricsLookupLLMProvider]), and that what
// one model answered is not served for another. Then the per-song and
// per-kind cache clearing behind the settings screen's menu.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "YTMUTestFakeLLM.h"
#import "YTMUTestFakeLyricsProvider.h"
#import "Translation/YTMUTranslator.h"
#import "Translation/YTMUTranslationTypes.h"
#import "Translation/YTMUTranslationCache.h"
#import "Translation/Providers/YTMUOpenCodeProvider.h"
#import "Lyrics/YTMULyricsManager.h"
#import "Lyrics/YTMULyricsCache.h"
#import "Lyrics/YTMULyricsTitleNormalizer.h"
#import "Lyrics/YTMULyricsDescriptionExtractor.h"
#import "Utils/YTMUPaths.h"

static NSString *LMJSON(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] encoding:NSUTF8StringEncoding];
}

static NSDictionary *LMBody(YTMUTestHTTPRequest *request) {
    id json = request.body.length ? [NSJSONSerialization JSONObjectWithData:request.body options:0 error:nil] : nil;
    return [json isKindOfClass:[NSDictionary class]] ? json : @{};
}

static NSString *LMHeader(YTMUTestHTTPRequest *request, NSString *name) {
    for (NSString *key in request.headers) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return request.headers[key];
    }
    return nil;
}

static NSString *LMComplete(id<YTMULLMCompletionProvider> llm) {
    __block NSString *text = nil; __block BOOL done = NO;
    [llm completeWithSystemPrompt:@"You are a connectivity probe." userPrompt:@"ping" expectJSONMode:NO
                       completion:^(NSString *t, NSError *e) { text = t; done = YES; }];
    YTMUTestWaitUntil(10, ^BOOL{ return done; });
    return text;
}

// Anthropic Messages and OpenCode's catalog: one canned answer per family.
static YTMUTestHTTPServer *LMGateway(void) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    __weak YTMUTestHTTPServer *weakServer = server;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        NSString *base = weakServer.baseURL;
        if ([req.path hasSuffix:@"/v1/models"]) {
            headers[@"Content-Type"] = @"application/json";
            NSDictionary *chat = @{@"id": @"hy4", @"type": @"chat", @"recommended_api": @"chat-completions",
                                   @"api": @{@"chat-completions": @{@"base_url": [base stringByAppendingString:@"/openai/v1"]}},
                                   @"capabilities": @{@"reasoning": @{@"supported": @NO}}, @"limit": @{@"output": @8192},
                                   @"cost": @{@"text": @{@"input": @{@"price": @0.8}, @"output": @{@"price": @3.2}}}};
            NSDictionary *messages = @{@"id": @"claude-x", @"type": @"chat", @"recommended_api": @"messages",
                                       @"api": @{@"messages": @{@"base_url": [base stringByAppendingString:@"/anthropic/v1"]}},
                                       @"capabilities": @{@"reasoning": @{@"supported": @NO}}, @"limit": @{@"output": @8192},
                                       @"cost": @{@"text": @{@"input": @{@"price": @1}, @"output": @{@"price": @5}}}};
            return [LMJSON(@{@"data": @[chat, messages]}) dataUsingEncoding:NSUTF8StringEncoding];
        }
        headers[@"Content-Type"] = @"text/event-stream";
        NSString *body;
        if ([req.path hasSuffix:@"/chat/completions"]) {
            body = [NSString stringWithFormat:@"data: %@\n\ndata: [DONE]\n\n",
                    LMJSON(@{@"choices": @[@{@"delta": @{@"content": @"OK"}, @"finish_reason": @"stop"}]})];
        } else if ([req.path hasSuffix:@"/messages"]) {
            body = [NSString stringWithFormat:@"event: content_block_delta\ndata: %@\n\nevent: message_delta\ndata: %@\n\n",
                    LMJSON(@{@"type": @"content_block_delta", @"delta": @{@"type": @"text_delta", @"text": @"OK"}}),
                    LMJSON(@{@"type": @"message_delta", @"delta": @{@"stop_reason": @"end_turn"}})];
        } else {
            *status = 404;
            body = @"";
        }
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    return server;
}

YTMU_TEST(LookupModel_sameAsTranslation_isTheTranslationProvider) {
    YTMUTranslator *translator = [[YTMUTranslator alloc] init];
    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    NSMutableDictionary *providers = [[translator valueForKey:@"providers"] mutableCopy];
    providers[@"fake"] = llm;
    [translator setValue:providers forKey:@"providers"];

    // Nothing set (every install before this setting existed) and the explicit default alike.
    YTMUTestSetSettings(@{@"translationProvider": @"fake"});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] == (id)llm, "an unset lookup must be the translation provider");
    YTMU_ASSERT_EQ_STR([translator lyricsLookupProviderName], @"fake");
    YTMUTestSetSettings(@{@"translationProvider": @"fake", @"lyricsLookupProvider": YTMULyricsLookupSameAsTranslation});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] == (id)llm, "same as translation must be the translation provider");

    // Google Translate has no chat completion: no AI lookup, as before.
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderGoogle});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] == nil, "Google Translate cannot look anything up");

    // A provider without its key, and a name this build does not know, are no lookup either.
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderGoogle, @"lyricsLookupProvider": YTMUTranslationProviderAnthropic});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] == nil, "a provider without a key must not be asked");
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderGoogle, @"lyricsLookupProvider": @"no-such-provider"});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] == nil, "an unknown provider must not be asked");
}

// The settings screen's rule when the translation provider changes: moving
// the translation from an AI to Google Translate keeps the lookup on that AI
// (key and model already there), so the user never has to enter the key
// again for the lookup. Then the translator really asks that AI.
YTMU_TEST(LookupModel_translationToGoogle_keepsTheLookupOnThePreviousAI) {
    NSString *same = YTMULyricsLookupSameAsTranslation;
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenCode, @"translationApiKey_opencode": @"k-oc"});
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderGoogle, same), YTMUTranslationProviderOpenCode);
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderGoogle, nil), YTMUTranslationProviderOpenCode);
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderGoogle, @""), YTMUTranslationProviderOpenCode);

    // A lookup the user pinned stays pinned; another AI as translation keeps "same as translation".
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderGoogle, YTMUTranslationProviderGemini), YTMUTranslationProviderGemini);
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderAnthropic, same), same);
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderGoogle, YTMUTranslationProviderOpenCode, same), same);
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderGoogle, YTMUTranslationProviderGoogle, same), same);

    // Without a saved key there is nothing to keep.
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderAnthropic});
    YTMU_ASSERT_EQ_STR(YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderAnthropic, YTMUTranslationProviderGoogle, same), same);

    // After the switch the lookup asks OpenCode with the key the translation had.
    YTMUTranslator *translator = [[YTMUTranslator alloc] init];
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenCode, @"translationApiKey_opencode": @"k-oc"});
    NSString *kept = YTMULyricsLookupProviderAfterTranslationSwitch(YTMUTranslationProviderOpenCode, YTMUTranslationProviderGoogle, same);
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderGoogle, @"translationApiKey_opencode": @"k-oc", @"lyricsLookupProvider": kept});
    YTMU_ASSERT([translator lyricsLookupLLMProvider] != nil, "the lookup must keep the AI the translation used");
    YTMU_ASSERT_EQ_STR([translator lyricsLookupProviderName], YTMUTranslationProviderOpenCode);
}

YTMU_TEST(LookupModel_anotherProvider_isAskedWithItsOwnKeyAndTheLookupModel) {
    YTMUTestHTTPServer *server = LMGateway();
    YTMUTranslator *translator = [[YTMUTranslator alloc] init];
    NSDictionary *base = @{@"YTMUltimateIsEnabled": @YES, @"translationDebugLogs": @NO,
                           @"translationProvider": YTMUTranslationProviderGoogle,
                           @"lyricsLookupProvider": YTMUTranslationProviderAnthropic,
                           @"translationApiKey_anthropic": @"lookup-key", @"translationBaseUrl_anthropic": server.baseURL,
                           @"translationModel_anthropic": @"claude-translate"};
    NSMutableDictionary *settings = [base mutableCopy];
    settings[@"lyricsLookupModel_anthropic"] = @"claude-lookup";
    YTMUTestSetSettings(settings);

    YTMU_ASSERT([translator currentLLMCompletionProvider] == nil, "translation stays on Google Translate");
    id<YTMULLMCompletionProvider> llm = [translator lyricsLookupLLMProvider];
    YTMU_ASSERT(llm != nil, "Anthropic with a key must be the lookup");
    YTMU_ASSERT_EQ_STR(YTMULLMModelIdentity(llm), @"anthropic:claude-lookup");
    YTMU_ASSERT_EQ_STR(LMComplete(llm), @"OK");
    YTMU_ASSERT_EQ_STR(LMBody(server.requests.lastObject)[@"model"], @"claude-lookup");
    YTMU_ASSERT_EQ_STR(LMHeader(server.requests.lastObject, @"x-api-key"), @"lookup-key");

    // No lookup model of its own: that provider's translation model.
    settings[@"lyricsLookupModel_anthropic"] = @"";
    YTMUTestSetSettings(settings);
    llm = [translator lyricsLookupLLMProvider];
    YTMU_ASSERT_EQ_STR(YTMULLMModelIdentity(llm), @"anthropic:claude-translate");
    YTMU_ASSERT_EQ_STR(LMComplete(llm), @"OK");
    YTMU_ASSERT_EQ_STR(LMBody(server.requests.lastObject)[@"model"], @"claude-translate");
    [server stop];
}

YTMU_TEST(LookupModel_openCode_routesTheLookupModelByItsOwnCatalogEntry) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = LMGateway();
    YTMUTranslator *translator = [[YTMUTranslator alloc] init];
    YTMUOpenCodeProvider *opencode = [translator valueForKey:@"providers"][YTMUTranslationProviderOpenCode];
    opencode.endpointBaseURL = server.baseURL;
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationDebugLogs": @NO,
                          @"translationProvider": YTMUTranslationProviderOpenCode,
                          @"translationApiKey_opencode": @"oc-key", @"translationModel_opencode": @"hy4",
                          @"translationOpenCodePlan": YTMUOpenCodePlanZen,
                          @"lyricsLookupProvider": YTMUTranslationProviderOpenCode,
                          @"lyricsLookupModel_opencode": @"claude-x"});

    // Translation: hy4 on Chat Completions.
    YTMU_ASSERT_EQ_STR(LMComplete([translator currentLLMCompletionProvider]), @"OK");
    YTMU_ASSERT([server.requests.lastObject.path hasSuffix:@"/openai/v1/chat/completions"], "translation path %@", server.requests.lastObject.path);
    YTMU_ASSERT_EQ_STR(LMBody(server.requests.lastObject)[@"model"], @"hy4");

    // Lookup: claude-x on Messages, the plan's key and headers.
    id<YTMULLMCompletionProvider> llm = [translator lyricsLookupLLMProvider];
    YTMU_ASSERT_EQ_STR(YTMULLMModelIdentity(llm), @"opencode:claude-x");
    YTMU_ASSERT_EQ_STR(LMComplete(llm), @"OK");
    YTMUTestHTTPRequest *last = server.requests.lastObject;
    YTMU_ASSERT([last.path hasSuffix:@"/anthropic/v1/messages"], "lookup path %@", last.path);
    YTMU_ASSERT_EQ_STR(LMBody(last)[@"model"], @"claude-x");
    YTMU_ASSERT(LMHeader(last, @"x-opencode-session").length > 0, "OpenCode session header missing");
    [server stop];
    [YTMUOpenCodeProvider resetCachesForTesting];
}

static YTMULyricsTitleNormalization *LMNormalize(YTMULyricsSearchInfo *info, YTMUTestFakeLLM *llm) {
    __block YTMULyricsTitleNormalization *got = nil; __block BOOL done = NO;
    [[YTMULyricsTitleNormalizer sharedNormalizer] normalizeForInfo:info provider:llm providerName:@"fake" requireRawMetadataMatch:YES
        completion:^(YTMULyricsTitleNormalization *r, NSError *e) { got = r; done = YES; }];
    YTMUTestWaitUntil(5, ^BOOL{ return done; });
    return got;
}

static YTMUTestFakeLLM *LMNamer(NSString *identity, NSString *title) {
    YTMUTestFakeLLM *llm = [[YTMUTestFakeLLM alloc] init];
    llm.modelIdentity = identity;
    llm.responseText = [NSString stringWithFormat:@"{\"title_primary\":\"%@\",\"title_alts\":[],\"artist_primary\":\"Someone\",\"artist_alts\":[],\"language\":\"en\",\"confidence\":0.9}", title];
    return llm;
}

YTMU_TEST(LookupModel_titleCleanUp_isCachedPerModel) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationDebugLogs": @NO});
    YTMULyricsTitleNormalizer *normalizer = [YTMULyricsTitleNormalizer sharedNormalizer];
    [normalizer clearCache];
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"lm-normalize", @"raw title (Official Video)", @"Channel");
    YTMUTestFakeLLM *first = LMNamer(@"fake:first", @"Asked First");
    YTMUTestFakeLLM *second = LMNamer(@"fake:second", @"Asked Second");

    YTMU_ASSERT_EQ_STR(LMNormalize(info, first).titleCandidates.firstObject, @"Asked First");
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return [normalizer cachedNormalizationForInfo:info requireRawMetadataMatch:YES model:@"fake:first"] != nil; }), "answer never reached disk");
    YTMU_ASSERT_EQ_STR(LMNormalize(info, first).titleCandidates.firstObject, @"Asked First");
    YTMU_ASSERT_EQ_INT(first.callCount, 1);

    // Another model asks again instead of reading the first one's answer.
    YTMU_ASSERT([normalizer cachedNormalizationForInfo:info requireRawMetadataMatch:YES model:@"fake:second"] == nil, "another model's answer was served");
    YTMU_ASSERT_EQ_STR(LMNormalize(info, second).titleCandidates.firstObject, @"Asked Second");
    YTMU_ASSERT_EQ_INT(second.callCount, 1);
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return [[normalizer cachedNormalizationForInfo:info requireRawMetadataMatch:YES model:nil].titleCandidates.firstObject isEqualToString:@"Asked Second"]; }), "second answer not stored");

    // An answer stored before models were recorded is served to any model.
    YTMUTestFakeLLM *anonymous = LMNamer(@"", @"Unrecorded");
    YTMULyricsSearchInfo *legacy = YTMUTestInfo(@"lm-normalize-legacy", @"legacy title", @"Channel");
    YTMU_ASSERT_EQ_STR(LMNormalize(legacy, anonymous).titleCandidates.firstObject, @"Unrecorded");
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return [normalizer cachedNormalizationForInfo:legacy requireRawMetadataMatch:YES model:@"fake:any"] != nil; }), "an unrecorded model's answer must be served");
    YTMU_ASSERT_EQ_STR(LMNormalize(legacy, second).titleCandidates.firstObject, @"Unrecorded");
    YTMU_ASSERT_EQ_INT(second.callCount, 1);
    [normalizer clearCache];
}

static NSString *LMDescription(void) {
    NSMutableString *d = [NSMutableString string];
    [d appendString:@"Official audio. Credits: music by A, words by B. Thanks for listening!\n"];
    [d appendString:@"Follow us everywhere, links in the channel. This line is filler so the block is long enough.\n"];
    [d appendString:@"More filler text to clear the minimum description length threshold used by the extractor.\n\n"];
    [d appendString:@"Lyrics:\nfirst line of the song\nsecond line of the song\nthird line of the song\n"];
    return d;
}

YTMU_TEST(LookupModel_descriptionLyrics_areCachedPerModel) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationDebugLogs": @NO});
    YTMULyricsDescriptionExtractor *extractor = [YTMULyricsDescriptionExtractor sharedExtractor];
    [extractor clearCache];
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"lm-extract", @"T", @"A");
    info.shortDescription = LMDescription();
    NSString *answer = @"{\"has_lyrics\":true,\"source_lyrics\":\"first line of the song\\nsecond line of the song\\nthird line of the song\",\"language\":\"en\",\"confidence\":0.8}";
    YTMUTestFakeLLM *first = [[YTMUTestFakeLLM alloc] init]; first.modelIdentity = @"fake:first"; first.responseText = answer;
    YTMUTestFakeLLM *second = [[YTMUTestFakeLLM alloc] init]; second.modelIdentity = @"fake:second"; second.responseText = answer;
    __block NSUInteger finished = 0;
    void (^extract)(YTMUTestFakeLLM *) = ^(YTMUTestFakeLLM *llm) {
        NSUInteger before = finished;
        [extractor extractForInfo:info provider:llm providerName:@"fake" completion:^(YTMULyricsDescriptionExtraction *e, NSError *err) { finished++; }];
        YTMUTestWaitUntil(5, ^BOOL{ return finished > before; });
    };
    extract(first);
    YTMU_ASSERT(YTMUTestWaitUntil(3, ^BOOL{ return [extractor cachedExtractionForInfo:info model:@"fake:first"].sourceLines.count == 3; }), "first answer not stored");
    extract(first);
    YTMU_ASSERT_EQ_INT(first.callCount, 1);
    YTMU_ASSERT([extractor cachedExtractionForInfo:info model:@"fake:second"] == nil, "another model's answer was served");
    extract(second);
    YTMU_ASSERT_EQ_INT(second.callCount, 1);
    [extractor clearCache];
}

#pragma mark - Clearing caches

static YTMULyricsResult *LMResult(NSString *source) {
    return YTMUTestSyncedResult(source, @"Song", @"Artist", 4);
}

YTMU_TEST(ClearCache_oneSong_dropsItsLyricsUnderEveryTitle_andNothingElse) {
    YTMULyricsCache *cache = [YTMULyricsCache sharedCache];
    [cache clearAll];
    YTMULyricsSearchInfo *raw = YTMUTestInfo(@"lm-song-a", @"Song (Official Video)", @"Channel");
    YTMULyricsSearchInfo *repass = YTMUTestInfo(@"lm-song-a", @"Song", @"Artist");
    YTMULyricsSearchInfo *other = YTMUTestInfo(@"lm-song-b", @"Song (Official Video)", @"Channel");
    NSString *rawKey = [YTMULyricsCache cacheKeyForInfo:raw source:@"SrcOne"];
    NSString *repassKey = [YTMULyricsCache cacheKeyForInfo:repass source:@"SrcTwo"];
    NSString *otherKey = [YTMULyricsCache cacheKeyForInfo:other source:@"SrcOne"];
    [cache storeResult:LMResult(@"SrcOne") forKey:rawKey];
    [cache storeResult:LMResult(@"SrcTwo") forKey:repassKey];
    [cache storeResult:LMResult(@"SrcOne") forKey:otherKey];

    // The re-pass key is found through the per-video index, not the keys given.
    YTMU_ASSERT_EQ_INT([cache removeEntriesForVideoId:@"lm-song-a" keys:@[]], 2);
    YTMU_ASSERT([cache resultForKey:rawKey] == nil, "the raw title's lyrics survived");
    YTMU_ASSERT([cache resultForKey:repassKey] == nil, "the re-pass title's lyrics survived");
    YTMU_ASSERT([cache resultForKey:otherKey] != nil, "another song's lyrics went too");

    // Entries stored before the index existed go through the keys given.
    [[NSFileManager defaultManager] removeItemAtPath:YTMUCachesSubdirectory(@"LyricsIndex") error:nil];
    YTMU_ASSERT_EQ_INT([cache removeEntriesForVideoId:@"lm-song-b" keys:@[otherKey]], 1);
    YTMU_ASSERT([cache resultForKey:otherKey] == nil, "an unindexed entry survived");
    [cache clearAll];
}

static YTMUTranslationCacheEntry *LMEntry(NSString *videoId, NSString *language, BOOL failed) {
    NSArray *lines = @[@"one", @"two"];
    YTMUTranslationCacheEntry *entry = [[YTMUTranslationCacheEntry alloc] init];
    entry.cacheKey = [YTMUTranslationCache keyForVideoId:videoId language:language provider:@"fake" model:@"m" lines:lines];
    entry.videoId = videoId; entry.targetLanguage = language; entry.provider = @"fake"; entry.model = @"m";
    entry.sourceHash = [YTMUTranslationCache sourceHashForLines:lines];
    entry.lineCount = lines.count; entry.sourceLines = lines;
    entry.translatedLines = failed ? @[] : @[@"uno", @"dos"];
    entry.failedAt = failed ? [[NSDate date] timeIntervalSince1970] : 0;
    return entry;
}

YTMU_TEST(ClearCache_translations_oneSong_orOnlyTheFailures) {
    YTMUTranslationCache *cache = [YTMUTranslationCache sharedCache];
    [cache clearAll];
    YTMUTranslationCacheEntry *songEs = LMEntry(@"lm-tr-a", @"es", NO);
    YTMUTranslationCacheEntry *songFr = LMEntry(@"lm-tr-a", @"fr", NO);
    YTMUTranslationCacheEntry *kept = LMEntry(@"lm-tr-b", @"es", NO);
    YTMUTranslationCacheEntry *failed = LMEntry(@"lm-tr-c", @"es", YES);
    for (YTMUTranslationCacheEntry *e in @[songEs, songFr, kept, failed]) [cache storeEntry:e];

    YTMU_ASSERT_EQ_INT([cache removeEntriesForVideoId:@"lm-tr-a"], 2);
    YTMU_ASSERT([cache entryForKey:songEs.cacheKey] == nil && [cache entryForKey:songFr.cacheKey] == nil, "the song's translations survived");
    YTMU_ASSERT([cache entryForKey:kept.cacheKey] != nil, "another song's translation went too");

    YTMU_ASSERT_EQ_INT([cache removeRememberedFailures], 1);
    YTMU_ASSERT([cache entryForKey:failed.cacheKey] == nil, "the remembered failure survived");
    YTMU_ASSERT([cache entryForKey:kept.cacheKey] != nil, "a good translation went with the failures");
    [cache clearAll];
}

YTMU_TEST(ClearCache_thisSong_forgetsItAndLooksItUpAgain) {
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"syncedLyricsEnabled": @YES, @"lyricsTranslationEnabled": @NO,
                          @"lyricsRomanization": @NO, @"lyricsPreferredSource": @"auto", @"lyricsShowInexact": @YES,
                          @"translationProvider": @"google-translate", @"translationDebugLogs": @NO});
    YTMUTestFakeLyricsProvider *provider = [[YTMUTestFakeLyricsProvider alloc] initWithName:@"LMForget"];
    provider.result = YTMUTestSyncedResult(@"LMForget", @"Song", @"Artist", 6);
    YTMULyricsManager *m = [YTMULyricsManager sharedManager];
    [m clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
    [m setValue:@[provider] forKey:@"providers"];
    YTMULyricsSearchInfo *info = YTMUTestInfo(@"lm-forget", @"Song", @"Artist");

    BOOL (^settled)(void) = ^BOOL{ return m.state == YTMULyricsFetchStateDone || m.state == YTMULyricsFetchStateError; };
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5, settled), "first lookup never finished");
    NSUInteger asked = provider.searchCount;
    YTMU_ASSERT(asked >= 1, "the source was never asked");

    // Played again: the stored answer, no new request.
    [m refreshWithInfo:info];
    YTMU_ASSERT(YTMUTestWaitUntil(5, settled), "second lookup never finished");
    YTMU_ASSERT_EQ_INT(provider.searchCount, asked);

    __block BOOL done = NO; __block NSUInteger removed = 0; __block BOOL hadSong = NO;
    [m forgetCurrentSongWithCompletion:^(NSUInteger n, BOOL had) { removed = n; hadSong = had; done = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return done; }), "forgetting never finished");
    YTMU_ASSERT(hadSong && removed >= 1, "nothing was removed (hadSong=%d removed=%lu)", hadSong, (unsigned long)removed);
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return provider.searchCount > asked && settled(); }), "the song was not looked up again");
    YTMU_ASSERT(m.currentResult.hasText, "nothing shown after looking it up again");
    [m clearCurrent];
    [[YTMULyricsCache sharedCache] clearAll];
}
