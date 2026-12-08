// A POST whose connection is closed before any answer (the keep-alive
// connection a phone reuses minutes after the last song) is sent once more;
// a second drop, or a drop that comes late, is reported as it is.
#import "YTMUTestKit.h"
#import "YTMUTestHTTPServer.h"
#import "Utils/YTMUStaleConnectionRetry.h"
#import "Translation/YTMULLMTextUtils.h"

static NSMutableURLRequest *StalePost(YTMUTestHTTPServer *server) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseURL stringByAppendingString:@"/youtubei/v1/next"]]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 8.0;
    request.HTTPBody = [@"{\"videoId\":\"v\"}" dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    return request;
}

YTMU_TEST(StaleConnection_droppedPostIsSentOnceMore) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setJSONResponse:@{@"ok": @YES} status:200];
    server.dropFirstRequests = 1;
    __block NSInteger status = -1; __block NSError *error = nil; __block NSData *body = nil; __block BOOL done = NO;
    YTMUSendRetryingStaleConnection([NSURLSession sharedSession], StalePost(server), ^(NSData *d, NSURLResponse *r, NSError *e) {
        status = [r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0;
        error = e; body = d; done = YES;
    });
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^{ return done; }));
    YTMU_ASSERT(error == nil);
    YTMU_ASSERT_EQ_INT(status, 200);
    YTMU_ASSERT(body.length > 0);
    YTMU_ASSERT_EQ_INT((NSInteger)server.requests.count, 2);
    YTMU_ASSERT([server.requests.lastObject.method isEqualToString:@"POST"]);
    YTMU_ASSERT([server.requests.lastObject.body isEqualToData:server.requests.firstObject.body]);
    [server stop];
}

YTMU_TEST(StaleConnection_onlyOnce) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setJSONResponse:@{@"ok": @YES} status:200];
    server.dropFirstRequests = 5;
    __block NSError *error = nil; __block BOOL done = NO;
    YTMUSendRetryingStaleConnection([NSURLSession sharedSession], StalePost(server), ^(NSData *d, NSURLResponse *r, NSError *e) {
        error = e; done = YES;
    });
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^{ return done; }));
    YTMU_ASSERT(error != nil);
    YTMU_ASSERT_EQ_INT((NSInteger)server.requests.count, 2);
    [server stop];
}

// A connection lost after the server has held the request a while is not a
// stale one: the request may have been acted on, and a retry would double the
// wait the lyrics chain relies on each source to bound.
YTMU_TEST(StaleConnection_lateDropIsNotRetried) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setJSONResponse:@{@"ok": @YES} status:200];
    server.dropFirstRequests = 1;
    server.responseDelay = YTMUStaleConnectionWindow + 0.3;
    __block NSError *error = nil; __block BOOL done = NO;
    YTMUSendRetryingStaleConnection([NSURLSession sharedSession], StalePost(server), ^(NSData *d, NSURLResponse *r, NSError *e) {
        error = e; done = YES;
    });
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^{ return done; }));
    YTMU_ASSERT(error != nil);
    YTMU_ASSERT_EQ_INT((NSInteger)server.requests.count, 1);
    [server stop];
}

// The LLM helper every translation / lookup request goes through.
YTMU_TEST(StaleConnection_llmPostIsSentOnceMore) {
    YTMUTestHTTPServer *server = [YTMUTestHTTPServer start];
    [server setJSONResponse:@{@"answer": @"x"} status:200];
    server.dropFirstRequests = 1;
    __block NSInteger status = -1; __block NSError *error = nil; __block BOOL done = NO;
    YTMULLMPostJSON([server.baseURL stringByAppendingString:@"/v1/chat/completions"], @{}, @{@"model": @"m"}, 8.0, ^(NSData *d, NSInteger s, NSError *e) {
        status = s; error = e; done = YES;
    });
    YTMU_ASSERT(YTMUTestWaitUntil(10, ^{ return done; }));
    YTMU_ASSERT(error == nil);
    YTMU_ASSERT_EQ_INT(status, 200);
    YTMU_ASSERT_EQ_INT((NSInteger)server.requests.count, 2);
    [server stop];
}
