// The settings screen's model lists: what each provider's `/models` is
// asked with (key in a header, never the URL; the base URL shapes each
// provider accepts), what comes back (prices where the list has them,
// models that cannot translate left out), OpenCode Zen answering a key
// with only the models its workspace enabled, and a configured model the
// list no longer offers being kept rather than dropped.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "Translation/YTMUModelList.h"
#import "Translation/YTMUTranslationTypes.h"
#import "Translation/Providers/YTMUOpenCodeProvider.h"
#import "Utils/NSBundle+YTMU.h"
#import "Utils/YTMUSettings.h"

static NSString *MLHeader(YTMUTestHTTPRequest *request, NSString *name) {
    for (NSString *key in request.headers) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return request.headers[key];
    }
    return nil;
}

static NSData *MLJSON(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
}

static NSDictionary *MLOpenCodeEntry(NSString *identifier, NSString *type, NSString *family, NSString *base, NSNumber *input, NSNumber *output) {
    return @{
        @"id": identifier,
        @"type": type,
        @"recommended_api": family,
        @"api": @{family: @{@"base_url": base}},
        @"cost": @{@"text": @{@"input": @{@"price": input}, @"output": @{@"price": output}}},
    };
}

// Fetches through the settings-driven entry point and waits.
static YTMULLMModelList *MLFetch(NSString *provider, NSError **outError) {
    __block YTMULLMModelList *list = nil; __block NSError *error = nil; __block BOOL done = NO;
    YTMULLMFetchModelList(provider, ^(YTMULLMModelList *l, NSError *e) { list = l; error = e; done = YES; });
    if (!YTMUTestWaitUntil(10, ^BOOL{ return done; })) {
        if (outError) *outError = [NSError errorWithDomain:@"test" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"timed out"}];
        return nil;
    }
    if (outError) *outError = error;
    return list;
}

static YTMULLMModelList *MLFetchOpenCode(YTMUOpenCodeProvider *provider, NSError **outError) {
    __block YTMULLMModelList *list = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider fetchModelListWithCompletion:^(YTMULLMModelList *l, NSError *e) { list = l; error = e; done = YES; }];
    if (!YTMUTestWaitUntil(10, ^BOOL{ return done; })) return nil;
    if (outError) *outError = error;
    return list;
}

YTMU_TEST(ModelList_openAICompatibleList_readsOpenRouterAndOpenCodePrices_andDropsNonChatModels) {
    NSDictionary *json = @{@"object": @"list", @"data": @[
        @{@"id": @"gpt-x", @"object": @"model", @"owned_by": @"openai"},
        // OpenRouter: USD per token, as strings.
        @{@"id": @"vendor/router-x", @"pricing": @{@"prompt": @"0.0000025", @"completion": @"0.00001"}},
        // OpenCode: USD per million tokens.
        MLOpenCodeEntry(@"oc-x", @"chat", @"chat-completions", @"https://opencode.ai/zen/openai/v1", @0.834, @2.501),
        MLOpenCodeEntry(@"free-x", @"chat", @"chat-completions", @"https://opencode.ai/zen/openai/v1", @0, @0),
        MLOpenCodeEntry(@"embed-x", @"embedding", @"embeddings", @"https://opencode.ai/zen/openai/v1", @0.02, @0),
        @{@"id": @"lmstudio-embed", @"type": @"embeddings"},
        @{@"id": @"broken-price", @"pricing": @{@"prompt": @"n/a", @"completion": @"-1"}},
        @{@"object": @"model"},
        @"not a model",
    ]};
    NSArray<YTMULLMModelOption *> *options = YTMULLMParseOpenAIModelList(json, NO);
    YTMULLMModelList *list = [[YTMULLMModelList alloc] initWithModels:options source:YTMULLMModelListSourceServer];
    YTMU_ASSERT(([list.identifiers isEqualToArray:@[@"broken-price", @"free-x", @"gpt-x", @"oc-x", @"vendor/router-x"]]), "ids: %@", list.identifiers);
    YTMU_ASSERT_EQ_STR([[list modelWithIdentifier:@"vendor/router-x"] priceLabel], @"$2.50 / $10.00");
    YTMU_ASSERT_EQ_STR([[list modelWithIdentifier:@"oc-x"] priceLabel], @"$0.834 / $2.501");
    YTMU_ASSERT_EQ_STR([[list modelWithIdentifier:@"free-x"] priceLabel], YTMULocalized(@"MODEL_LIST_PRICE_FREE", @"__missing__"));
    YTMU_ASSERT([list modelWithIdentifier:@"gpt-x"].priceLabel == nil, "OpenAI's own list has no prices");
    YTMU_ASSERT([list modelWithIdentifier:@"broken-price"].priceLabel == nil, "an unreadable price is no price");
    YTMU_ASSERT([list hasPrices], "some models carry prices");

    // On OpenCode's gateway the free models are only for its own apps.
    NSArray *openCode = [YTMULLMParseOpenAIModelList(json, YES) valueForKey:@"identifier"];
    YTMU_ASSERT(![openCode containsObject:@"free-x"] && [openCode containsObject:@"oc-x"], "opencode.ai list: %@", openCode);

    YTMU_ASSERT_EQ_INT(YTMULLMParseOpenAIModelList(@{@"data": @"nope"}, NO).count, 0);
    YTMU_ASSERT_EQ_INT(YTMULLMParseOpenAIModelList(@[], NO).count, 0);
    YTMU_ASSERT_EQ_INT(YTMULLMParseOpenAIModelList(nil, NO).count, 0);
}

YTMU_TEST(ModelList_anthropicAndGeminiLists_haveNoPrices_andGeminiKeepsOnlyTextModels) {
    NSArray *anthropic = [YTMULLMParseAnthropicModelList(@{@"data": @[
        @{@"id": @"claude-haiku-x", @"type": @"model", @"display_name": @"Claude Haiku X"},
        @{@"id": @"claude-sonnet-x", @"type": @"model"},
        @{@"type": @"model"},
    ], @"has_more": @NO}) valueForKey:@"identifier"];
    YTMU_ASSERT(([anthropic isEqualToArray:@[@"claude-haiku-x", @"claude-sonnet-x"]]), "anthropic: %@", anthropic);

    NSArray *gen = @[@"generateContent", @"countTokens"];
    NSArray<YTMULLMModelOption *> *gemini = YTMULLMParseGeminiModelList(@{@"models": @[
        @{@"name": @"models/gemini-x-flash", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemini-x-pro", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemini-x-flash-preview-tts", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemini-x-flash-image", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemini-x-flash-image-preview", @"supportedGenerationMethods": gen},
        @{@"name": @"models/imagen-x", @"supportedGenerationMethods": @[@"predict"]},
        @{@"name": @"models/veo-x", @"supportedGenerationMethods": gen},
        @{@"name": @"models/aqa", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemini-embedding-x", @"supportedGenerationMethods": @[@"embedContent"]},
        @{@"name": @"models/text-embedding-x", @"supportedGenerationMethods": gen},
        @{@"name": @"models/gemma-x-it", @"supportedGenerationMethods": gen},
    ]});
    NSArray *ids = [[[YTMULLMModelList alloc] initWithModels:gemini source:YTMULLMModelListSourceAPIKey] identifiers];
    YTMU_ASSERT(([ids isEqualToArray:@[@"gemini-x-flash", @"gemini-x-pro", @"gemma-x-it"]]), "gemini: %@", ids);
    for (YTMULLMModelOption *option in gemini) YTMU_ASSERT(![option hasPrice], "gemini has no prices");
}

YTMU_TEST(ModelList_urlsFollowTheBaseURLShapesEachProviderAccepts) {
    YTMU_ASSERT_EQ_STR(YTMULLMOpenAIModelsURL(@""), @"https://api.openai.com/v1/models");
    YTMU_ASSERT_EQ_STR(YTMULLMOpenAIModelsURL(@"https://relay.example/v1/"), @"https://relay.example/v1/models");
    YTMU_ASSERT_EQ_STR(YTMULLMOpenAIModelsURL(@"https://relay.example/v1/chat/completions"), @"https://relay.example/v1/models");
    YTMU_ASSERT_EQ_STR(YTMULLMOpenAIModelsURL(@" https://relay.example/v1/responses "), @"https://relay.example/v1/models");

    YTMU_ASSERT_EQ_STR(YTMULLMAnthropicModelsURL(nil), @"https://api.anthropic.com/v1/models?limit=1000");
    YTMU_ASSERT_EQ_STR(YTMULLMAnthropicModelsURL(@"https://gw.example"), @"https://gw.example/v1/models?limit=1000");
    YTMU_ASSERT_EQ_STR(YTMULLMAnthropicModelsURL(@"https://gw.example/anthropic/v1/"), @"https://gw.example/anthropic/v1/models?limit=1000");
    YTMU_ASSERT_EQ_STR(YTMULLMAnthropicModelsURL(@"https://gw.example/anthropic/v1/messages"), @"https://gw.example/anthropic/v1/models?limit=1000");

    YTMU_ASSERT_EQ_STR(YTMULLMGeminiModelsURL(@""), @"https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000");
    YTMU_ASSERT_EQ_STR(YTMULLMGeminiModelsURL(@"https://gw.example/v1beta/"), @"https://gw.example/v1beta/models?pageSize=1000");
}

YTMU_TEST(ModelList_fetch_sendsTheKeyInAHeader_andNeverWithoutOne) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        if ([req.path hasPrefix:@"/v1beta/models"]) {
            return MLJSON(@{@"models": @[@{@"name": @"models/gemini-x", @"supportedGenerationMethods": @[@"generateContent"]}]});
        }
        if ([req.path hasPrefix:@"/anthropic/v1/models"]) return MLJSON(@{@"data": @[@{@"id": @"claude-x"}], @"has_more": @NO});
        if ([req.path hasPrefix:@"/openai/v1/models"]) return MLJSON(@{@"data": @[@{@"id": @"gpt-x"}, @{@"id": @"gpt-y"}]});
        *status = 404;
        return MLJSON(@{});
    };
    YTMUTestSetSettings(@{
        @"translationApiKey_gemini": @"gem-key",
        @"translationBaseUrl_gemini": server.baseURL,
        @"translationApiKey_anthropic": @"ant-key",
        @"translationBaseUrl_anthropic": [server.baseURL stringByAppendingString:@"/anthropic/v1/messages"],
        @"translationApiKey_openai-compatible": @"oai-key",
        @"translationBaseUrl": [server.baseURL stringByAppendingString:@"/openai/v1/chat/completions"],
        @"translationModel_gemini": @"gemini-old",
    });

    NSError *error = nil;
    YTMULLMModelList *gemini = MLFetch(YTMUTranslationProviderGemini, &error);
    YTMU_ASSERT(error == nil && [gemini.identifiers isEqualToArray:@[@"gemini-x"]], "gemini: %@ %@", gemini.identifiers, error);
    YTMU_ASSERT(gemini.source == YTMULLMModelListSourceAPIKey, "gemini source");
    YTMUTestHTTPRequest *request = server.requests.lastObject;
    YTMU_ASSERT_EQ_STR(request.path, @"/v1beta/models?pageSize=1000");
    YTMU_ASSERT_EQ_STR(MLHeader(request, @"x-goog-api-key"), @"gem-key");
    YTMU_ASSERT(![request.path containsString:@"gem-key"], "the key must not be in the URL");

    YTMULLMModelList *anthropic = MLFetch(YTMUTranslationProviderAnthropic, &error);
    YTMU_ASSERT(error == nil && [anthropic.identifiers isEqualToArray:@[@"claude-x"]], "anthropic: %@ %@", anthropic.identifiers, error);
    request = server.requests.lastObject;
    YTMU_ASSERT_EQ_STR(request.path, @"/anthropic/v1/models?limit=1000");
    YTMU_ASSERT_EQ_STR(MLHeader(request, @"x-api-key"), @"ant-key");
    YTMU_ASSERT_EQ_STR(MLHeader(request, @"anthropic-version"), @"2023-06-01");

    YTMULLMModelList *openAI = MLFetch(YTMUTranslationProviderOpenAI, &error);
    YTMU_ASSERT(error == nil && [openAI.identifiers isEqualToArray:(@[@"gpt-x", @"gpt-y"])], "openai: %@ %@", openAI.identifiers, error);
    YTMU_ASSERT(openAI.source == YTMULLMModelListSourceServer, "openai source");
    request = server.requests.lastObject;
    YTMU_ASSERT_EQ_STR(request.path, @"/openai/v1/models");
    YTMU_ASSERT_EQ_STR(MLHeader(request, @"Authorization"), @"Bearer oai-key");

    // Fetching never touches the configured model.
    YTMU_ASSERT_EQ_STR(YTMUSettingsString(@"translationModel_gemini", @""), @"gemini-old");

    // No key: no request, and a clear error.
    NSUInteger before = server.requests.count;
    YTMUTestSetSettings(@{@"translationBaseUrl_gemini": server.baseURL});
    YTMULLMModelList *none = MLFetch(YTMUTranslationProviderGemini, &error);
    YTMU_ASSERT(none == nil && error.code == YTMUTranslationErrorMissingAPIKey, "missing key: %@", error);
    YTMU_ASSERT_EQ_INT(server.requests.count, before);

    // A refused key reads as the provider's own answer.
    server.responder = nil;
    [server setJSONResponse:@{@"error": @{@"message": @"invalid x-api-key"}} status:401];
    YTMUTestSetSettings(@{@"translationApiKey_anthropic": @"bad", @"translationBaseUrl_anthropic": server.baseURL});
    YTMULLMModelList *refused = MLFetch(YTMUTranslationProviderAnthropic, &error);
    YTMU_ASSERT(refused == nil && [error.userInfo[YTMUTranslationErrorHTTPStatusKey] integerValue] == 401, "401: %@", error);
    YTMU_ASSERT([error.localizedDescription containsString:@"invalid x-api-key"], "401 text: %@", error.localizedDescription);
    [server stop];
}

YTMU_TEST(ModelList_openCodeZenWithAKey_listsOnlyTheWorkspacesModels_withPrices) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    __weak YTMUTestHTTPServer *weakServer = server;
    // Like the real gateway: the public catalog
    // without a key, only the workspace's enabled models with one.
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        headers[@"Content-Type"] = @"application/json";
        NSString *openai = [weakServer.baseURL stringByAppendingString:@"/openai/v1"];
        NSString *anthropic = [weakServer.baseURL stringByAppendingString:@"/anthropic/v1"];
        NSDictionary *cheap = MLOpenCodeEntry(@"cheap-x", @"chat", @"responses", openai, @0.1, @0.5);
        NSDictionary *flash = MLOpenCodeEntry(@"flash-x", @"chat", @"chat-completions", openai, @0.15, @0.6);
        NSDictionary *pricey = MLOpenCodeEntry(@"pricey-x", @"chat", @"messages", anthropic, @15, @75);
        NSDictionary *free = MLOpenCodeEntry(@"free-x", @"chat", @"chat-completions", openai, @0, @0);
        NSDictionary *embed = MLOpenCodeEntry(@"embed-x", @"embedding", @"embeddings", openai, @0.02, @0);
        if ([req.path hasSuffix:@"/v1/models"]) {
            NSString *auth = MLHeader(req, @"Authorization");
            if (!auth) return MLJSON(@{@"object": @"list", @"data": @[cheap, flash, pricey, free, embed]});
            if (![auth isEqualToString:@"Bearer oc-key"]) { *status = 401; return MLJSON(@{@"error": @{@"message": @"Invalid API key"}}); }
            return MLJSON(@{@"object": @"list", @"data": @[cheap, flash, free, embed]});
        }
        headers[@"Content-Type"] = @"text/event-stream";
        NSString *delta = [[NSString alloc] initWithData:MLJSON(@{@"type": @"content_block_delta", @"delta": @{@"type": @"text_delta", @"text": @"OK"}}) encoding:NSUTF8StringEncoding];
        NSString *stop = [[NSString alloc] initWithData:MLJSON(@{@"type": @"message_delta", @"delta": @{@"stop_reason": @"end_turn"}}) encoding:NSUTF8StringEncoding];
        return [[NSString stringWithFormat:@"event: content_block_delta\ndata: %@\n\nevent: message_delta\ndata: %@\n\n", delta, stop] dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUOpenCodeProvider *provider = [[YTMUOpenCodeProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    YTMUTestSetSettings(@{
        @"translationProvider": YTMUTranslationProviderOpenCode,
        @"translationApiKey_opencode": @"oc-key",
        @"translationOpenCodePlan": YTMUOpenCodePlanZen,
        @"translationModel_opencode": @"pricey-x",
    });

    NSError *error = nil;
    YTMULLMModelList *list = MLFetchOpenCode(provider, &error);
    YTMU_ASSERT(error == nil && ([list.identifiers isEqualToArray:@[@"cheap-x", @"flash-x"]]), "zen list: %@ %@", list.identifiers, error);
    YTMU_ASSERT(list.source == YTMULLMModelListSourceOpenCodeWorkspace, "zen + key is the workspace's list");
    YTMU_ASSERT_EQ_STR([[list modelWithIdentifier:@"cheap-x"] priceLabel], @"$0.10 / $0.50");
    YTMU_ASSERT_EQ_STR([[list modelWithIdentifier:@"flash-x"] priceLabel], @"$0.15 / $0.60");
    YTMUTestHTTPRequest *request = server.requests.lastObject;
    YTMU_ASSERT_EQ_STR(MLHeader(request, @"Authorization"), @"Bearer oc-key");
    YTMU_ASSERT([MLHeader(request, @"x-opencode-session") hasPrefix:@"ses_"], "session header on a keyed request");
    YTMU_ASSERT([MLHeader(request, @"User-Agent") hasPrefix:@"YTMEnhanced/"], "client user agent");

    // The configured model was switched off in the console: the list says
    // so, the setting stays.
    YTMU_ASSERT_EQ_STR([list unavailableSelection:@"pricey-x"], @"pricey-x");
    YTMU_ASSERT([list unavailableSelection:@"cheap-x"] == nil, "an offered model is not unavailable");
    YTMU_ASSERT([list unavailableSelection:@"  "] == nil, "nothing configured is nothing missing");
    YTMU_ASSERT_EQ_STR(YTMUSettingsString(@"translationModel_opencode", @""), @"pricey-x");

    // The keyed subset is the picker's alone: routing still knows every
    // model of the plan, so the configured one is still sent where it
    // belongs (here the Messages API).
    __block NSString *text = nil; __block BOOL done = NO;
    [provider completeWithSystemPrompt:@"probe" userPrompt:@"ping" expectJSONMode:NO completion:^(NSString *t, NSError *e) { text = t; done = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^BOOL{ return done; }), "completion never came");
    YTMU_ASSERT_EQ_STR(text, @"OK");
    YTMU_ASSERT([server.requests.lastObject.path hasSuffix:@"/anthropic/v1/messages"], "routed to %@", server.requests.lastObject.path);

    // Go with a key: the plan's list. No key: the public catalog, asked
    // without an Authorization header (an empty Bearer is a 401 there).
    YTMUTestSetSettings(@{@"translationApiKey_opencode": @"oc-key", @"translationOpenCodePlan": YTMUOpenCodePlanGo});
    list = MLFetchOpenCode(provider, &error);
    YTMU_ASSERT(list.source == YTMULLMModelListSourceOpenCodeGo, "go source");
    YTMUTestSetSettings(@{@"translationOpenCodePlan": YTMUOpenCodePlanZen});
    list = MLFetchOpenCode(provider, &error);
    YTMU_ASSERT(error == nil && ([list.identifiers isEqualToArray:@[@"cheap-x", @"flash-x", @"pricey-x"]]), "public list: %@ %@", list.identifiers, error);
    YTMU_ASSERT(list.source == YTMULLMModelListSourceOpenCodeCatalog, "no key is the public catalog");
    YTMU_ASSERT(MLHeader(server.requests.lastObject, @"Authorization") == nil, "no key, no Authorization header");

    // A wrong key is an error, not a silently unfiltered list.
    YTMUTestSetSettings(@{@"translationApiKey_opencode": @"wrong", @"translationOpenCodePlan": YTMUOpenCodePlanZen});
    list = MLFetchOpenCode(provider, &error);
    YTMU_ASSERT(list == nil && [error.userInfo[YTMUTranslationErrorHTTPStatusKey] integerValue] == 401, "wrong key: %@", error);
    [server stop];
}

YTMU_TEST(ModelList_footerSaysWhoseModelsTheseAre_andWhatThePricesMean) {
    YTMULLMModelOption *priced = [[YTMULLMModelOption alloc] initWithIdentifier:@"a" inputPrice:@1 outputPrice:@2];
    YTMULLMModelOption *plain = [[YTMULLMModelOption alloc] initWithIdentifier:@"b" inputPrice:nil outputPrice:nil];
    YTMULLMModelOption *half = [[YTMULLMModelOption alloc] initWithIdentifier:@"c" inputPrice:@1 outputPrice:nil];
    YTMU_ASSERT(![half hasPrice] && [half priceLabel] == nil, "one price is not a price");

    NSString *unit = YTMULocalized(@"MODEL_LIST_PRICE_UNIT", @"");
    NSString *noPrices = YTMULocalized(@"MODEL_LIST_NO_PRICES", @"");
    NSDictionary<NSNumber *, NSString *> *scopes = @{
        @(YTMULLMModelListSourceAPIKey): @"MODEL_LIST_API_KEY",
        @(YTMULLMModelListSourceServer): @"MODEL_LIST_SERVER",
        @(YTMULLMModelListSourceOpenCodeWorkspace): @"MODEL_LIST_OPENCODE_WORKSPACE",
        @(YTMULLMModelListSourceOpenCodeGo): @"MODEL_LIST_OPENCODE_GO",
        @(YTMULLMModelListSourceOpenCodeCatalog): @"MODEL_LIST_OPENCODE_NO_KEY",
    };
    for (NSNumber *source in scopes) {
        NSString *scope = YTMULocalized(scopes[source], @"");
        YTMU_ASSERT(scope.length && unit.length && noPrices.length, "%@ must resolve from the bundle", scopes[source]);
        YTMULLMModelList *withPrices = [[YTMULLMModelList alloc] initWithModels:@[priced, plain] source:(YTMULLMModelListSource)source.integerValue];
        YTMU_ASSERT_EQ_STR([withPrices footerText], ([NSString stringWithFormat:@"%@\n%@", scope, unit]));
        YTMULLMModelList *without = [[YTMULLMModelList alloc] initWithModels:@[plain, half] source:(YTMULLMModelListSource)source.integerValue];
        YTMU_ASSERT_EQ_STR([without footerText], ([NSString stringWithFormat:@"%@\n%@", scope, noPrices]));
    }

    // One entry per id, sorted without regard to case.
    YTMULLMModelOption *dupe = [[YTMULLMModelOption alloc] initWithIdentifier:@"a" inputPrice:nil outputPrice:nil];
    YTMULLMModelOption *upper = [[YTMULLMModelOption alloc] initWithIdentifier:@"B-upper" inputPrice:nil outputPrice:nil];
    YTMULLMModelList *list = [[YTMULLMModelList alloc] initWithModels:@[plain, upper, priced, dupe] source:YTMULLMModelListSourceAPIKey];
    YTMU_ASSERT(([list.identifiers isEqualToArray:@[@"a", @"b", @"B-upper"]]), "ids: %@", list.identifiers);
    YTMU_ASSERT([[list modelWithIdentifier:@"a"] hasPrice], "the first entry for an id wins");
}
