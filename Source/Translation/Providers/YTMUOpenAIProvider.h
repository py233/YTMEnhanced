#import <Foundation/Foundation.h>
#import "../YTMUTranslationTypes.h"
#import "../YTMULLMEndpoint.h"

NS_ASSUME_NONNULL_BEGIN

@interface YTMUOpenAIProvider : NSObject <YTMUTranslationProvider, YTMULLMCompletionProvider>

// The user's OpenAI-compatible settings as an endpoint. `purpose` names the
// kind of request (it only matters for an opencode.ai base URL, whose
// gateway wants a session id per conversation).
- (YTMULLMEndpoint *)settingsEndpointForPurpose:(NSString *)purpose;

// The protocol methods above, against an explicit endpoint.
- (void)translateRequest:(YTMUTranslationRequest *)request
                endpoint:(YTMULLMEndpoint *)endpoint
              completion:(void (^)(NSArray<NSString *> *_Nullable lines, NSError *_Nullable error))completion;
- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                  expectJSONMode:(BOOL)expectJSONMode
                        endpoint:(YTMULLMEndpoint *)endpoint
                      completion:(void (^)(NSString *_Nullable text, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
