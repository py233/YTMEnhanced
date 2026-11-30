#import <Foundation/Foundation.h>
#import "../YTMUTranslationTypes.h"
#import "../YTMULLMEndpoint.h"

NS_ASSUME_NONNULL_BEGIN

@interface YTMUGeminiProvider : NSObject <YTMUTranslationProvider, YTMULLMCompletionProvider>

// The user's Gemini settings as an endpoint.
- (YTMULLMEndpoint *)settingsEndpoint;

// The protocol methods, against an explicit endpoint (the OpenCode router
// sends generateContent-family models through here).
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
