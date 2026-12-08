#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// How soon after sending a dropped connection counts as a stale one (seconds).
extern const NSTimeInterval YTMUStaleConnectionWindow;

// Sends `request` on `session` and calls `completion` like a data task does,
// except that a request whose connection is lost (NSURLErrorNetworkConnectionLost)
// within YTMUStaleConnectionWindow of sending is sent once more.
//
// That failure is a pooled keep-alive connection the server had already closed:
// it comes back about 0.1 s after sending, before the server saw anything.
// CFNetwork resends idempotent requests (GET) itself in that case, never a
// POST, and YouTube Music's and NetEase's lookups are POSTs that go out once a
// song, minutes apart, so on a phone the first lookup after a song often
// meets a closed connection.
// A connection lost later, mid-answer, is reported as it is.
void YTMUSendRetryingStaleConnection(NSURLSession *session, NSURLRequest *request,
                                     void (^completion)(NSData *_Nullable data, NSURLResponse *_Nullable response, NSError *_Nullable error));

NS_ASSUME_NONNULL_END
