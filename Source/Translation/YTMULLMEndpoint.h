#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Which OpenAI wire format to speak.
typedef NS_ENUM(NSInteger, YTMULLMOpenAIAPI) {
    // Responses first; a base URL that answers 404/405 there moves to Chat
    // Completions for the rest of the process. What a user-configured
    // OpenAI-compatible base URL gets.
    YTMULLMOpenAIAPIAuto = 0,
    YTMULLMOpenAIAPIResponses = 1,
    YTMULLMOpenAIAPIChatCompletions = 2,
};

// Everything one LLM request needs to know about where it goes and what
// the model accepts. Each provider used to read these from its own settings
// keys in the middle of building the request, which left no way to send a
// request through the same wire code with a different key, base URL or
// header set. The providers now build one of these from their settings
// (`-settingsEndpoint`) and take one explicitly (`…endpoint:`), so the
// OpenCode router can reuse all three wire formats per model.
@interface YTMULLMEndpoint : NSObject <NSCopying>
@property (nonatomic, copy) NSString *baseURL;   // as configured; each provider normalises it
@property (nonatomic, copy) NSString *apiKey;
@property (nonatomic, copy) NSString *model;
// Prefixes HTTP errors: "<label> 400: …".
@property (nonatomic, copy) NSString *label;
// Sent with every request after the provider's own headers.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *extraHeaders;

// OpenAI families only.
@property (nonatomic) YTMULLMOpenAIAPI openAIAPI;
// `reasoning_effort` (Chat Completions) / `reasoning.effort` (Responses).
@property (nonatomic, copy, nullable) NSString *reasoningEffort;

// `thinking: {type: disabled}` on Anthropic Messages and Chat Completions
// (DeepSeek's spelling; the OpenCode router sets it only where it is known).
@property (nonatomic) BOOL disableThinking;
// Anthropic Messages only: ask for the model's quickest answer — lowest
// effort, thinking off — stepping down to what the model accepts. Set on
// the Anthropic provider's own endpoint; the OpenCode router sets the knobs
// above instead.
@property (nonatomic) BOOL quickestAnswer;

// Never ask for JSON mode (`response_format` / `text.format` /
// `responseMimeType`): the model is known not to support it. The prompts
// already demand JSON and the parsers tolerate fences and prose.
@property (nonatomic) BOOL jsonModeUnsupported;
// Gemini only: leave `temperature` out of generationConfig.
@property (nonatomic) BOOL omitTemperature;

// Added to the request's output-token cap: a reasoning model spends its
// hidden reasoning from the same budget as the answer. The cap is a
// ceiling, not a charge.
@property (nonatomic) NSInteger extraOutputTokens;
// The model's own output limit; 0 = unknown. The cap never exceeds it.
@property (nonatomic) NSInteger outputTokenLimit;

// `requested` + extraOutputTokens, clamped to outputTokenLimit.
- (NSInteger)outputTokensFor:(NSInteger)requested;
// YES when any of the optional per-model knobs above is set — the ones a
// gateway might reject with a 400.
- (BOOL)isTuned;
// A copy without the optional knobs (reasoning, thinking switch, headroom,
// temperature / JSON-mode restrictions stay: those only ever remove fields).
- (instancetype)plainCopy;
@end

NS_ASSUME_NONNULL_END
