// The OpenCode Go / Zen provider against a local stand-in for the gateway:
// the catalog-driven route per model (Chat Completions, Responses,
// Messages, generateContent), the headers Go insists on, the cheapest
// reasoning setting per model, the plain retry for a refused knob, the
// fallback when the catalog is out of reach, the picker filter and the
// launch-time settings migration.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "Translation/YTMUTranslator.h"
#import "Translation/YTMUTranslationTypes.h"
#import "Translation/YTMULLMEndpoint.h"
#import "Translation/Providers/YTMUOpenAIProvider.h"
#import "Translation/Providers/YTMUOpenCodeProvider.h"

static NSString *OCJSON(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] encoding:NSUTF8StringEncoding];
}

static NSString *OCHeader(YTMUTestHTTPRequest *request, NSString *name) {
    for (NSString *key in request.headers) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) return request.headers[key];
    }
    return nil;
}

static NSDictionary *OCBody(YTMUTestHTTPRequest *request) {
    id json = request.body.length ? [NSJSONSerialization JSONObjectWithData:request.body options:0 error:nil] : nil;
    return [json isKindOfClass:[NSDictionary class]] ? json : @{};
}

static YTMUTranslationRequest *OCRequest(void) {
    YTMUTranslationRequest *r = [[YTMUTranslationRequest alloc] init];
    r.title = @"Song"; r.artists = @[@"Artist"];
    r.targetLanguageCode = @"en"; r.resolvedTargetLanguage = @"English";
    r.lines = @[@"source one", @"source two"];
    return r;
}

static NSDictionary *OCModel(NSString *identifier, NSString *recommended, NSDictionary *api, NSDictionary *capabilities, double price) {
    return @{
        @"id": identifier,
        @"type": @"chat",
        @"recommended_api": recommended,
        @"api": api,
        @"capabilities": capabilities ?: @{},
        @"limit": @{@"output": @65536},
        @"cost": @{@"text": @{@"input": @{@"price": @(price)}, @"output": @{@"price": @(price * 4)}}},
    };
}

// A cut-down copy of the real Go catalog's shapes.
static NSDictionary *OCCatalog(NSString *base) {
    NSDictionary *openai = @{@"base_url": [base stringByAppendingString:@"/openai/v1"]};
    NSDictionary *anthropic = @{@"base_url": [base stringByAppendingString:@"/anthropic/v1"]};
    NSDictionary *google = @{@"base_url": [base stringByAppendingString:@"/google/v1beta"]};
    NSMutableDictionary *embedding = [OCModel(@"embed-x", @"embeddings", @{@"embeddings": openai}, nil, 0.02) mutableCopy];
    embedding[@"type"] = @"embedding";
    // Chat Completions with a thinking switch: DeepSeek (whose spelling is
    // known) and another vendor.
    NSDictionary *switchable = @{@"reasoning": @{@"supported": @YES, @"toggle": @YES, @"effort": @[@"low", @"high", @"max"]}};
    NSMutableDictionary *deepseek = [OCModel(@"ds-x", @"chat-completions", @{@"chat-completions": openai}, switchable, 0.12) mutableCopy];
    deepseek[@"canonical_id"] = @"deepseek/ds-x";
    NSMutableDictionary *kimi = [OCModel(@"kimi-x", @"chat-completions", @{@"chat-completions": openai}, switchable, 0.6) mutableCopy];
    kimi[@"canonical_id"] = @"moonshotai/kimi-x";
    return @{@"data": @[
        // hy4: Chat Completions, effort none/high, no structured_output key.
        OCModel(@"hy4", @"chat-completions", @{@"chat-completions": openai},
                @{@"reasoning": @{@"supported": @YES, @"effort": @[@"none", @"high"]}, @"temperature": @YES}, 0.8),
        OCModel(@"gpt-x", @"responses", @{@"responses": openai},
                @{@"reasoning": @{@"supported": @YES, @"effort": @[@"minimal", @"low", @"high"]}, @"structured_output": @YES}, 0.1),
        OCModel(@"claude-x", @"messages", @{@"messages": anthropic},
                @{@"reasoning": @{@"supported": @YES, @"toggle": @YES, @"effort": @[@"low", @"high"]}, @"temperature": @NO}, 0.1),
        // Recommended `interactions` (not spoken here) → generate-content.
        OCModel(@"gem-x", @"interactions", @{@"interactions": google, @"generate-content": google},
                @{@"reasoning": @{@"supported": @YES, @"effort": @[@"low", @"high"]}, @"temperature": @NO}, 4),
        OCModel(@"plain-x", @"chat-completions", @{@"chat-completions": openai}, @{@"reasoning": @{@"supported": @NO}}, 0.3),
        OCModel(@"elsewhere-x", @"chat-completions", @{@"chat-completions": @{@"base_url": @"https://elsewhere.example/openai/v1"}},
                @{@"reasoning": @{@"supported": @NO}}, 0.3),
        OCModel(@"free-x", @"chat-completions", @{@"chat-completions": openai}, nil, 0),
        deepseek,
        kimi,
        embedding,
    ]};
}

static NSString *OCChatSSE(NSString *content) {
    return [NSString stringWithFormat:@"data: %@\n\ndata: %@\n\ndata: [DONE]\n\n",
            OCJSON(@{@"choices": @[@{@"delta": @{@"reasoning_content": @"thinking…"}, @"finish_reason": [NSNull null]}]}),
            OCJSON(@{@"choices": @[@{@"delta": @{@"content": content}, @"finish_reason": @"stop"}]})];
}

static NSString *const OCAnswer = @"{\"lines\":[\"one\",\"two\"]}";

// Serves the catalog and one canned answer per API family.
static YTMUTestHTTPServer *OCStartGateway(void) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    __weak YTMUTestHTTPServer *weakServer = server;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        *status = 200;
        NSString *path = req.path;
        if ([path hasSuffix:@"/v1/models"]) {
            headers[@"Content-Type"] = @"application/json";
            return [OCJSON(OCCatalog(weakServer.baseURL)) dataUsingEncoding:NSUTF8StringEncoding];
        }
        headers[@"Content-Type"] = @"text/event-stream";
        NSString *body = @"";
        if ([path hasSuffix:@"/openai/v1/chat/completions"]) {
            body = OCChatSSE(OCAnswer);
        } else if ([path hasSuffix:@"/openai/v1/responses"]) {
            body = [NSString stringWithFormat:@"data: %@\n\ndata: %@\n\n",
                    OCJSON(@{@"type": @"response.output_text.delta", @"delta": OCAnswer}), OCJSON(@{@"type": @"response.completed"})];
        } else if ([path hasSuffix:@"/anthropic/v1/messages"]) {
            body = [NSString stringWithFormat:@"event: content_block_delta\ndata: %@\n\nevent: message_delta\ndata: %@\n\n",
                    OCJSON(@{@"type": @"content_block_delta", @"delta": @{@"type": @"text_delta", @"text": OCAnswer}}),
                    OCJSON(@{@"type": @"message_delta", @"delta": @{@"stop_reason": @"end_turn"}})];
        } else if ([path containsString:@"/google/v1beta/models/"]) {
            headers[@"Content-Type"] = @"application/json";
            body = OCJSON(@{@"candidates": @[@{@"content": @{@"parts": @[@{@"text": OCAnswer}]}, @"finishReason": @"STOP"}]});
        } else {
            *status = 404;
        }
        return [body dataUsingEncoding:NSUTF8StringEncoding];
    };
    return server;
}

static void OCConfigure(NSString *model) {
    YTMUTestSetSettings(@{
        @"YTMUltimateIsEnabled": @YES,
        @"translationProvider": YTMUTranslationProviderOpenCode,
        @"translationApiKey_opencode": @"oc-key",
        @"translationModel_opencode": model,
        @"translationOpenCodePlan": YTMUOpenCodePlanGo,
        @"translationTargetLang": @"en",
        @"translationDebugLogs": @NO,
    });
}

static YTMUOpenCodeProvider *OCProvider(YTMUTestHTTPServer *server) {
    YTMUOpenCodeProvider *provider = [[YTMUOpenCodeProvider alloc] init];
    provider.endpointBaseURL = server.baseURL;
    return provider;
}

static NSError *OCTranslate(YTMUOpenCodeProvider *provider, NSArray **outLines) {
    __block NSArray *lines = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider translateRequest:OCRequest() completion:^(NSArray *l, NSError *e) { lines = l; error = e; done = YES; }];
    if (!YTMUTestWaitUntil(10, ^BOOL{ return done; })) return [NSError errorWithDomain:@"test" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"timed out"}];
    if (outLines) *outLines = lines;
    return error;
}

static NSError *OCComplete(YTMUOpenCodeProvider *provider, NSString *system, NSString **outText) {
    __block NSString *text = nil; __block NSError *error = nil; __block BOOL done = NO;
    [provider completeWithSystemPrompt:system userPrompt:@"ping" expectJSONMode:NO completion:^(NSString *t, NSError *e) { text = t; error = e; done = YES; }];
    if (!YTMUTestWaitUntil(10, ^BOOL{ return done; })) return [NSError errorWithDomain:@"test" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"timed out"}];
    if (outText) *outText = text;
    return error;
}

static NSArray<YTMUTestHTTPRequest *> *OCPosts(YTMUTestHTTPServer *server) {
    return [server.requests filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"method == 'POST'"]];
}

static NSUInteger OCCatalogFetches(YTMUTestHTTPServer *server) {
    return [server.requests filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"path ENDSWITH '/v1/models'"]].count;
}

YTMU_TEST(OpenCode_routesEachModelToItsNativeAPI_withGoHeaders_andCheapestReasoning) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = OCStartGateway();
    YTMUOpenCodeProvider *provider = OCProvider(server);
    NSArray *lines = nil;

    // hy4: Chat Completions, effort "none", the cap plus a little headroom.
    OCConfigure(@"hy4");
    NSError *error = OCTranslate(provider, &lines);
    YTMU_ASSERT(error == nil && [lines isEqualToArray:(@[@"one", @"two"])], "hy4: %@ / %@", error, lines);
    YTMUTestHTTPRequest *post = OCPosts(server).lastObject;
    YTMU_ASSERT([post.path hasSuffix:@"/openai/v1/chat/completions"], "hy4 must use chat/completions, got %@", post.path);
    NSDictionary *body = OCBody(post);
    YTMU_ASSERT_EQ_STR(body[@"model"], @"hy4");
    YTMU_ASSERT_EQ_STR(body[@"reasoning_effort"], @"none");
    YTMU_ASSERT_EQ_INT([body[@"max_tokens"] integerValue], 8192 + 1024);
    YTMU_ASSERT([body[@"response_format"][@"type"] isEqualToString:@"json_object"], "JSON mode stays on when the catalog does not say otherwise: %@", body);
    YTMU_ASSERT_EQ_STR(OCHeader(post, @"Authorization"), @"Bearer oc-key");
    NSString *translateSession = OCHeader(post, @"x-opencode-session");
    YTMU_ASSERT([translateSession hasPrefix:@"ses_"] && translateSession.length == 30, "session header: %@", translateSession);
    YTMU_ASSERT([OCHeader(post, @"User-Agent") hasPrefix:@"YTMEnhanced/"], "User-Agent: %@", OCHeader(post, @"User-Agent"));

    // gpt-x: Responses, lowest listed effort, more headroom since it still reasons.
    OCConfigure(@"gpt-x");
    error = OCTranslate(provider, &lines);
    YTMU_ASSERT(error == nil && lines.count == 2, "gpt-x: %@", error);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT([post.path hasSuffix:@"/openai/v1/responses"], "gpt-x must use /responses, got %@", post.path);
    body = OCBody(post);
    YTMU_ASSERT_EQ_STR(body[@"reasoning"][@"effort"], @"minimal");
    YTMU_ASSERT_EQ_INT([body[@"max_output_tokens"] integerValue], 8192 + 4096);
    YTMU_ASSERT(body[@"reasoning_effort"] == nil, "Responses takes reasoning.effort, not reasoning_effort");

    // claude-x: Messages with x-api-key, thinking switched off.
    OCConfigure(@"claude-x");
    error = OCTranslate(provider, &lines);
    YTMU_ASSERT(error == nil && lines.count == 2, "claude-x: %@", error);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT([post.path hasSuffix:@"/anthropic/v1/messages"], "claude-x must use Messages, got %@", post.path);
    body = OCBody(post);
    YTMU_ASSERT_EQ_STR(body[@"thinking"][@"type"], @"disabled");
    YTMU_ASSERT_EQ_STR(OCHeader(post, @"x-api-key"), @"oc-key");
    YTMU_ASSERT([OCHeader(post, @"x-opencode-session") isEqualToString:translateSession], "translations share one session per run");

    // gem-x: generateContent (its recommended `interactions` is not spoken), no temperature.
    OCConfigure(@"gem-x");
    error = OCTranslate(provider, &lines);
    YTMU_ASSERT(error == nil && lines.count == 2, "gem-x: %@", error);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT([post.path containsString:@"/google/v1beta/models/gem-x:streamGenerateContent"], "gem-x must use generateContent, got %@", post.path);
    body = OCBody(post);
    YTMU_ASSERT(body[@"generationConfig"][@"temperature"] == nil, "temperature must be left out: %@", body[@"generationConfig"]);
    YTMU_ASSERT_EQ_STR(OCHeader(post, @"x-goog-api-key"), @"oc-key");

    // ds-x: DeepSeek still thinks at "low", so the switch goes along; the
    // effort and the headroom stay in case a gateway drops it.
    OCConfigure(@"ds-x");
    error = OCTranslate(provider, &lines);
    post = OCPosts(server).lastObject;
    body = OCBody(post);
    YTMU_ASSERT(error == nil && [post.path hasSuffix:@"/openai/v1/chat/completions"], "ds-x: %@ / %@", error, post.path);
    YTMU_ASSERT_EQ_STR(body[@"thinking"][@"type"], @"disabled");
    YTMU_ASSERT_EQ_STR(body[@"reasoning_effort"], @"low");
    YTMU_ASSERT_EQ_INT([body[@"max_tokens"] integerValue], 8192 + 4096);

    // kimi-x: a switch whose spelling is not known here: the effort only.
    OCConfigure(@"kimi-x");
    error = OCTranslate(provider, &lines);
    body = OCBody(OCPosts(server).lastObject);
    YTMU_ASSERT(error == nil && body[@"thinking"] == nil, "kimi-x must not get DeepSeek's switch: %@ / %@", error, body);
    YTMU_ASSERT_EQ_STR(body[@"reasoning_effort"], @"low");

    // A model that does not reason gets nothing extra.
    OCConfigure(@"plain-x");
    error = OCTranslate(provider, &lines);
    body = OCBody(OCPosts(server).lastObject);
    YTMU_ASSERT(error == nil && body[@"reasoning_effort"] == nil && [body[@"max_tokens"] integerValue] == 8192, "plain-x: %@ / %@", error, body);

    // A catalog that names another host for a model: the key stays on the plan's host.
    OCConfigure(@"elsewhere-x");
    error = OCTranslate(provider, &lines);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT(error == nil && [post.path hasSuffix:@"/openai/v1/chat/completions"], "elsewhere-x must stay on the plan host: %@ / %@", error, post.path);

    // Completions (title normalizer, …) get their own session, still on the same catalog.
    OCConfigure(@"hy4");
    NSString *text = nil;
    error = OCComplete(provider, @"normalize system prompt", &text);
    YTMU_ASSERT(error == nil && [text isEqualToString:OCAnswer], "completion: %@ / %@", error, text);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT_EQ_INT([OCBody(post)[@"max_tokens"] integerValue], 4096 + 1024);
    NSString *completeSession = OCHeader(post, @"x-opencode-session");
    YTMU_ASSERT(completeSession.length && ![completeSession isEqualToString:translateSession], "completion session %@ vs translate %@", completeSession, translateSession);

    YTMU_ASSERT_EQ_INT(OCCatalogFetches(server), 1);   // fetched once, then cached
    YTMUTestHTTPRequest *catalogRequest = server.requests.firstObject;
    YTMU_ASSERT(OCHeader(catalogRequest, @"Authorization") == nil, "the public catalog must not get the key");
    [server stop];
}

YTMU_TEST(OpenCode_freeAndNonChatModels_failClearly_andThePickerLeavesThemOut) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = OCStartGateway();
    YTMUOpenCodeProvider *provider = OCProvider(server);

    OCConfigure(@"free-x");
    NSError *error = OCTranslate(provider, NULL);
    YTMU_ASSERT(error && [error.localizedDescription containsString:@"free model"], "free model: %@", error);
    OCConfigure(@"embed-x");
    error = OCTranslate(provider, NULL);
    YTMU_ASSERT(error && [error.localizedDescription containsString:@"not a chat model"], "embedding model: %@", error);
    YTMU_ASSERT_EQ_INT(OCPosts(server).count, 0);

    // No key: nothing is sent at all.
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenCode, @"translationModel_opencode": @"hy4"});
    error = OCTranslate(provider, NULL);
    YTMU_ASSERT(error.code == YTMUTranslationErrorMissingAPIKey, "missing key: %@", error);
    YTMU_ASSERT_EQ_INT(OCPosts(server).count, 0);

    __block YTMULLMModelList *list = nil; __block BOOL done = NO;
    [provider fetchModelListWithCompletion:^(YTMULLMModelList *l, NSError *e) { list = l; done = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return done; }), "picker list never came");
    YTMU_ASSERT(([list.identifiers isEqualToArray:@[@"claude-x", @"ds-x", @"elsewhere-x", @"gem-x", @"gpt-x", @"hy4", @"kimi-x", @"plain-x"]]), "picker list: %@", list.identifiers);
    [server stop];
}

YTMU_TEST(OpenCode_aRefusedReasoningKnob_isRetriedPlainOnce_andRemembered) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = OCStartGateway();
    YTMUTestHTTPServer *gateway = server;
    NSData *(^serve)(YTMUTestHTTPRequest *, NSInteger *, NSMutableDictionary *) = server.responder;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        if (OCBody(req)[@"reasoning_effort"]) {
            *status = 400;
            headers[@"Content-Type"] = @"application/json";
            return [@"{\"error\":{\"message\":\"unsupported reasoning_effort value\"}}" dataUsingEncoding:NSUTF8StringEncoding];
        }
        return serve(req, status, headers);
    };
    YTMUOpenCodeProvider *provider = OCProvider(gateway);
    OCConfigure(@"hy4");

    NSArray *lines = nil;
    NSError *error = OCTranslate(provider, &lines);
    YTMU_ASSERT(error == nil && lines.count == 2, "plain retry should succeed: %@", error);
    NSArray *posts = OCPosts(server);
    YTMU_ASSERT_EQ_INT(posts.count, 2);
    YTMU_ASSERT(OCBody(posts[0])[@"reasoning_effort"] && !OCBody(posts[1])[@"reasoning_effort"], "tuned, then plain");
    YTMU_ASSERT_EQ_INT([OCBody(posts[1])[@"max_tokens"] integerValue], 8192);

    // Remembered: the next request goes plain straight away.
    error = OCTranslate(provider, &lines);
    posts = OCPosts(server);
    YTMU_ASSERT(error == nil && posts.count == 3 && !OCBody(posts[2])[@"reasoning_effort"], "second call must go plain directly: %@ / %lu", error, (unsigned long)posts.count);
    [server stop];
}

YTMU_TEST(OpenCode_aRefusedThinkingSwitch_isRetriedPlain) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = OCStartGateway();
    NSData *(^serve)(YTMUTestHTTPRequest *, NSInteger *, NSMutableDictionary *) = server.responder;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        if (OCBody(req)[@"thinking"]) {
            *status = 400;
            headers[@"Content-Type"] = @"application/json";
            return [@"{\"error\":{\"message\":\"unknown field thinking\"}}" dataUsingEncoding:NSUTF8StringEncoding];
        }
        return serve(req, status, headers);
    };
    YTMUOpenCodeProvider *provider = OCProvider(server);
    OCConfigure(@"ds-x");

    NSArray *lines = nil;
    NSError *error = OCTranslate(provider, &lines);
    NSArray *posts = OCPosts(server);
    YTMU_ASSERT(error == nil && lines.count == 2 && posts.count == 2, "plain retry should succeed: %@ / %lu", error, (unsigned long)posts.count);
    YTMU_ASSERT(OCBody(posts[0])[@"thinking"] && !OCBody(posts[1])[@"thinking"], "switch, then plain");
    [server stop];
}

YTMU_TEST(OpenCode_unreachableCatalogOrUnknownModel_fallsBackToChatCompletions) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = OCStartGateway();
    NSData *(^serve)(YTMUTestHTTPRequest *, NSInteger *, NSMutableDictionary *) = server.responder;
    __block BOOL catalogDown = YES;
    server.responder = ^NSData *(YTMUTestHTTPRequest *req, NSInteger *status, NSMutableDictionary *headers) {
        if (catalogDown && [req.path hasSuffix:@"/v1/models"]) {
            *status = 503;
            return [@"down" dataUsingEncoding:NSUTF8StringEncoding];
        }
        return serve(req, status, headers);
    };
    YTMUOpenCodeProvider *provider = OCProvider(server);
    OCConfigure(@"hy4");

    NSArray *lines = nil;
    NSError *error = OCTranslate(provider, &lines);
    YTMUTestHTTPRequest *post = OCPosts(server).lastObject;
    YTMU_ASSERT(error == nil && lines.count == 2, "fallback route should answer: %@", error);
    YTMU_ASSERT([post.path hasSuffix:@"/openai/v1/chat/completions"] && !OCBody(post)[@"reasoning_effort"], "documented route, untuned: %@ %@", post.path, OCBody(post));
    YTMU_ASSERT([OCHeader(post, @"x-opencode-session") hasPrefix:@"ses_"], "the fallback still carries the session header");

    // A failed catalog is not asked for again right away.
    OCTranslate(provider, NULL);
    YTMU_ASSERT_EQ_INT(OCCatalogFetches(server), 1);

    // A model the catalog does not list goes the same way.
    catalogDown = NO;
    [YTMUOpenCodeProvider resetCachesForTesting];
    OCConfigure(@"typed-by-hand");
    error = OCTranslate(provider, &lines);
    post = OCPosts(server).lastObject;
    YTMU_ASSERT(error == nil && [post.path hasSuffix:@"/openai/v1/chat/completions"] && [OCBody(post)[@"model"] isEqualToString:@"typed-by-hand"],
                "unknown model: %@ %@", error, post.path);
    [server stop];
}

YTMU_TEST(OpenCode_reasoningThatEatsTheWholeBudget_saysSo) {
    [YTMUOpenCodeProvider resetCachesForTesting];
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    NSString *sse = [NSString stringWithFormat:@"data: %@\n\ndata: %@\n\n",
                     OCJSON(@{@"choices": @[@{@"delta": @{@"reasoning_content": @"hmm…"}, @"finish_reason": [NSNull null]}]}),
                     OCJSON(@{@"choices": @[@{@"delta": @{}, @"finish_reason": @"length"}]})];
    [server setTextResponse:sse contentType:@"text/event-stream" status:200];
    YTMULLMEndpoint *endpoint = [[YTMULLMEndpoint alloc] init];
    endpoint.baseURL = server.baseURL;
    endpoint.apiKey = @"k";
    endpoint.model = @"m";
    endpoint.label = @"Test";
    endpoint.openAIAPI = YTMULLMOpenAIAPIChatCompletions;

    __block NSError *error = nil; __block BOOL done = NO;
    [[[YTMUOpenAIProvider alloc] init] translateRequest:OCRequest() endpoint:endpoint completion:^(NSArray *l, NSError *e) { error = e; done = YES; }];
    YTMU_ASSERT(YTMUTestWaitUntil(5, ^BOOL{ return done; }), "never completed");
    YTMU_ASSERT(error.code == YTMUTranslationErrorTruncated && [error.localizedDescription containsString:@"whole 8192-token output limit"],
                "expected the reasoning-ate-the-budget message, got %@", error);
    [server stop];
}

YTMU_TEST(OpenCode_settingsMigration_andOpenAICompatibleHeaders) {
    NSMutableDictionary *settings = [@{
        @"translationProvider": YTMUTranslationProviderOpenAI,
        @"translationBaseUrl": @"https://opencode.ai/zen/go/v1",
        @"translationApiKey_openai-compatible": @"sk-oc",
        @"translationModel_openai-compatible": @"hy4",
        @"translationOpenCodePlan": YTMUOpenCodePlanGo,
    } mutableCopy];
    YTMU_ASSERT(YTMUOpenCodeMigrateSettings(settings), "an opencode.ai OpenAI-compatible setup must migrate");
    YTMU_ASSERT_EQ_STR(settings[@"translationProvider"], YTMUTranslationProviderOpenCode);
    YTMU_ASSERT_EQ_STR(settings[@"translationApiKey_opencode"], @"sk-oc");
    YTMU_ASSERT_EQ_STR(settings[@"translationModel_opencode"], @"hy4");
    YTMU_ASSERT_EQ_STR(settings[@"translationOpenCodePlan"], YTMUOpenCodePlanGo);
    YTMU_ASSERT_EQ_STR(settings[@"translationApiKey_openai-compatible"], @"sk-oc");   // left in place
    YTMU_ASSERT(!YTMUOpenCodeMigrateSettings(settings), "runs once");

    // Switched back by hand afterwards: left alone.
    settings[@"translationProvider"] = YTMUTranslationProviderOpenAI;
    YTMU_ASSERT(!YTMUOpenCodeMigrateSettings(settings), "a deliberate switch back must stick");

    NSMutableDictionary *zen = [@{@"translationProvider": YTMUTranslationProviderOpenAI, @"translationBaseUrl": @"https://opencode.ai/zen/v1/",
                                  @"translationOpenCodePlan": YTMUOpenCodePlanGo} mutableCopy];
    YTMU_ASSERT(YTMUOpenCodeMigrateSettings(zen) && [zen[@"translationOpenCodePlan"] isEqualToString:YTMUOpenCodePlanZen], "zen URL → Zen plan: %@", zen);
    NSMutableDictionary *other = [@{@"translationProvider": YTMUTranslationProviderOpenAI, @"translationBaseUrl": @"https://api.openai.com/v1"} mutableCopy];
    YTMU_ASSERT(!YTMUOpenCodeMigrateSettings(other) && [other[@"translationProvider"] isEqualToString:YTMUTranslationProviderOpenAI], "other hosts untouched");
    NSMutableDictionary *lookalike = [@{@"translationProvider": YTMUTranslationProviderOpenAI, @"translationBaseUrl": @"https://notopencode.ai/v1"} mutableCopy];
    YTMU_ASSERT(!YTMUOpenCodeMigrateSettings(lookalike), "look-alike host untouched");

    // The OpenAI-compatible provider pointed at opencode.ai by hand still sends Go's headers.
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenAI, @"translationBaseUrl": @"https://opencode.ai/zen/go/v1/chat/completions"});
    YTMULLMEndpoint *endpoint = [[[YTMUOpenAIProvider alloc] init] settingsEndpointForPurpose:YTMUOpenCodePurposeTranslate];
    YTMU_ASSERT_EQ_STR(endpoint.baseURL, @"https://opencode.ai/zen/go/v1");
    YTMU_ASSERT_EQ_STR(endpoint.extraHeaders[@"x-opencode-session"], YTMUOpenCodeSessionID(YTMUOpenCodePurposeTranslate));
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenAI, @"translationBaseUrl": @"https://api.openai.com/v1"});
    endpoint = [[[YTMUOpenAIProvider alloc] init] settingsEndpointForPurpose:YTMUOpenCodePurposeTranslate];
    YTMU_ASSERT(endpoint.extraHeaders == nil, "no OpenCode headers for other hosts: %@", endpoint.extraHeaders);

    // The translator knows the provider, and it is a completion provider (title normalizer, Test button).
    YTMUTestSetSettings(@{@"translationProvider": YTMUTranslationProviderOpenCode});
    YTMUTranslator *fresh = [[YTMUTranslator alloc] init];
    YTMU_ASSERT([(NSObject *)[fresh currentLLMCompletionProvider] isKindOfClass:[YTMUOpenCodeProvider class]], "translator must route to the OpenCode provider");
}
