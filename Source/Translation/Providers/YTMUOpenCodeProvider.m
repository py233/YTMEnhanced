#import "YTMUOpenCodeProvider.h"
#import "YTMUOpenAIProvider.h"
#import "YTMUAnthropicProvider.h"
#import "YTMUGeminiProvider.h"
#import "../../Utils/YTMUSettings.h"
#import "../../Utils/YTMUDigest.h"
#import "../../Utils/YTMUInflightCoalescer.h"

NSString *const YTMUOpenCodePlanGo = @"go";
NSString *const YTMUOpenCodePlanZen = @"zen";
NSString *const YTMUOpenCodePurposeTranslate = @"translate";

#define YTMU_OC_STRINGIFY2(x) #x
#define YTMU_OC_STRINGIFY(x) YTMU_OC_STRINGIFY2(x)
#ifdef TWEAK_VERSION
static NSString *const YTMUOpenCodeClientVersion = @YTMU_OC_STRINGIFY(TWEAK_VERSION);
#else
static NSString *const YTMUOpenCodeClientVersion = @"dev";
#endif

// The catalog changes when OpenCode adds or moves a model; six hours keeps
// it to a handful of fetches a day. A failed fetch is not retried for a
// minute (requests meanwhile take the documented fallback route).
static const NSTimeInterval YTMUOpenCodeCatalogTTL = 6 * 60 * 60;
static const NSTimeInterval YTMUOpenCodeCatalogFailureBackoff = 60;

// API families this tweak has wire code for, in the order tried when a
// model's recommended API is not one of them (Gemini's `interactions`; those
// models also list generate-content).
static NSString *const YTMUOpenCodeFamilyChat = @"chat-completions";
static NSString *const YTMUOpenCodeFamilyResponses = @"responses";
static NSString *const YTMUOpenCodeFamilyMessages = @"messages";
static NSString *const YTMUOpenCodeFamilyGenerateContent = @"generate-content";

static NSArray<NSString *> *YTMUOpenCodeSupportedFamilies(void) {
    return @[YTMUOpenCodeFamilyChat, YTMUOpenCodeFamilyResponses, YTMUOpenCodeFamilyMessages, YTMUOpenCodeFamilyGenerateContent];
}

static NSString *YTMUOpenCodeTrimmedBase(NSString *raw) {
    NSString *trimmed = [raw ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    return trimmed;
}

NSString *YTMUOpenCodeBaseURLForPlan(NSString *plan) {
    return [plan isEqualToString:YTMUOpenCodePlanZen] ? @"https://opencode.ai/inference" : @"https://opencode.ai/inference/go";
}

BOOL YTMUOpenCodeIsOpenCodeURL(NSString *url) {
    if (!url.length) return NO;
    NSString *host = [NSURL URLWithString:YTMUOpenCodeTrimmedBase(url)].host.lowercaseString;
    return [host isEqualToString:@"opencode.ai"] || [host hasSuffix:@".opencode.ai"];
}

#pragma mark - Client identity

static NSString *YTMUOpenCodeRunID(void) {
    static NSString *runID;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ runID = [NSUUID UUID].UUIDString; });
    return runID;
}

NSString *YTMUOpenCodePurposeForSystemPrompt(NSString *systemPrompt) {
    // The title normalizer and the description extractor each use one fixed
    // system prompt, so this is one session per kind of request.
    return [@"complete-" stringByAppendingString:[YTMUSHA1Hex(systemPrompt ?: @"") substringToIndex:12]];
}

NSString *YTMUOpenCodeSessionID(NSString *purpose) {
    NSString *digest = YTMUSHA1Hex([NSString stringWithFormat:@"%@:%@", YTMUOpenCodeRunID(), purpose ?: @""]);
    return [@"ses_" stringByAppendingString:[digest substringToIndex:26]];
}

NSDictionary<NSString *, NSString *> *YTMUOpenCodeClientHeaders(NSString *purpose) {
    return @{
        @"User-Agent": [@"YTMEnhanced/" stringByAppendingString:YTMUOpenCodeClientVersion],
        @"x-opencode-session": YTMUOpenCodeSessionID(purpose),
    };
}

#pragma mark - Settings migration

static NSString *YTMUOpenCodeSettingString(NSDictionary *settings, NSString *key) {
    id value = settings[key];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

BOOL YTMUOpenCodeMigrateSettings(NSMutableDictionary<NSString *, id> *settings) {
    if ([settings[@"translationOpenCodeMigrated"] boolValue]) return NO;
    if (![YTMUOpenCodeSettingString(settings, @"translationProvider") isEqualToString:YTMUTranslationProviderOpenAI]) return NO;
    NSString *base = YTMUOpenCodeSettingString(settings, @"translationBaseUrl");
    if (!YTMUOpenCodeIsOpenCodeURL(base)) return NO;

    settings[@"translationProvider"] = YTMUTranslationProviderOpenCode;
    NSString *key = YTMUOpenCodeSettingString(settings, @"translationApiKey_openai-compatible");
    if (key.length && !YTMUOpenCodeSettingString(settings, @"translationApiKey_opencode").length) {
        settings[@"translationApiKey_opencode"] = key;
    }
    NSString *model = YTMUOpenCodeSettingString(settings, @"translationModel_openai-compatible");
    if (model.length && !YTMUOpenCodeSettingString(settings, @"translationModel_opencode").length) {
        settings[@"translationModel_opencode"] = model;
    }
    // https://opencode.ai/zen/go/v1, https://opencode.ai/inference/go → Go;
    // https://opencode.ai/zen/v1 → Zen.
    NSArray *components = [NSURL URLWithString:YTMUOpenCodeTrimmedBase(base)].pathComponents ?: @[];
    settings[@"translationOpenCodePlan"] = [components containsObject:@"go"] ? YTMUOpenCodePlanGo : YTMUOpenCodePlanZen;
    settings[@"translationOpenCodeMigrated"] = @YES;
    return YES;
}

#pragma mark - Model catalog

typedef void (^YTMUOpenCodeCatalogCompletion)(NSArray<NSDictionary *> *_Nullable models, NSError *_Nullable error);

@interface YTMUOpenCodeCatalogRecord : NSObject
@property (nonatomic, copy, nullable) NSArray<NSDictionary *> *models;
@property (nonatomic) NSTimeInterval fetchedAt;
@property (nonatomic, strong, nullable) NSError *lastError;
@property (nonatomic) NSTimeInterval failedAt;
@end
@implementation YTMUOpenCodeCatalogRecord
@end

static NSMutableDictionary<NSString *, YTMUOpenCodeCatalogRecord *> *YTMUOpenCodeCatalogRecords(void) {
    static NSMutableDictionary *records;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ records = [NSMutableDictionary dictionary]; });
    return records;
}

static YTMUInflightCoalescer<YTMUOpenCodeCatalogCompletion> *YTMUOpenCodeCatalogInflight(void) {
    static YTMUInflightCoalescer *inflight;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inflight = [[YTMUInflightCoalescer alloc] init]; });
    return inflight;
}

static NSError *YTMUOpenCodeError(YTMUTranslationErrorCode code, NSString *message) {
    return YTMUTranslationMakeError(code, message);
}

// GET `<base>/v1/models`: the entries with an id, or an error. `apiKey`
// (may be nil) goes in as a Bearer token. The catalog is public, but the
// gateway answers a key with what that key's workspace has enabled (Zen), and
// an empty Bearer with 401 — so no key, no header.
static void YTMUOpenCodeRequestCatalog(NSString *base, NSString *apiKey, YTMUOpenCodeCatalogCompletion completion) {
    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/v1/models"]];
    if (!url) {
        completion(nil, YTMUOpenCodeError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"Invalid OpenCode base URL: %@", base]));
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 10.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (apiKey.length) {
        // A keyed request is the gateway's own business: the full client
        // headers, like every other keyed request to it.
        [YTMUOpenCodeClientHeaders(@"models") enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
            [request setValue:value forHTTPHeaderField:name];
        }];
        [request setValue:[@"Bearer " stringByAppendingString:apiKey] forHTTPHeaderField:@"Authorization"];
    } else {
        [request setValue:YTMUOpenCodeClientHeaders(@"catalog")[@"User-Agent"] forHTTPHeaderField:@"User-Agent"];
    }
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *networkError) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        NSError *error = networkError;
        if (!error && (status < 200 || status >= 300)) {
            error = YTMUTranslationHTTPError(@"OpenCode model list", status, data, 200);
        }
        if (error) { completion(nil, error); return; }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id list = [json isKindOfClass:[NSDictionary class]] ? json[@"data"] : nil;
        if (![list isKindOfClass:[NSArray class]]) {
            completion(nil, YTMUOpenCodeError(YTMUTranslationErrorUnknown, @"OpenCode model list: unexpected shape"));
            return;
        }
        NSMutableArray *valid = [NSMutableArray array];
        for (id entry in list) {
            if ([entry isKindOfClass:[NSDictionary class]] && [entry[@"id"] isKindOfClass:[NSString class]]) [valid addObject:entry];
        }
        completion(valid, nil);
    }] resume];
}

// The public catalog behind the routing, cached per base URL. No key is
// sent for it: routing needs every model the plan serves.
static void YTMUOpenCodeLoadCatalog(NSString *base, BOOL fresh, YTMUOpenCodeCatalogCompletion completion) {
    NSMutableDictionary *records = YTMUOpenCodeCatalogRecords();
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!fresh) {
        NSArray *cached = nil;
        NSError *recentFailure = nil;
        @synchronized (records) {
            YTMUOpenCodeCatalogRecord *record = records[base];
            if (record.models && now - record.fetchedAt < YTMUOpenCodeCatalogTTL) cached = record.models;
            else if (record.lastError && now - record.failedAt < YTMUOpenCodeCatalogFailureBackoff) recentFailure = record.lastError;
        }
        if (cached) { completion(cached, nil); return; }
        if (recentFailure) { completion(nil, recentFailure); return; }
    }

    YTMUInflightCoalescer *inflight = YTMUOpenCodeCatalogInflight();
    if (![inflight beginOrJoinKey:base completion:completion]) return;

    YTMUOpenCodeRequestCatalog(base, nil, ^(NSArray<NSDictionary *> *models, NSError *error) {
        @synchronized (records) {
            YTMUOpenCodeCatalogRecord *record = records[base] ?: [[YTMUOpenCodeCatalogRecord alloc] init];
            NSTimeInterval at = [NSDate timeIntervalSinceReferenceDate];
            if (models) {
                record.models = models;
                record.fetchedAt = at;
                record.lastError = nil;
            } else {
                record.lastError = error;
                record.failedAt = at;
            }
            records[base] = record;
        }
        for (YTMUOpenCodeCatalogCompletion queued in [inflight takeCompletionsForKey:base]) queued(models, models ? nil : error);
    });
}

#pragma mark - Routing

static NSDictionary *YTMUOpenCodeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static NSString *YTMUOpenCodeFamilyBaseURL(NSDictionary *entry, NSString *family) {
    id url = YTMUOpenCodeDictionary(YTMUOpenCodeDictionary(entry[@"api"])[family])[@"base_url"];
    return ([url isKindOfClass:[NSString class]] && [url length]) ? url : nil;
}

static BOOL YTMUOpenCodeIsFreeModel(NSDictionary *entry) {
    NSDictionary *text = YTMUOpenCodeDictionary(YTMUOpenCodeDictionary(entry[@"cost"])[@"text"]);
    id input = YTMUOpenCodeDictionary(text[@"input"])[@"price"];
    id output = YTMUOpenCodeDictionary(text[@"output"])[@"price"];
    return [input isKindOfClass:[NSNumber class]] && [input doubleValue] == 0 &&
           [output isKindOfClass:[NSNumber class]] && [output doubleValue] == 0;
}

static NSString *YTMUOpenCodeEntryType(NSDictionary *entry) {
    id type = entry[@"type"];
    return [type isKindOfClass:[NSString class]] ? type : @"";
}

// The family to call `entry` through: the recommended one when this tweak
// speaks it, else the first one it speaks.
static NSString *YTMUOpenCodePickFamily(NSDictionary *entry) {
    NSArray *families = YTMUOpenCodeSupportedFamilies();
    id recommended = entry[@"recommended_api"];
    if ([recommended isKindOfClass:[NSString class]] && [families containsObject:recommended] && YTMUOpenCodeFamilyBaseURL(entry, recommended)) {
        return recommended;
    }
    for (NSString *family in families) {
        if (YTMUOpenCodeFamilyBaseURL(entry, family)) return family;
    }
    return nil;
}

static BOOL YTMUOpenCodeIsCallableChatModel(NSDictionary *entry) {
    NSString *type = YTMUOpenCodeEntryType(entry);
    return (!type.length || [type isEqualToString:@"chat"]) && !YTMUOpenCodeIsFreeModel(entry) && YTMUOpenCodePickFamily(entry) != nil;
}

static BOOL YTMUOpenCodeSameHost(NSString *a, NSString *b) {
    NSURL *ua = [NSURL URLWithString:a], *ub = [NSURL URLWithString:b];
    if (!ua.host.length || !ub.host.length) return NO;
    return [ua.host caseInsensitiveCompare:ub.host] == NSOrderedSame &&
           [ua.scheme caseInsensitiveCompare:ub.scheme ?: @""] == NSOrderedSame &&
           [(ua.port ?: @0) isEqual:(ub.port ?: @0)];
}

@interface YTMUOpenCodeRoute : NSObject
@property (nonatomic, copy) NSString *family;
@property (nonatomic, strong) YTMULLMEndpoint *endpoint;
@end
@implementation YTMUOpenCodeRoute
@end

#pragma mark - Provider

@interface YTMUOpenCodeProvider ()
@property (nonatomic, strong) YTMUOpenAIProvider *openAI;
@property (nonatomic, strong) YTMUAnthropicProvider *anthropic;
@property (nonatomic, strong) YTMUGeminiProvider *gemini;
@end

// "<base>|<model>" for models whose tuned request a gateway refused with a
// 400 and whose plain retry then worked: they go plain for the rest of the
// run.
static NSMutableSet<NSString *> *YTMUOpenCodePlainModels(void) {
    static NSMutableSet *models;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ models = [NSMutableSet set]; });
    return models;
}

@implementation YTMUOpenCodeProvider

+ (void)resetCachesForTesting {
    NSMutableDictionary *records = YTMUOpenCodeCatalogRecords();
    @synchronized (records) { [records removeAllObjects]; }
    NSMutableSet *plain = YTMUOpenCodePlainModels();
    @synchronized (plain) { [plain removeAllObjects]; }
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _openAI = [[YTMUOpenAIProvider alloc] init];
        _anthropic = [[YTMUAnthropicProvider alloc] init];
        _gemini = [[YTMUGeminiProvider alloc] init];
    }
    return self;
}

- (NSString *)providerName {
    return YTMUTranslationProviderOpenCode;
}

- (NSString *)modelIdentifier {
    return YTMUSettingsString(@"translationModel_opencode", YTMUTranslationDefaultModelForProvider(YTMUTranslationProviderOpenCode));
}

- (NSString *)plan {
    NSString *plan = YTMUSettingsString(@"translationOpenCodePlan", YTMUOpenCodePlanGo);
    return [plan isEqualToString:YTMUOpenCodePlanZen] ? YTMUOpenCodePlanZen : YTMUOpenCodePlanGo;
}

- (NSString *)planBaseURL {
    NSString *override = YTMUOpenCodeTrimmedBase(self.endpointBaseURL);
    return override.length ? override : YTMUOpenCodeBaseURLForPlan([self plan]);
}

- (NSString *)label {
    return [[self plan] isEqualToString:YTMUOpenCodePlanZen] ? @"OpenCode Zen" : @"OpenCode Go";
}

- (void)fetchModelListWithCompletion:(void (^)(YTMULLMModelList *_Nullable, NSError *_Nullable))completion {
    NSString *base = [self planBaseURL];
    NSString *key = YTMUSettingsString(@"translationApiKey_opencode", @"");
    YTMULLMModelListSource source = !key.length ? YTMULLMModelListSourceOpenCodeCatalog
        : [[self plan] isEqualToString:YTMUOpenCodePlanZen] ? YTMULLMModelListSourceOpenCodeWorkspace : YTMULLMModelListSourceOpenCodeGo;
    YTMUOpenCodeCatalogCompletion parse = ^(NSArray<NSDictionary *> *models, NSError *error) {
        NSMutableArray<YTMULLMModelOption *> *options = [NSMutableArray array];
        for (NSDictionary *entry in models) {
            if (!YTMUOpenCodeIsCallableChatModel(entry)) continue;
            YTMULLMModelOption *option = YTMULLMModelOptionFromCatalogEntry(entry);
            if (option) [options addObject:option];
        }
        YTMULLMModelList *list = models ? [[YTMULLMModelList alloc] initWithModels:options source:source] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(list, list ? nil : error); });
    };
    // Without a key this is the routing catalog anyway: refresh it.
    if (!key.length) YTMUOpenCodeLoadCatalog(base, YES, parse);
    else YTMUOpenCodeRequestCatalog(base, key, parse);
}

- (BOOL)isPlainModel:(NSString *)model base:(NSString *)base {
    NSMutableSet *plain = YTMUOpenCodePlainModels();
    @synchronized (plain) { return [plain containsObject:[NSString stringWithFormat:@"%@|%@", base, model]]; }
}

- (void)rememberPlainModel:(NSString *)model base:(NSString *)base {
    NSMutableSet *plain = YTMUOpenCodePlainModels();
    @synchronized (plain) { [plain addObject:[NSString stringWithFormat:@"%@|%@", base, model]]; }
}

// The documented path every OpenCode chat model also answers on (the
// gateway translates): what a model the catalog does not know, or a
// request made while the catalog is unreachable, goes to.
- (YTMUOpenCodeRoute *)fallbackRouteWithEndpoint:(YTMULLMEndpoint *)endpoint base:(NSString *)base {
    endpoint.baseURL = [base stringByAppendingString:@"/openai/v1"];
    endpoint.openAIAPI = YTMULLMOpenAIAPIChatCompletions;
    YTMUOpenCodeRoute *route = [[YTMUOpenCodeRoute alloc] init];
    route.family = YTMUOpenCodeFamilyChat;
    route.endpoint = endpoint;
    return route;
}

// Catalog entry → route, with the cheapest reasoning setting the model
// accepts:
//   • Chat Completions / Responses: the lowest of none / minimal / low the
//     model lists (`reasoning_effort` / `reasoning.effort`). hy4 at its
//     default effort spent all 8192 tokens of a 45-line song on reasoning
//     and wrote nothing; at "none" it answered in seconds.
//   • Messages: `thinking: disabled` where the catalog says thinking can be
//     switched off.
//   • DeepSeek on Chat Completions: thinking is on by default and still on
//     at "low", the lowest effort it lists. Its documented switch,
//     `thinking: {type: disabled}`, takes precedence over the effort, which
//     stays as the fallback. The other models with a switch on this route
//     (Kimi, MiniMax, Qwen) name theirs differently, so they keep the
//     effort only.
//   • A model that still reasons gets output headroom on top of the cap
//     (a ceiling, not a charge), clamped to its output limit.
// Plus: no temperature for models that reject it, no JSON mode for models
// that say they lack structured output.
- (YTMUOpenCodeRoute *)routeForEntry:(NSDictionary *)entry
                               model:(NSString *)model
                                base:(NSString *)base
                            endpoint:(YTMULLMEndpoint *)endpoint
                               error:(NSError **)outError {
    NSString *type = YTMUOpenCodeEntryType(entry);
    if (type.length && ![type isEqualToString:@"chat"]) {
        if (outError) *outError = YTMUOpenCodeError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"%@: \"%@\" is a %@ model, not a chat model", endpoint.label, model, type]);
        return nil;
    }
    if (YTMUOpenCodeIsFreeModel(entry)) {
        if (outError) *outError = YTMUOpenCodeError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"%@: \"%@\" is a free model, which OpenCode only serves inside its own apps — pick a paid one", endpoint.label, model]);
        return nil;
    }
    NSString *family = YTMUOpenCodePickFamily(entry);
    if (!family) {
        id recommended = entry[@"recommended_api"];
        if (outError) *outError = YTMUOpenCodeError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"%@: \"%@\" is only served through an API this tweak does not speak (%@)", endpoint.label, model, [recommended isKindOfClass:[NSString class]] ? recommended : @"unknown"]);
        return nil;
    }
    NSString *familyBase = YTMUOpenCodeFamilyBaseURL(entry, family);
    // The key only ever goes to the plan's own host, whatever the catalog
    // names.
    if (!YTMUOpenCodeSameHost(familyBase, base)) {
        YTMUTranslationLog(@"%@ catalog names %@ for %@, not the plan's host — using chat/completions on %@", endpoint.label, familyBase, model, base);
        return [self fallbackRouteWithEndpoint:endpoint base:base];
    }

    endpoint.baseURL = familyBase;
    if ([family isEqualToString:YTMUOpenCodeFamilyChat]) endpoint.openAIAPI = YTMULLMOpenAIAPIChatCompletions;
    else if ([family isEqualToString:YTMUOpenCodeFamilyResponses]) endpoint.openAIAPI = YTMULLMOpenAIAPIResponses;

    NSDictionary *capabilities = YTMUOpenCodeDictionary(entry[@"capabilities"]);
    id temperature = capabilities[@"temperature"];
    endpoint.omitTemperature = [temperature isKindOfClass:[NSNumber class]] && ![temperature boolValue];
    id structured = capabilities[@"structured_output"];
    endpoint.jsonModeUnsupported = [structured isKindOfClass:[NSNumber class]] && ![structured boolValue];
    id outputLimit = YTMUOpenCodeDictionary(entry[@"limit"])[@"output"];
    if ([outputLimit isKindOfClass:[NSNumber class]] && [outputLimit integerValue] > 0) endpoint.outputTokenLimit = [outputLimit integerValue];

    NSDictionary *reasoning = YTMUOpenCodeDictionary(capabilities[@"reasoning"]);
    BOOL reasons = [reasoning[@"supported"] isKindOfClass:[NSNumber class]] && [reasoning[@"supported"] boolValue];
    BOOL openAIFamily = [family isEqualToString:YTMUOpenCodeFamilyChat] || [family isEqualToString:YTMUOpenCodeFamilyResponses];
    BOOL messagesFamily = [family isEqualToString:YTMUOpenCodeFamilyMessages];
    if (reasons && (openAIFamily || messagesFamily)) {
        NSArray *efforts = [reasoning[@"effort"] isKindOfClass:[NSArray class]] ? reasoning[@"effort"] : @[];
        BOOL stillReasons = YES;
        BOOL toggle = [reasoning[@"toggle"] isKindOfClass:[NSNumber class]] && [reasoning[@"toggle"] boolValue];
        if (openAIFamily) {
            for (NSString *effort in @[@"none", @"minimal", @"low"]) {
                if ([efforts containsObject:effort]) {
                    endpoint.reasoningEffort = effort;
                    stillReasons = ![effort isEqualToString:@"none"];
                    break;
                }
            }
            // Headroom stays as if it still reasons, in case a gateway drops the switch.
            id canonical = entry[@"canonical_id"];
            if (stillReasons && toggle && [family isEqualToString:YTMUOpenCodeFamilyChat]
                && [canonical isKindOfClass:[NSString class]] && [canonical hasPrefix:@"deepseek/"]) {
                endpoint.disableThinking = YES;
            }
        } else if (toggle) {
            endpoint.disableThinking = YES;
            stillReasons = NO;
        }
        if (!stillReasons) endpoint.extraOutputTokens = 1024;   // in case the gateway ignores the request
        else if ([endpoint.reasoningEffort isEqualToString:@"minimal"] || [endpoint.reasoningEffort isEqualToString:@"low"]) endpoint.extraOutputTokens = 4096;
        else endpoint.extraOutputTokens = 8192;
    }

    YTMUOpenCodeRoute *route = [[YTMUOpenCodeRoute alloc] init];
    route.family = family;
    route.endpoint = endpoint;
    return route;
}

- (void)resolveRouteForPurpose:(NSString *)purpose
                    completion:(void (^)(YTMUOpenCodeRoute *_Nullable route, NSError *_Nullable error))completion {
    [self resolveRouteForPurpose:purpose model:nil completion:completion];
}

// `model` replaces the configured one (the lyrics lookup model); nil keeps it.
- (void)resolveRouteForPurpose:(NSString *)purpose
                         model:(nullable NSString *)modelOverride
                    completion:(void (^)(YTMUOpenCodeRoute *_Nullable route, NSError *_Nullable error))completion {
    NSString *apiKey = YTMUSettingsString(@"translationApiKey_opencode", @"");
    NSString *model = modelOverride.length ? modelOverride : [self modelIdentifier];
    NSString *base = [self planBaseURL];
    YTMULLMEndpoint *endpoint = [[YTMULLMEndpoint alloc] init];
    endpoint.apiKey = apiKey;
    endpoint.model = model;
    endpoint.label = [self label];
    endpoint.extraHeaders = YTMUOpenCodeClientHeaders(purpose);
    if (!apiKey.length) {
        completion(nil, YTMUOpenCodeError(YTMUTranslationErrorMissingAPIKey, [NSString stringWithFormat:@"%@ API key is empty", endpoint.label]));
        return;
    }

    YTMUOpenCodeLoadCatalog(base, NO, ^(NSArray<NSDictionary *> *models, NSError *catalogError) {
        if (!models) {
            YTMUTranslationLog(@"%@ model list unavailable, calling %@ via chat/completions: %@", endpoint.label, model, catalogError.localizedDescription);
            completion([self fallbackRouteWithEndpoint:endpoint base:base], nil);
            return;
        }
        NSDictionary *entry = nil;
        for (NSDictionary *candidate in models) {
            if ([candidate[@"id"] isEqualToString:model]) { entry = candidate; break; }
        }
        if (!entry) {
            YTMUTranslationLog(@"%@ model %@ is not in the model list — calling it via chat/completions", endpoint.label, model);
            completion([self fallbackRouteWithEndpoint:endpoint base:base], nil);
            return;
        }
        NSError *routeError = nil;
        YTMUOpenCodeRoute *route = [self routeForEntry:entry model:model base:base endpoint:endpoint error:&routeError];
        if (route && [self isPlainModel:model base:base]) route.endpoint = [route.endpoint plainCopy];
        if (route) YTMUTranslationLog(@"%@ route model=%@ family=%@ endpoint=%@", endpoint.label, model, route.family, route.endpoint);
        completion(route, routeError);
    });
}

// A tuned request a gateway refuses with a 400 (an effort level or the
// thinking switch it does not take after all) is asked once more without
// the knobs; the model stays plain for the run only if that worked.
- (BOOL)shouldRetryPlain:(NSError *)error route:(YTMUOpenCodeRoute *)route {
    if (![route.endpoint isTuned]) return NO;
    if (![error.domain isEqualToString:YTMUTranslationErrorDomain] || error.code != YTMUTranslationErrorHTTPStatus) return NO;
    return [error.userInfo[YTMUTranslationErrorHTTPStatusKey] integerValue] == 400;
}

- (void)translateRequest:(YTMUTranslationRequest *)request
                   route:(YTMUOpenCodeRoute *)route
              completion:(void (^)(NSArray<NSString *> *_Nullable, NSError *_Nullable))completion {
    NSString *family = route.family;
    if ([family isEqualToString:YTMUOpenCodeFamilyMessages]) {
        [self.anthropic translateRequest:request endpoint:route.endpoint completion:completion];
    } else if ([family isEqualToString:YTMUOpenCodeFamilyGenerateContent]) {
        [self.gemini translateRequest:request endpoint:route.endpoint completion:completion];
    } else {
        [self.openAI translateRequest:request endpoint:route.endpoint completion:completion];
    }
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                           route:(YTMUOpenCodeRoute *)route
                      completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    NSString *family = route.family;
    if ([family isEqualToString:YTMUOpenCodeFamilyMessages]) {
        [self.anthropic completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode endpoint:route.endpoint completion:completion];
    } else if ([family isEqualToString:YTMUOpenCodeFamilyGenerateContent]) {
        [self.gemini completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode endpoint:route.endpoint completion:completion];
    } else {
        [self.openAI completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode endpoint:route.endpoint completion:completion];
    }
}

- (YTMUOpenCodeRoute *)plainRouteFrom:(YTMUOpenCodeRoute *)route {
    YTMUOpenCodeRoute *plain = [[YTMUOpenCodeRoute alloc] init];
    plain.family = route.family;
    plain.endpoint = [route.endpoint plainCopy];
    return plain;
}

- (void)translateRequest:(YTMUTranslationRequest *)request
              completion:(void (^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion {
    NSString *base = [self planBaseURL];
    [self resolveRouteForPurpose:YTMUOpenCodePurposeTranslate completion:^(YTMUOpenCodeRoute *route, NSError *error) {
        if (!route) { completion(nil, error); return; }
        [self translateRequest:request route:route completion:^(NSArray<NSString *> *lines, NSError *translateError) {
            if (!translateError || ![self shouldRetryPlain:translateError route:route]) { completion(lines, translateError); return; }
            YTMUTranslationLog(@"%@ %@: 400 with tuned parameters → retrying without them", route.endpoint.label, route.endpoint.model);
            [self translateRequest:request route:[self plainRouteFrom:route] completion:^(NSArray<NSString *> *plainLines, NSError *plainError) {
                if (!plainError) [self rememberPlainModel:route.endpoint.model base:base];
                completion(plainLines, plainError);
            }];
        }];
    }];
}

#pragma mark - YTMULLMCompletionProvider

- (NSString *)llmModelIdentity {
    return [NSString stringWithFormat:@"%@:%@", [self providerName], [self modelIdentifier]];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    [self completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode model:@"" completion:completion];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                           model:(NSString *)model
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    NSString *base = [self planBaseURL];
    [self resolveRouteForPurpose:YTMUOpenCodePurposeForSystemPrompt(systemPrompt) model:model completion:^(YTMUOpenCodeRoute *route, NSError *error) {
        if (!route) { completion(nil, error); return; }
        [self completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode route:route
                            completion:^(NSString *text, NSError *completeError) {
            if (!completeError || ![self shouldRetryPlain:completeError route:route]) { completion(text, completeError); return; }
            YTMUTranslationLog(@"%@ %@: 400 with tuned parameters → retrying without them", route.endpoint.label, route.endpoint.model);
            [self completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode route:[self plainRouteFrom:route]
                                completion:^(NSString *plainText, NSError *plainError) {
                if (!plainError) [self rememberPlainModel:route.endpoint.model base:base];
                completion(plainText, plainError);
            }];
        }];
    }];
}

@end
