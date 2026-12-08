#import "YTMUAnthropicProvider.h"
#import "../YTMUPromptBuilder.h"
#import "../YTMULLMTextUtils.h"
#import "../../Utils/YTMUSettings.h"

static NSString *const YTMUAnthropicDefaultBaseURL = @"https://api.anthropic.com";

// Construct the messages endpoint URL from the configured base. Empty /
// missing → official api.anthropic.com. We accept whatever shape the user
// pastes (host root, host with /v1, full /v1/messages path) so a custom
// proxy like https://anthropic.my-gateway.com or
// https://my-gateway/anthropic/v1 both work without surprise.
static NSString *YTMUAnthropicMessagesURL(NSString *raw) {
    NSString *trimmed = [raw ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasSuffix:@"/"]) trimmed = [trimmed substringToIndex:trimmed.length - 1];
    if (!trimmed.length) trimmed = YTMUAnthropicDefaultBaseURL;
    if ([trimmed hasSuffix:@"/v1/messages"]) return trimmed;
    if ([trimmed hasSuffix:@"/messages"]) return trimmed;
    if ([trimmed hasSuffix:@"/v1"]) return [trimmed stringByAppendingString:@"/messages"];
    return [trimmed stringByAppendingString:@"/v1/messages"];
}

static NSError *YTMUAnthropicError(YTMUTranslationErrorCode code, NSString *message) {
    return YTMUTranslationMakeError(code, message ?: @"Anthropic translation failed");
}

// Parse Anthropic's Server-Sent Events response and accumulate the
// model's text output. With `"stream": true` the Messages endpoint sends
// a sequence of JSON events:
//
//   event: content_block_delta
//   data: {"type":"content_block_delta","index":0,
//          "delta":{"type":"text_delta","text":"Hello"}}
//
// Every text_delta is concatenated. message_start / message_stop / usage
// events are ignored; message_delta is read for the stop reason, so an
// answer cut off at max_tokens (or refused) is reported as such instead
// of as unparseable JSON. `outError` is also set for an explicit
// `event: error` payload, so the caller can surface it the same way a
// non-2xx HTTP status is surfaced.
static NSString *YTMUAnthropicAccumulateSSE(NSData *data, NSInteger maxTokens, NSError **outError) {
    NSMutableString *accumulated = [NSMutableString string];
    __block NSError *error = nil;
    YTMUSSEEnumerateJSONEvents(data, ^(NSDictionary *json) {
        // Every field below comes off the wire (possibly via a user-configured
        // proxy), so JSON null / wrong-typed values are real inputs. NSNull
        // does not respond to isEqualToString: / length — type-check before
        // touching anything.
        id typeValue = json[@"type"];
        NSString *type = [typeValue isKindOfClass:[NSString class]] ? typeValue : @"";
        if ([type isEqualToString:@"content_block_delta"]) {
            NSDictionary *delta = json[@"delta"];
            if ([delta isKindOfClass:[NSDictionary class]]) {
                id deltaTypeValue = delta[@"type"];
                NSString *deltaType = [deltaTypeValue isKindOfClass:[NSString class]] ? deltaTypeValue : @"";
                NSString *text = delta[@"text"];
                if ([deltaType isEqualToString:@"text_delta"] && [text isKindOfClass:[NSString class]]) {
                    [accumulated appendString:text];
                }
            }
        } else if ([type isEqualToString:@"message_delta"]) {
            // {"type":"message_delta","delta":{"stop_reason":"end_turn"|"max_tokens"|"refusal"},…}
            NSDictionary *delta = json[@"delta"];
            id stopValue = [delta isKindOfClass:[NSDictionary class]] ? delta[@"stop_reason"] : nil;
            NSString *stop = [stopValue isKindOfClass:[NSString class]] ? stopValue : @"";
            if (error) return;
            if ([stop isEqualToString:@"max_tokens"]) {
                // No text at all: the budget went on (hidden) thinking.
                error = YTMUAnthropicError(YTMUTranslationErrorTruncated, accumulated.length
                    ? @"Claude stopped at its output token limit before finishing"
                    : [NSString stringWithFormat:@"The model used its whole %ld-token output limit before answering (reasoning took it all)", (long)maxTokens]);
            } else if ([stop isEqualToString:@"refusal"]) {
                error = YTMUAnthropicError(YTMUTranslationErrorContentBlocked, @"Claude declined to answer this request");
            }
        } else if ([type isEqualToString:@"error"]) {
            NSDictionary *err = json[@"error"];
            // `?:` is not enough here: JSON null arrives as NSNull, which is
            // non-nil, and an NSNull inside NSError's userInfo surfaces as a
            // non-string localizedDescription downstream.
            id rawMessage = [err isKindOfClass:[NSDictionary class]] ? err[@"message"] : nil;
            NSString *msg = ([rawMessage isKindOfClass:[NSString class]] && [rawMessage length]) ? rawMessage : @"Anthropic stream error";
            error = YTMUAnthropicError(YTMUTranslationErrorHTTPStatus, msg);
        }
    });
    if (outError) *outError = error;
    return [accumulated copy];
}

// What `quickestAnswer` asks for, quickest first. Claude Haiku 5.5 takes
// thinking off outright; Sonnet 5.5 refuses that with a 400 but takes
// `between_tools`, which in a one-turn request with no tools means no
// thinking; Opus 5.5 cannot turn thinking off, only lower its effort;
// Haiku / Sonnet 4.5 refuse `effort` and take only the plain request. A
// refused step costs one quick 400 (nothing is generated or billed), and
// the step each model settles on is remembered for the run.
typedef NS_ENUM(NSInteger, YTMUAnthropicQuickStep) {
    YTMUAnthropicQuickStepThinkingOff = 0,
    YTMUAnthropicQuickStepBetweenTools,
    YTMUAnthropicQuickStepLowEffort,
    YTMUAnthropicQuickStepPlain,
};

static NSMutableDictionary<NSString *, NSNumber *> *YTMUAnthropicQuickSteps(void) {
    static NSMutableDictionary<NSString *, NSNumber *> *steps;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ steps = [NSMutableDictionary dictionary]; });
    return steps;
}

static YTMUAnthropicQuickStep YTMUAnthropicQuickStepForModel(NSString *model) {
    @synchronized (YTMUAnthropicQuickSteps()) {
        return (YTMUAnthropicQuickStep)[YTMUAnthropicQuickSteps()[model ?: @""] integerValue];
    }
}

static void YTMUAnthropicRememberQuickStep(NSString *model, YTMUAnthropicQuickStep step) {
    @synchronized (YTMUAnthropicQuickSteps()) {
        YTMUAnthropicQuickSteps()[model ?: @""] = @(step);
    }
}

static NSString *YTMUAnthropicQuickStepName(YTMUAnthropicQuickStep step) {
    switch (step) {
        case YTMUAnthropicQuickStepThinkingOff: return @"effort low, thinking off";
        case YTMUAnthropicQuickStepBetweenTools: return @"effort low, thinking between_tools";
        case YTMUAnthropicQuickStepLowEffort: return @"effort low";
        case YTMUAnthropicQuickStepPlain: return @"plain";
    }
    return @"plain";
}

@implementation YTMUAnthropicProvider

- (NSString *)providerName {
    return YTMUTranslationProviderAnthropic;
}

- (NSString *)modelIdentifier {
    return YTMUSettingsString(@"translationModel_anthropic", YTMUTranslationDefaultModelForProvider(YTMUTranslationProviderAnthropic));
}

- (YTMULLMEndpoint *)settingsEndpoint {
    YTMULLMEndpoint *endpoint = [[YTMULLMEndpoint alloc] init];
    endpoint.baseURL = YTMUSettingsString(@"translationBaseUrl_anthropic", YTMUAnthropicDefaultBaseURL);
    endpoint.apiKey = YTMUSettingsString(@"translationApiKey_anthropic", @"");
    endpoint.model = [self modelIdentifier];
    endpoint.label = @"Anthropic API";
    endpoint.quickestAnswer = YES;
    return endpoint;
}

// The one request path. Newer Claude models reject the assistant-prefill
// trick that used to seed `{` (HTTP 400 "This model does not support
// assistant message prefill") and `temperature` (HTTP 400 "temperature is
// deprecated for this model"), so neither is sent: the system prompt's
// "JSON only" rule plus the parsers' substring fallbacks carry the format.
// `max_tokens` is a ceiling, not a target — billing is per generated
// token; 8192 covers whole-song translations (~3k tokens worst observed)
// and bounds a runaway loop. Streaming keeps NSURLSession's per-chunk
// timeout reset alive through long generations (the old 60 s
// non-streaming budget was cut close on long songs).
- (void)sendSystem:(NSString *)system
              user:(NSString *)user
          endpoint:(YTMULLMEndpoint *)endpoint
        completion:(void (^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    YTMUAnthropicQuickStep step = endpoint.quickestAnswer ? YTMUAnthropicQuickStepForModel(endpoint.model) : YTMUAnthropicQuickStepPlain;
    [self sendSystem:system user:user endpoint:endpoint quickStep:step completion:completion];
}

- (void)sendSystem:(NSString *)system
              user:(NSString *)user
          endpoint:(YTMULLMEndpoint *)endpoint
         quickStep:(YTMUAnthropicQuickStep)step
        completion:(void (^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    NSInteger maxTokens = [endpoint outputTokensFor:8192];
    NSMutableDictionary *body = [@{
        @"model": endpoint.model ?: @"",
        @"max_tokens": @(maxTokens),
        @"system": system ?: @"",
        @"messages": @[@{@"role": @"user", @"content": user ?: @""}],
        @"stream": @YES,
    } mutableCopy];
    if (endpoint.disableThinking) body[@"thinking"] = @{@"type": @"disabled"};
    if (endpoint.quickestAnswer && step != YTMUAnthropicQuickStepPlain) {
        body[@"output_config"] = @{@"effort": @"low"};
        if (step == YTMUAnthropicQuickStepThinkingOff) body[@"thinking"] = @{@"type": @"disabled"};
        else if (step == YTMUAnthropicQuickStepBetweenTools) body[@"thinking"] = @{@"type": @"between_tools"};
    }
    NSMutableDictionary *headers = [@{
        @"x-api-key": endpoint.apiKey ?: @"",
        @"anthropic-version": @"2023-06-01",
        @"Accept": @"text/event-stream",
    } mutableCopy];
    if (endpoint.extraHeaders) [headers addEntriesFromDictionary:endpoint.extraHeaders];
    NSString *label = endpoint.label;
    YTMULLMPostJSON(YTMUAnthropicMessagesURL(endpoint.baseURL), headers, body, 120.0, ^(NSData *data, NSInteger status, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        if (status == 400 && endpoint.quickestAnswer && step != YTMUAnthropicQuickStepPlain) {
            YTMUAnthropicQuickStep next = step + 1;
            YTMUTranslationLog(@"%@ model=%@ refused \"%@\" (400); asking with \"%@\"",
                               label, endpoint.model, YTMUAnthropicQuickStepName(step), YTMUAnthropicQuickStepName(next));
            YTMUAnthropicRememberQuickStep(endpoint.model, next);
            [self sendSystem:system user:user endpoint:endpoint quickStep:next completion:completion];
            return;
        }
        if (status < 200 || status >= 300) {
            YTMUTranslationLog(@"%@ failed status=%ld model=%@", label, (long)status, endpoint.model);
            completion(nil, YTMUTranslationHTTPError(label, status, data, 300));
            return;
        }
        NSError *streamError = nil;
        NSString *text = YTMUAnthropicAccumulateSSE(data, maxTokens, &streamError);
        if (streamError) {
            YTMUTranslationLog(@"%@ stream error: %@", label, streamError.localizedDescription);
            completion(nil, streamError);
            return;
        }
        completion(text ?: @"", nil);
    });
}

- (void)translateRequest:(YTMUTranslationRequest *)request
              completion:(void (^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion {
    [self translateRequest:request endpoint:[self settingsEndpoint] completion:completion];
}

- (void)translateRequest:(YTMUTranslationRequest *)request
                endpoint:(YTMULLMEndpoint *)endpoint
              completion:(void (^)(NSArray<NSString *> * _Nullable, NSError * _Nullable))completion {
    NSString *model = endpoint.model;
    if (!endpoint.apiKey.length) {
        YTMUTranslationLog(@"%@ skipped: missing API key model=%@", endpoint.label, model.length ? model : @"<empty>");
        completion(nil, YTMUAnthropicError(YTMUTranslationErrorMissingAPIKey, [NSString stringWithFormat:@"%@ key is empty", endpoint.label]));
        return;
    }
    YTMUTranslationLog(@"%@ start model=%@ lines=%lu", endpoint.label, model, (unsigned long)request.lines.count);
    NSUInteger expected = request.lines.count;

    [self sendSystem:[YTMUPromptBuilder systemPromptForRequest:request]
                user:[YTMUPromptBuilder userPromptForRequest:request]
            endpoint:endpoint
          completion:^(NSString *text, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        // parseLinesFromJSON tolerates markdown fences and prefatory prose.
        NSArray *parsed = [YTMUPromptBuilder parseLinesFromJSON:text expected:expected];
        if (!parsed) {
            NSUInteger headLen = MIN((NSUInteger)80, text.length);
            NSString *head = headLen ? [text substringToIndex:headLen] : @"";
            NSString *tail = text.length > 80 ? [text substringFromIndex:text.length - 80] : @"";
            YTMUTranslationLog(@"%@ parse failed lines=%lu textLen=%lu head=%@ tail=%@",
                               endpoint.label, (unsigned long)expected, (unsigned long)text.length, head, tail);
            completion(nil, YTMUAnthropicError(YTMUTranslationErrorParse, [NSString stringWithFormat:@"Could not parse JSON from the %@ response", endpoint.label]));
            return;
        }
        YTMUTranslationLog(@"%@ success translatedLines=%lu", endpoint.label, (unsigned long)parsed.count);
        completion(parsed, nil);
    }];
}

#pragma mark - YTMULLMCompletionProvider

- (NSString *)llmModelIdentity {
    return [NSString stringWithFormat:@"%@:%@", [self providerName], [self modelIdentifier]];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                           model:(NSString *)model
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    YTMULLMEndpoint *endpoint = [self settingsEndpoint];
    if (model.length) endpoint.model = model;
    [self completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode
                          endpoint:endpoint completion:completion];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    [self completeWithSystemPrompt:systemPrompt userPrompt:userPrompt expectJSONMode:expectJSONMode
                          endpoint:[self settingsEndpoint] completion:completion];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                        endpoint:(YTMULLMEndpoint *)endpoint
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion {
    if (!endpoint.apiKey.length) {
        completion(nil, YTMUAnthropicError(YTMUTranslationErrorMissingAPIKey, [NSString stringWithFormat:@"%@ key is empty", endpoint.label]));
        return;
    }
    // Callers parse the JSON themselves; `expectJSONMode` has no wire
    // equivalent on this API.
    [self sendSystem:systemPrompt user:userPrompt endpoint:endpoint completion:^(NSString *text, NSError *error) {
        if (error) {
            completion(nil, error);
            return;
        }
        if (!text.length) {
            completion(nil, YTMUAnthropicError(YTMUTranslationErrorEmptyResponse, [NSString stringWithFormat:@"%@ returned an empty completion", endpoint.label]));
            return;
        }
        completion(text, nil);
    }];
}

@end
