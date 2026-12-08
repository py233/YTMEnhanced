#import "YTMUStaleConnectionRetry.h"

const NSTimeInterval YTMUStaleConnectionWindow = 2.0;

static void YTMUSendAttempt(NSURLSession *session, NSURLRequest *request, BOOL mayRetry,
                            void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    NSDate *sent = [NSDate date];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (mayRetry && [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorNetworkConnectionLost
            && -[sent timeIntervalSinceNow] < YTMUStaleConnectionWindow) {
            YTMUSendAttempt(session, request, NO, completion);
            return;
        }
        completion(data, response, error);
    }] resume];
}

void YTMUSendRetryingStaleConnection(NSURLSession *session, NSURLRequest *request,
                                     void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    YTMUSendAttempt(session, request, YES, completion);
}
