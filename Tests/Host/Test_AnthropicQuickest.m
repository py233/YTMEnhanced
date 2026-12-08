// The Anthropic provider asks for the quickest answer (low effort, thinking
// off) and steps down to what the model accepts.
#import "YTMUTestKit.h"
#import "YTMUTestSettings.h"
#import "YTMUTestHTTPServer.h"
#import "Translation/YTMUTranslationTypes.h"
#import "Translation/Providers/YTMUAnthropicProvider.h"

static NSString *const QuickSSE =
    @"data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"{\\\"ok\\\":true}\"}}\n\n";

static NSDictionary *QuickBody(YTMUTestHTTPRequest *request) {
    return [NSJSONSerialization JSONObjectWithData:request.body ?: [NSData data] options:0 error:nil];
}

static NSString *QuickComplete(void) {
    __block NSString *text = nil; __block BOOL done = NO;
    [[[YTMUAnthropicProvider alloc] init] completeWithSystemPrompt:@"s" userPrompt:@"u" expectJSONMode:YES
        completion:^(NSString *t, NSError *e) { text = t; done = YES; }];
    YTMUTestWaitUntil(5, ^BOOL{ return done; });
    return text;
}

YTMU_TEST(Anthropic_asksLowEffortThinkingOff_andStepsDownWhenRefused) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    // A model that refuses `thinking: disabled` (Sonnet 5.5) but takes
    // `between_tools`.
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        NSDictionary *body = QuickBody(request);
        if ([body[@"thinking"][@"type"] isEqual:@"disabled"]) {
            *status = 400;
            headers[@"Content-Type"] = @"application/json";
            return [@"{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"thinking.type disabled is not supported\"}}" dataUsingEncoding:NSUTF8StringEncoding];
        }
        *status = 200;
        headers[@"Content-Type"] = @"text/event-stream";
        return [QuickSSE dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationProvider": YTMUTranslationProviderAnthropic,
                          @"translationApiKey_anthropic": @"test-key", @"translationBaseUrl_anthropic": server.baseURL,
                          @"translationModel_anthropic": @"claude-quick-test", @"translationDebugLogs": @NO});

    YTMU_ASSERT_EQ_STR(QuickComplete(), @"{\"ok\":true}");
    YTMU_ASSERT_EQ_INT(server.requests.count, 2);
    NSDictionary *first = QuickBody(server.requests[0]);
    NSDictionary *second = QuickBody(server.requests[1]);
    YTMU_ASSERT_EQ_STR(first[@"output_config"][@"effort"], @"low");
    YTMU_ASSERT_EQ_STR(first[@"thinking"][@"type"], @"disabled");
    YTMU_ASSERT_EQ_STR(second[@"output_config"][@"effort"], @"low");
    YTMU_ASSERT_EQ_STR(second[@"thinking"][@"type"], @"between_tools");

    // Remembered: the next request goes straight to what the model took.
    YTMU_ASSERT_EQ_STR(QuickComplete(), @"{\"ok\":true}");
    YTMU_ASSERT_EQ_INT(server.requests.count, 3);
    YTMU_ASSERT_EQ_STR(QuickBody(server.requests[2])[@"thinking"][@"type"], @"between_tools");
    [server stop];
}

YTMU_TEST(Anthropic_modelRefusingEveryKnob_getsThePlainRequest) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    // An older model: refuses `effort` in any form.
    server.responder = ^NSData *(YTMUTestHTTPRequest *request, NSInteger *status, NSMutableDictionary *headers) {
        NSDictionary *body = QuickBody(request);
        if (body[@"output_config"] || body[@"thinking"]) {
            *status = 400;
            return [@"{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"effort is not supported\"}}" dataUsingEncoding:NSUTF8StringEncoding];
        }
        *status = 200;
        headers[@"Content-Type"] = @"text/event-stream";
        return [QuickSSE dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMUTestSetSettings(@{@"YTMUltimateIsEnabled": @YES, @"translationProvider": YTMUTranslationProviderAnthropic,
                          @"translationApiKey_anthropic": @"test-key", @"translationBaseUrl_anthropic": server.baseURL,
                          @"translationModel_anthropic": @"claude-old-test", @"translationDebugLogs": @NO});
    YTMU_ASSERT_EQ_STR(QuickComplete(), @"{\"ok\":true}");
    YTMU_ASSERT_EQ_INT(server.requests.count, 4);
    NSDictionary *last = QuickBody(server.requests[3]);
    YTMU_ASSERT(!last[@"output_config"] && !last[@"thinking"], "the last request should be plain, got %@", last);
    [server stop];
}
