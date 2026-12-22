// Temporary diagnostic (never ship): log spclient write requests, to learn how Spotify adds a track
// to a playlist (for a save-location feature). Method, URL, header names and the body's first bytes
// only; header values, which carry the account's authentication, are never logged.
#import "Core/SGCore.h"

static BOOL interesting(NSURLRequest *request) {
    NSString *host = request.URL.host.lowercaseString;
    return [host hasSuffix:@"spotify.com"] && ![request.HTTPMethod isEqualToString:@"GET"];
}

static void logRequest(NSURLRequest *request) {
    if (!interesting(request)) return;
    NSData *body = request.HTTPBody;
    NSUInteger shown = MIN(body.length, (NSUInteger)512);
    NSString *hex = shown ? [[body subdataWithRange:NSMakeRange(0, shown)] description] : @"";
    SGLog(@"saveloc probe: %@ %@ headers=%@ body=%lu bytes %@",
          request.HTTPMethod, request.URL.absoluteString,
          [request.allHTTPHeaderFields.allKeys componentsJoinedByString:@","],
          (unsigned long)body.length, hex);
}

%hook NSURLSession
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))handler {
    logRequest(request);
    if (!interesting(request) || !handler) return %orig;
    return %orig(request, ^(NSData *data, NSURLResponse *response, NSError *error) {
        SGLog(@"saveloc probe: -> %ld %@ %lu bytes",
              (long)[(NSHTTPURLResponse *)response statusCode], request.URL.absoluteString,
              (unsigned long)data.length);
        handler(data, response, error);
    });
}
- (NSURLSessionUploadTask *)uploadTaskWithRequest:(NSURLRequest *)request fromData:(NSData *)bodyData {
    if (interesting(request) && !request.HTTPBody && bodyData) {
        NSMutableURLRequest *copy = [request mutableCopy];
        copy.HTTPBody = bodyData;
        logRequest(copy);
    } else {
        logRequest(request);
    }
    return %orig;
}
%end

%ctor {
    %init;
    SGLog(@"saveloc probe: on");
}
