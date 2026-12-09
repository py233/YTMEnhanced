#import <Foundation/Foundation.h>
#import "../YTMUTranslationTypes.h"
#import "../YTMULLMEndpoint.h"
#import "../YTMUModelList.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// OpenCode's two plans: the Go subscription and Zen (pay-as-you-go
// credits). One key and one model id either way; the plan only picks the
// gateway's base URL.
extern NSString *const YTMUOpenCodePlanGo;    // @"go"
extern NSString *const YTMUOpenCodePlanZen;   // @"zen"
NSString *YTMUOpenCodeBaseURLForPlan(NSString *_Nullable plan);

// Any URL on opencode.ai (or a subdomain).
BOOL YTMUOpenCodeIsOpenCodeURL(NSString *_Nullable url);

// What every request to OpenCode carries: `x-opencode-session` (Go answers
// 400 MissingSessionID without it) and a User-Agent naming this tweak (the
// Console asks clients to identify themselves). One session id per kind of
// request per app run: requests of one kind share their system prompt, so
// one session lets the gateway route them together and reuse its prompt
// cache.
extern NSString *const YTMUOpenCodePurposeTranslate;
NSString *YTMUOpenCodePurposeForSystemPrompt(NSString *_Nullable systemPrompt);
NSString *YTMUOpenCodeSessionID(NSString *purpose);
NSDictionary<NSString *, NSString *> *YTMUOpenCodeClientHeaders(NSString *purpose);

// Launch-time migration: an OpenAI-compatible setup pointed at opencode.ai
// (the only way there before this provider existed, and broken since Go
// started requiring the session header) moves to the OpenCode provider,
// key, model and plan carried over. The OpenAI-compatible settings are
// left as they were. Runs once per settings dictionary. Returns YES when
// it changed something.
BOOL YTMUOpenCodeMigrateSettings(NSMutableDictionary<NSString *, id> *settings);

#ifdef __cplusplus
}
#endif

// OpenCode Go / Zen. Not an API of its own: the gateway serves each model on
// that model's native API (Chat Completions or Responses for most, Anthropic
// Messages for Claude / Qwen / MiniMax, generateContent for Gemini) and its
// public model catalog (`<base>/v1/models`) says which, together with what
// each model accepts. This provider reads the catalog, picks the route, and
// sends the request through the matching provider's wire code with the
// OpenCode headers and the cheapest reasoning setting the model allows —
// lyrics translation gains nothing from long reasoning, and a reasoning
// model left at its default can spend the whole output budget thinking and
// answer nothing.
@interface YTMUOpenCodeProvider : NSObject <YTMUTranslationProvider, YTMULLMCompletionProvider>

// Replaces the plan's base URL (the host tests point it at a local server).
@property (nonatomic, copy, nullable) NSString *endpointBaseURL;

// The configured plan's base URL (or endpointBaseURL).
- (NSString *)planBaseURL;

// What the settings screen's model picker lists: the chat models the
// configured plan serves to other apps, with their prices (USD per million
// tokens, from the catalog's `cost.text`). Asked with the API key when one
// is set, because then Zen answers only the models enabled for the key's
// workspace in the OpenCode console (Go answers its whole plan either way);
// without a key, the public catalog. Always fetched afresh, never cached
// for routing (a keyed list is a subset of the catalog). Completion on the
// main queue.
- (void)fetchModelListWithCompletion:(void (^)(YTMULLMModelList *_Nullable list, NSError *_Nullable error))completion;

// Drops every cached catalog and remembered per-model fallback.
+ (void)resetCachesForTesting;

@end

NS_ASSUME_NONNULL_END
