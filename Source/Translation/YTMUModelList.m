#import "YTMUModelList.h"
#import "YTMUTranslationTypes.h"
#import "YTMULLMEndpoint.h"
#import "Providers/YTMUOpenAIProvider.h"
#import "Providers/YTMUAnthropicProvider.h"
#import "Providers/YTMUGeminiProvider.h"
#import "Providers/YTMUOpenCodeProvider.h"
#import "../Utils/NSBundle+YTMU.h"

#pragma mark - Option

static NSNumber *YTMULLMPriceNumber(id value, double scale) {
    // OpenRouter sends prices as decimal strings ("0.0000025"), OpenCode as
    // numbers. A negative or non-numeric value is no price.
    double number;
    if ([value isKindOfClass:[NSNumber class]]) {
        number = [value doubleValue];
    } else if ([value isKindOfClass:[NSString class]] && [value length]) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        if (![scanner scanDouble:&number] || !scanner.isAtEnd) return nil;
    } else {
        return nil;
    }
    if (!isfinite(number) || number < 0) return nil;
    return @(number * scale);
}

static NSString *YTMULLMFormatPrice(NSNumber *price) {
    static NSNumberFormatter *formatter;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSNumberFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.numberStyle = NSNumberFormatterDecimalStyle;
        formatter.usesGroupingSeparator = NO;
        formatter.minimumIntegerDigits = 1;
        formatter.minimumFractionDigits = 2;
        formatter.maximumFractionDigits = 4;
    });
    @synchronized (formatter) {
        return [@"$" stringByAppendingString:[formatter stringFromNumber:price] ?: @"?"];
    }
}

@implementation YTMULLMModelOption

- (instancetype)initWithIdentifier:(NSString *)identifier inputPrice:(NSNumber *)inputPricePerMillion outputPrice:(NSNumber *)outputPricePerMillion {
    self = [super init];
    if (self) {
        _identifier = [identifier copy] ?: @"";
        _inputPricePerMillion = inputPricePerMillion;
        _outputPricePerMillion = outputPricePerMillion;
    }
    return self;
}

- (BOOL)hasPrice {
    return self.inputPricePerMillion != nil && self.outputPricePerMillion != nil;
}

- (BOOL)isFree {
    return [self hasPrice] && self.inputPricePerMillion.doubleValue == 0 && self.outputPricePerMillion.doubleValue == 0;
}

- (NSString *)priceLabel {
    if (![self hasPrice]) return nil;
    if ([self isFree]) return YTMULocalized(@"MODEL_LIST_PRICE_FREE", @"Free");
    return [NSString stringWithFormat:@"%@ / %@", YTMULLMFormatPrice(self.inputPricePerMillion), YTMULLMFormatPrice(self.outputPricePerMillion)];
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@ %@ %@>", NSStringFromClass([self class]), self.identifier, [self priceLabel] ?: @"-"];
}

@end

#pragma mark - List

@implementation YTMULLMModelList

- (instancetype)initWithModels:(NSArray<YTMULLMModelOption *> *)models source:(YTMULLMModelListSource)source {
    self = [super init];
    if (self) {
        NSMutableDictionary<NSString *, YTMULLMModelOption *> *byID = [NSMutableDictionary dictionary];
        for (YTMULLMModelOption *option in models) {
            if (option.identifier.length && !byID[option.identifier]) byID[option.identifier] = option;
        }
        _models = [byID.allValues sortedArrayUsingComparator:^NSComparisonResult(YTMULLMModelOption *a, YTMULLMModelOption *b) {
            NSComparisonResult result = [a.identifier caseInsensitiveCompare:b.identifier];
            return result != NSOrderedSame ? result : [a.identifier compare:b.identifier];
        }];
        _source = source;
    }
    return self;
}

- (NSArray<NSString *> *)identifiers {
    return [self.models valueForKey:@"identifier"];
}

- (YTMULLMModelOption *)modelWithIdentifier:(NSString *)identifier {
    if (!identifier.length) return nil;
    for (YTMULLMModelOption *option in self.models) {
        if ([option.identifier isEqualToString:identifier]) return option;
    }
    return nil;
}

- (BOOL)offersModel:(NSString *)identifier {
    return [self modelWithIdentifier:identifier] != nil;
}

- (BOOL)hasPrices {
    for (YTMULLMModelOption *option in self.models) {
        if ([option hasPrice]) return YES;
    }
    return NO;
}

- (NSString *)unavailableSelection:(NSString *)selectedModel {
    NSString *trimmed = [selectedModel ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length || [self offersModel:trimmed]) return nil;
    return trimmed;
}

- (NSString *)footerText {
    NSString *scope;
    switch (self.source) {
        case YTMULLMModelListSourceAPIKey:
            scope = YTMULocalized(@"MODEL_LIST_API_KEY", @"The models this API key can use.");
            break;
        case YTMULLMModelListSourceServer:
            scope = YTMULocalized(@"MODEL_LIST_SERVER", @"The models this server lists for your API key.");
            break;
        case YTMULLMModelListSourceOpenCodeWorkspace:
            scope = YTMULocalized(@"MODEL_LIST_OPENCODE_WORKSPACE", @"Only the models enabled for your workspace in the OpenCode console.");
            break;
        case YTMULLMModelListSourceOpenCodeGo:
            scope = YTMULocalized(@"MODEL_LIST_OPENCODE_GO", @"Every model in the Go plan. Go counts each request against its usage limits at these prices.");
            break;
        case YTMULLMModelListSourceOpenCodeCatalog:
            scope = YTMULocalized(@"MODEL_LIST_OPENCODE_NO_KEY", @"Every model OpenCode offers. Enter your API key to list only the ones enabled for your workspace.");
            break;
    }
    NSString *prices = [self hasPrices]
        ? YTMULocalized(@"MODEL_LIST_PRICE_UNIT", @"Prices are in USD per million tokens: input / output.")
        : YTMULocalized(@"MODEL_LIST_NO_PRICES", @"This provider’s model list has no prices.");
    return [NSString stringWithFormat:@"%@\n%@", scope, prices];
}

@end

#pragma mark - Parsers

static NSDictionary *YTMULLMDict(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static NSString *YTMULLMNonEmptyString(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

YTMULLMModelOption *YTMULLMModelOptionFromCatalogEntry(id entry) {
    NSDictionary *dict = YTMULLMDict(entry);
    NSString *identifier = YTMULLMNonEmptyString(dict[@"id"]);
    if (!identifier) return nil;
    NSNumber *input = nil, *output = nil;
    NSDictionary *text = YTMULLMDict(YTMULLMDict(dict[@"cost"])[@"text"]);
    if (text) {
        // OpenCode: USD per million tokens.
        input = YTMULLMPriceNumber(YTMULLMDict(text[@"input"])[@"price"], 1);
        output = YTMULLMPriceNumber(YTMULLMDict(text[@"output"])[@"price"], 1);
    } else {
        // OpenRouter: USD per token.
        NSDictionary *pricing = YTMULLMDict(dict[@"pricing"]);
        input = YTMULLMPriceNumber(pricing[@"prompt"], 1e6);
        output = YTMULLMPriceNumber(pricing[@"completion"], 1e6);
    }
    return [[YTMULLMModelOption alloc] initWithIdentifier:identifier inputPrice:input outputPrice:output];
}

// `type` values of OpenAI-compatible list entries that are not chat models:
// OpenCode's (embedding, image, video, realtime, transcription, decision)
// and LM Studio's (embeddings).
static BOOL YTMULLMIsNonChatType(id type) {
    NSString *value = [YTMULLMNonEmptyString(type) lowercaseString];
    if (!value) return NO;
    static NSSet *nonChat;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        nonChat = [NSSet setWithArray:@[@"embedding", @"embeddings", @"image", @"video", @"realtime", @"transcription", @"decision", @"audio", @"tts", @"rerank"]];
    });
    return [nonChat containsObject:value];
}

NSArray<YTMULLMModelOption *> *YTMULLMParseOpenAIModelList(id json, BOOL openCodeHost) {
    NSDictionary *dict = YTMULLMDict(json);
    id data = dict[@"data"];
    if (![data isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *options = [NSMutableArray array];
    for (id entry in data) {
        NSDictionary *model = YTMULLMDict(entry);
        if (!model || YTMULLMIsNonChatType(model[@"type"])) continue;
        YTMULLMModelOption *option = YTMULLMModelOptionFromCatalogEntry(model);
        if (!option) continue;
        if (openCodeHost && [option isFree]) continue;
        [options addObject:option];
    }
    return options;
}

NSArray<YTMULLMModelOption *> *YTMULLMParseAnthropicModelList(id json) {
    id data = YTMULLMDict(json)[@"data"];
    if (![data isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *options = [NSMutableArray array];
    for (id entry in data) {
        NSString *identifier = YTMULLMNonEmptyString(YTMULLMDict(entry)[@"id"]);
        if (identifier) [options addObject:[[YTMULLMModelOption alloc] initWithIdentifier:identifier inputPrice:nil outputPrice:nil]];
    }
    return options;
}

NSArray<YTMULLMModelOption *> *YTMULLMParseGeminiModelList(id json) {
    id models = YTMULLMDict(json)[@"models"];
    if (![models isKindOfClass:[NSArray class]]) return @[];
    static NSRegularExpression *notText;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        notText = [NSRegularExpression regularExpressionWithPattern:@"(?:^veo-|^imagen-|^aqa$|embedding|-tts$|-tts-|(?:^|-)image(?:$|-))"
                                                            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSMutableArray *options = [NSMutableArray array];
    for (id entry in models) {
        NSDictionary *model = YTMULLMDict(entry);
        id methods = model[@"supportedGenerationMethods"];
        if ([methods isKindOfClass:[NSArray class]] && ![methods containsObject:@"generateContent"]) continue;
        NSString *name = YTMULLMNonEmptyString(model[@"name"]);
        if ([name hasPrefix:@"models/"]) name = [name substringFromIndex:7];
        if (!name.length) continue;
        if ([notText firstMatchInString:name options:0 range:NSMakeRange(0, name.length)]) continue;
        [options addObject:[[YTMULLMModelOption alloc] initWithIdentifier:name inputPrice:nil outputPrice:nil]];
    }
    return options;
}

#pragma mark - URLs

static NSString *YTMULLMTrimmedBase(NSString *raw, NSString *fallback) {
    NSString *trimmed = [raw ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    return trimmed.length ? trimmed : fallback;
}

static NSString *YTMULLMDropSuffix(NSString *value, NSString *suffix) {
    if (![value.lowercaseString hasSuffix:suffix]) return value;
    NSString *dropped = [value substringToIndex:value.length - suffix.length];
    while ([dropped hasSuffix:@"/"]) dropped = [dropped substringToIndex:dropped.length - 1];
    return dropped;
}

// Same root the OpenAI-compatible provider derives /responses and
// /chat/completions from.
NSString *YTMULLMOpenAIModelsURL(NSString *baseURL) {
    NSString *base = YTMULLMTrimmedBase(baseURL, @"https://api.openai.com/v1");
    base = YTMULLMDropSuffix(YTMULLMDropSuffix(base, @"/responses"), @"/chat/completions");
    if (!base.length) base = @"https://api.openai.com/v1";
    return [base stringByAppendingString:@"/models"];
}

// The Anthropic provider accepts a host root, a `/v1` root or the full
// messages URL; the model list sits next to `messages`.
NSString *YTMULLMAnthropicModelsURL(NSString *baseURL) {
    NSString *base = YTMULLMTrimmedBase(baseURL, @"https://api.anthropic.com");
    NSString *root = YTMULLMDropSuffix(base, @"/messages");
    if (root.length == base.length) root = [base.lowercaseString hasSuffix:@"/v1"] ? base : [base stringByAppendingString:@"/v1"];
    // A limit well above the number of models Anthropic has, so the first
    // page is the whole list (the default page is 20).
    return [root stringByAppendingString:@"/models?limit=1000"];
}

// Bare host or the `/v1beta` root, like the Gemini provider. The largest
// page Google allows (the default is 50).
NSString *YTMULLMGeminiModelsURL(NSString *baseURL) {
    NSString *base = YTMULLMDropSuffix(YTMULLMTrimmedBase(baseURL, @"https://generativelanguage.googleapis.com"), @"/v1beta");
    if (!base.length) base = @"https://generativelanguage.googleapis.com";
    return [base stringByAppendingString:@"/v1beta/models?pageSize=1000"];
}

#pragma mark - Fetching

static NSError *YTMULLMModelListError(YTMUTranslationErrorCode code, NSString *message) {
    return YTMUTranslationMakeError(code, message);
}

void YTMULLMFetchModelList(NSString *provider, void (^completion)(YTMULLMModelList *list, NSError *error)) {
    void (^finish)(YTMULLMModelList *, NSError *) = ^(YTMULLMModelList *list, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(list, error); });
    };
    if ([provider isEqualToString:YTMUTranslationProviderOpenCode]) {
        [[[YTMUOpenCodeProvider alloc] init] fetchModelListWithCompletion:completion];
        return;
    }

    YTMULLMEndpoint *endpoint = nil;
    NSString *url = nil;
    YTMULLMModelListSource source = YTMULLMModelListSourceAPIKey;
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionaryWithObject:@"application/json" forKey:@"Accept"];
    if ([provider isEqualToString:YTMUTranslationProviderOpenAI]) {
        endpoint = [[[YTMUOpenAIProvider alloc] init] settingsEndpointForPurpose:@"models"];
        url = YTMULLMOpenAIModelsURL(endpoint.baseURL);
        source = YTMULLMModelListSourceServer;
        headers[@"Authorization"] = [@"Bearer " stringByAppendingString:endpoint.apiKey ?: @""];
    } else if ([provider isEqualToString:YTMUTranslationProviderAnthropic]) {
        endpoint = [[[YTMUAnthropicProvider alloc] init] settingsEndpoint];
        url = YTMULLMAnthropicModelsURL(endpoint.baseURL);
        headers[@"x-api-key"] = endpoint.apiKey ?: @"";
        headers[@"anthropic-version"] = @"2023-06-01";
    } else if ([provider isEqualToString:YTMUTranslationProviderGemini]) {
        endpoint = [[[YTMUGeminiProvider alloc] init] settingsEndpoint];
        url = YTMULLMGeminiModelsURL(endpoint.baseURL);
        // In a header, like the requests: never in the URL.
        headers[@"x-goog-api-key"] = endpoint.apiKey ?: @"";
    } else {
        finish(nil, YTMULLMModelListError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"%@ has no model list", provider]));
        return;
    }
    if (!endpoint.apiKey.length) {
        finish(nil, YTMULLMModelListError(YTMUTranslationErrorMissingAPIKey, YTMULocalized(@"TRANSLATION_MODEL_NEED_KEY", @"Enter your API key first")));
        return;
    }
    NSURL *requestURL = [NSURL URLWithString:url];
    if (!requestURL.host.length) {
        finish(nil, YTMULLMModelListError(YTMUTranslationErrorUnknown, [NSString stringWithFormat:@"Invalid base URL: %@", endpoint.baseURL]));
        return;
    }
    [headers addEntriesFromDictionary:endpoint.extraHeaders ?: @{}];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:requestURL];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = 20.0;
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:name];
    }];
    BOOL openCodeHost = YTMUOpenCodeIsOpenCodeURL(url);
    NSString *label = [endpoint.label stringByAppendingString:@" model list"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *networkError) {
        if (networkError) { finish(nil, networkError); return; }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status < 200 || status >= 300) { finish(nil, YTMUTranslationHTTPError(label, status, data, 200)); return; }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:[NSDictionary class]]) {
            finish(nil, YTMULLMModelListError(YTMUTranslationErrorParse, [label stringByAppendingString:@": not JSON"]));
            return;
        }
        NSArray *models;
        if ([provider isEqualToString:YTMUTranslationProviderGemini]) models = YTMULLMParseGeminiModelList(json);
        else if ([provider isEqualToString:YTMUTranslationProviderAnthropic]) models = YTMULLMParseAnthropicModelList(json);
        else models = YTMULLMParseOpenAIModelList(json, openCodeHost);
        finish([[YTMULLMModelList alloc] initWithModels:models source:source], nil);
    }] resume];
}
