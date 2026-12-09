#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const YTMUTranslationStrategyVersion;

extern NSString *const YTMUTranslationProviderGoogle;
extern NSString *const YTMUTranslationProviderAnthropic;
extern NSString *const YTMUTranslationProviderGemini;
extern NSString *const YTMUTranslationProviderOpenAI;
// OpenCode Go / Zen: routes each model to its native API (see YTMUOpenCodeProvider).
extern NSString *const YTMUTranslationProviderOpenCode;

extern NSString *const YTMUTranslationErrorDomain;

// The model each LLM provider uses when the user has not picked one. The
// provider, the manager's attribution label and the settings picker all
// read this so they cannot drift apart. Google Translate has no model
// and returns @"".
NSString *YTMUTranslationDefaultModelForProvider(NSString *providerName);

BOOL YTMUTranslationDebugLoggingEnabled(void);
void YTMUTranslationLogImpl(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
// Macro so argument expressions are skipped entirely when logging is off.
#define YTMUTranslationLog(...) do { if (YTMUTranslationDebugLoggingEnabled()) YTMUTranslationLogImpl(__VA_ARGS__); } while (0)

typedef NS_ENUM(NSInteger, YTMUTranslationErrorCode) {
    YTMUTranslationErrorUnknown        = 1,
    YTMUTranslationErrorNetwork        = 2,
    YTMUTranslationErrorParse          = 3,
    YTMUTranslationErrorLineCount      = 4,
    YTMUTranslationErrorMissingAPIKey  = 5,
    YTMUTranslationErrorEmptyResponse  = 6,
    YTMUTranslationErrorHTTPStatus     = 7,
    // The model stopped at its output token limit; the text is unusable.
    YTMUTranslationErrorTruncated      = 8,
    // The provider's safety filter refused this content.
    YTMUTranslationErrorContentBlocked = 9,
};

// NSNumber (the HTTP status) in the userInfo of YTMUTranslationErrorHTTPStatus
// errors that came from a real HTTP response; absent for stream-level
// error events. The translator's retry policy reads it.
extern NSString *const YTMUTranslationErrorHTTPStatusKey;

NSError *YTMUTranslationMakeError(YTMUTranslationErrorCode code, NSString *_Nullable message);
// "<label> <status>: <first bodyLimit characters of body>", status in userInfo.
NSError *YTMUTranslationHTTPError(NSString *label, NSInteger status, NSData *_Nullable body, NSUInteger bodyLimit);

@interface YTMUTranslationRequest : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSArray<NSString *> *artists;
@property (nonatomic, copy) NSString *targetLanguageCode;       // e.g. "zh-Hans", "auto"
@property (nonatomic, copy) NSString *resolvedTargetLanguage;   // human-readable, e.g. "Simplified Chinese"
@property (nonatomic, copy) NSArray<NSString *> *lines;
// Indexes into `lines` that follow a blank or symbols-only line of the song
// (a stanza break, YouTube Music's "♪"). Those lines are not sent: the prompt
// shows the break as an unnumbered blank line, so the model has no empty
// entry it could fill with the next line's translation.
@property (nonatomic, copy, nullable) NSIndexSet *breaksBefore;
@end

@protocol YTMULLMCompletionProvider <NSObject>
// Generic single-turn chat completion. Used by the title normalizer to ask
// the LLM for canonical song metadata. Implementors should request JSON
// output when expectJSONMode is YES (the caller will do best-effort parsing
// either way). Returns the raw assistant text on success.
- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion;
@optional
// The model that answers, as "<provider>:<model>". What a model answered is
// cached under it (title clean-up, description lyrics), so another model
// asks again instead of reading the first one's answers.
- (NSString *)llmModelIdentity;
// The same request answered by `model` instead of the configured one; key,
// base URL and plan stay the provider's own. The lyrics lookup model
// (`lyricsLookupModel_<provider>`) goes through here.
- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                           model:(NSString *)model
                      completion:(void(^)(NSString *_Nullable text, NSError *_Nullable error))completion;
@end

#ifdef __cplusplus
extern "C" {
#endif
// The provider's -llmModelIdentity, or @"" when it has none.
NSString *YTMULLMModelIdentity(id<YTMULLMCompletionProvider> _Nullable provider);
#ifdef __cplusplus
}
#endif

@protocol YTMUTranslationProvider <NSObject>
- (NSString *)providerName;       // matches the YTMUTranslationProvider* constants above
- (NSString *)modelIdentifier;    // for cache keying
- (void)translateRequest:(YTMUTranslationRequest *)request
              completion:(void(^)(NSArray<NSString *> *_Nullable lines, NSError *_Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
