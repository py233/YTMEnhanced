#import "YTMULLMEndpoint.h"

@implementation YTMULLMEndpoint

- (instancetype)init {
    self = [super init];
    if (self) {
        _baseURL = @"";
        _apiKey = @"";
        _model = @"";
        _label = @"LLM API";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    YTMULLMEndpoint *copy = [[[self class] allocWithZone:zone] init];
    copy.baseURL = self.baseURL;
    copy.apiKey = self.apiKey;
    copy.model = self.model;
    copy.label = self.label;
    copy.extraHeaders = self.extraHeaders;
    copy.openAIAPI = self.openAIAPI;
    copy.reasoningEffort = self.reasoningEffort;
    copy.disableThinking = self.disableThinking;
    copy.quickestAnswer = self.quickestAnswer;
    copy.jsonModeUnsupported = self.jsonModeUnsupported;
    copy.omitTemperature = self.omitTemperature;
    copy.extraOutputTokens = self.extraOutputTokens;
    copy.outputTokenLimit = self.outputTokenLimit;
    return copy;
}

- (NSInteger)outputTokensFor:(NSInteger)requested {
    NSInteger tokens = requested + MAX((NSInteger)0, self.extraOutputTokens);
    if (self.outputTokenLimit > 0) tokens = MIN(tokens, self.outputTokenLimit);
    return MAX((NSInteger)1, tokens);
}

- (BOOL)isTuned {
    return self.reasoningEffort.length > 0 || self.disableThinking || self.extraOutputTokens > 0;
}

- (instancetype)plainCopy {
    YTMULLMEndpoint *copy = [self copy];
    copy.reasoningEffort = nil;
    copy.disableThinking = NO;
    copy.quickestAnswer = NO;
    copy.extraOutputTokens = 0;
    return copy;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@ %@ model=%@ base=%@ api=%ld effort=%@ thinkingOff=%d extra=%ld>",
            NSStringFromClass([self class]), self.label, self.model, self.baseURL, (long)self.openAIAPI,
            self.reasoningEffort ?: @"-", self.disableThinking, (long)self.extraOutputTokens];
}

@end
