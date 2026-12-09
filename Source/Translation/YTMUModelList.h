#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// One model a provider's model list offers, with its price when the list
// carries one. Prices are USD per million tokens.
@interface YTMULLMModelOption : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, strong, readonly, nullable) NSNumber *inputPricePerMillion;
@property (nonatomic, strong, readonly, nullable) NSNumber *outputPricePerMillion;
- (instancetype)initWithIdentifier:(NSString *)identifier
                        inputPrice:(nullable NSNumber *)inputPricePerMillion
                       outputPrice:(nullable NSNumber *)outputPricePerMillion NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
// Both prices are known.
- (BOOL)hasPrice;
// Both prices are known and zero.
- (BOOL)isFree;
// "$0.10 / $0.50" (input / output), the localized "Free", or nil when the
// list gave no price.
- (nullable NSString *)priceLabel;
@end

// Whose models a list names, which is what the picker's footer tells the
// user. Each provider answers what it can: the list itself never guesses.
typedef NS_ENUM(NSInteger, YTMULLMModelListSource) {
    // Anthropic / Gemini, asked with the user's key: the models that key
    // can use.
    YTMULLMModelListSourceAPIKey = 0,
    // An OpenAI-compatible server, asked with the user's key: whatever its
    // `/models` answers (a relay's per-token allow-list, OpenRouter's whole
    // catalog, …).
    YTMULLMModelListSourceServer,
    // OpenCode Zen, asked with the user's key: only the models enabled for
    // the key's workspace in the OpenCode console (the public catalog lists
    // every model).
    YTMULLMModelListSourceOpenCodeWorkspace,
    // OpenCode Go, asked with the user's key: every model of the plan (Go's
    // list is the same with or without a key).
    YTMULLMModelListSourceOpenCodeGo,
    // OpenCode without a key: the whole public catalog.
    YTMULLMModelListSourceOpenCodeCatalog,
};

@interface YTMULLMModelList : NSObject
// Sorted by identifier, case-insensitively; one entry per identifier.
@property (nonatomic, copy, readonly) NSArray<YTMULLMModelOption *> *models;
@property (nonatomic, readonly) YTMULLMModelListSource source;
- (instancetype)initWithModels:(NSArray<YTMULLMModelOption *> *)models source:(YTMULLMModelListSource)source NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (NSArray<NSString *> *)identifiers;
- (nullable YTMULLMModelOption *)modelWithIdentifier:(nullable NSString *)identifier;
- (BOOL)offersModel:(nullable NSString *)identifier;
// Any model carries a price.
- (BOOL)hasPrices;
// The configured model when this list does not offer it (a model disabled
// in the console, retired, or typed by hand), else nil. Fetching a list
// never changes a setting: the picker shows this model apart, still
// selected, until the user picks another.
- (nullable NSString *)unavailableSelection:(nullable NSString *)selectedModel;
// Localized: whose models these are, and what the prices mean (or that
// the provider's list has none).
- (NSString *)footerText;
@end

// The parsers, for a decoded `/models` response. Unusable entries are
// skipped; an unexpected shape gives an empty array.
//
// OpenAI-compatible `/models`: `data[].id`. Prices are read where the
// server sends them: OpenRouter's `pricing.prompt` / `pricing.completion`
// (USD per token) and OpenCode's `cost.text.input.price` /
// `cost.text.output.price` (USD per million). Entries whose `type` names a
// non-chat model (embedding, image, …) are left out. `openCodeHost`: the
// server is OpenCode's gateway, which serves free models only to its own
// apps, so those are left out too.
NSArray<YTMULLMModelOption *> *YTMULLMParseOpenAIModelList(id _Nullable json, BOOL openCodeHost);
// Anthropic `/v1/models`: `data[].id`; no prices.
NSArray<YTMULLMModelOption *> *YTMULLMParseAnthropicModelList(id _Nullable json);
// Gemini `/v1beta/models`: `models[].name` without "models/", only models
// that offer generateContent and produce text (TTS, image, video,
// embedding and AQA models also list generateContent or are no use for
// translation); no prices.
NSArray<YTMULLMModelOption *> *YTMULLMParseGeminiModelList(id _Nullable json);
// One catalog entry (OpenAI-compatible / OpenCode shape) → option, or nil
// without an id.
YTMULLMModelOption *_Nullable YTMULLMModelOptionFromCatalogEntry(id _Nullable entry);
// The model-list URL for a configured base URL, normalised the way each
// provider normalises it for its requests.
NSString *YTMULLMOpenAIModelsURL(NSString *_Nullable baseURL);
NSString *YTMULLMAnthropicModelsURL(NSString *_Nullable baseURL);
NSString *YTMULLMGeminiModelsURL(NSString *_Nullable baseURL);

// The models the settings screen offers for `provider` (Anthropic, Gemini,
// OpenAI-compatible or OpenCode), asked with that provider's own key, base
// URL and plan from the settings. Never changes a setting. Completion on
// the main queue.
void YTMULLMFetchModelList(NSString *provider, void (^completion)(YTMULLMModelList *_Nullable list, NSError *_Nullable error));

NS_ASSUME_NONNULL_END
