// DupWarn.h says what this is. The data half: the added track, the name-to-playlist registry, and
// the per-playlist duplicate check over context-resolve and extended-metadata.
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/AdBlock/Protobuf.h"
#import "DupWarn.h"

NSNotificationName const SGDupWarnCheckedNotification = @"SGDupWarnChecked";

static NSString *const kExtendedMetadata = @"https://spclient.wg.spotify.com/extended-metadata/v0/extended-metadata";
static NSString *const kContextResolve = @"https://spclient.wg.spotify.com/context-resolve/v1/";
// Only the fixed metadata and context service may receive this request's authentication headers.
static BOOL spclientOrigin(NSURL *url) {
    if (!url) return NO;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    return parts && [parts.scheme.lowercaseString isEqualToString:@"https"] &&
           [parts.host.lowercaseString isEqualToString:@"spclient.wg.spotify.com"] &&
           (!parts.port || [parts.port isEqualToNumber:@443]) && !parts.user && !parts.password;
}

@interface SGDupSpclientRedirectGuard : NSObject <NSURLSessionTaskDelegate>
@end
@implementation SGDupSpclientRedirectGuard
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(spclientOrigin(request.URL) ? request : nil);
}
@end

static NSURLSession *spclientReadSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                               delegate:[SGDupSpclientRedirectGuard new] delegateQueue:nil];
    });
    return session;
}

// extended_metadata.proto's TRACK_V4, as SGHapticTrack names it.
static const uint64_t kTrackV4 = 10;
static const NSUInteger kMetaBatch = 100;
static const NSUInteger kMaxContents = 5000;
static const NSTimeInterval kContentsKept = 300;
static const NSTimeInterval kMissingKept = 120;
static const NSTimeInterval kRetryAfter = 60;

@interface SGDupTrack : NSObject
@property (nonatomic, copy) NSString *uri, *name, *artist, *album;
@end
@implementation SGDupTrack
@end

static dispatch_queue_t sg_queue;
// Metadata batches wait on semaphores; they run here so a slow batch never stalls sg_queue's other
// checks. Serial, so batches stay one at a time.
static dispatch_queue_t sg_fetchQueue;
static NSString *sg_added;                 // spotify:track: URI the sheet was opened for
static NSTimeInterval sg_addedAt, sg_sheetAt;
static NSCache<NSString *, SGDupTrack *> *sg_tracks;
// extended-metadata had no answer, remembered with a TTL: a refusal or timeout is transient, so the
// track joins the next check after kMissingKept seconds instead of waiting for a restart.
static NSMutableDictionary<NSString *, NSDate *> *sg_missingAt;
static NSMutableDictionary<NSString *, NSArray<NSString *> *> *sg_contents;
static NSMutableDictionary<NSString *, NSDate *> *sg_contentsAt;
static NSMutableDictionary<NSString *, NSNumber *> *sg_states;   // playlist URI -> settled SGDupState
static NSMutableSet<NSString *> *sg_checking;
static NSMutableDictionary<NSString *, NSDate *> *sg_failedAt;   // playlist URI -> last failed check
static NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *sg_byName;  // lowercased name -> {uri, count}
static NSMutableSet<NSString *> *sg_seenPaths;

#pragma mark - text

// Lowercased, feat./with tails and brackets off, spaces collapsed: "STAY (with Justin Bieber)"
// and "STAY" are the one song.
static NSString *norm(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return nil;
    NSString *t = text.lowercaseString;
    t = [t stringByReplacingOccurrencesOfString:@"\\s*[\\(\\[][^\\)\\]]*[\\)\\]]" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
    t = [t stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, t.length)];
    t = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return t.length ? t : text.lowercaseString;
}

static BOOL validTrackURI(NSString *uri) {
    return [uri isKindOfClass:NSString.class] &&
           [uri rangeOfString:@"^spotify:track:[0-9A-Za-z]{22}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

#pragma mark - added track

static NSObject *sg_addedLock;

// sg_added changes under sg_addedLock (on sg_queue), so the main queue's badge pass never waits on
// a fetch that holds sg_queue.
void SGDupWarnSetTrack(NSString *trackURI) {
    if (!validTrackURI(trackURI)) return;
    dispatch_async(sg_queue, ^{
        @synchronized (sg_addedLock) {
            if ([sg_added isEqualToString:trackURI]) { sg_addedAt = NSDate.timeIntervalSinceReferenceDate; return; }
            sg_added = [trackURI copy];
            sg_addedAt = NSDate.timeIntervalSinceReferenceDate;
        }
        @synchronized (sg_states) { [sg_states removeAllObjects]; }
        [sg_failedAt removeAllObjects];
        [sg_checking removeAllObjects];
        SGLog(@"dupwarn: sheet opened for %@", trackURI);
    });
}

void SGDupWarnSheetOpened(void) {
    dispatch_async(sg_queue, ^{
        sg_sheetAt = NSDate.timeIntervalSinceReferenceDate;
        @synchronized (sg_addedLock) {
            if (sg_added && NSDate.timeIntervalSinceReferenceDate - sg_addedAt > 30) {
                sg_added = nil;
                @synchronized (sg_states) { [sg_states removeAllObjects]; }
            }
        }
    });
}

// Main-queue read for the badge pass.
BOOL SGDupWarnActive(void) {
    @synchronized (sg_addedLock) { return sg_added != nil; }
}

#pragma mark - registry of names

// A playlist URI as written in any JSON answer: today's spotify:playlist:<id> or the old
// spotify:user:<user>:playlist:<id>, normalized to the short form context-resolve takes.
static NSString *playlistURIOf(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    if ([value rangeOfString:@"^spotify:playlist:[0-9A-Za-z]{22}$" options:NSRegularExpressionSearch].location != NSNotFound) return value;
    if ([value rangeOfString:@"^spotify:user:[^:]+:playlist:[0-9A-Za-z]{22}$" options:NSRegularExpressionSearch].location != NSNotFound) {
        return [@"spotify:playlist:" stringByAppendingString:[value substringFromIndex:value.length - 22]];
    }
    return nil;
}

static void walkJSON(id node, NSUInteger depth, NSUInteger *left, NSUInteger *added) {
    if (!*left || depth > 40) return;
    (*left)--;
    if ([node isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = node;
        NSString *uri;
        for (id value in d.allValues) {
            NSString *found = [value isKindOfClass:NSString.class] ? playlistURIOf(value) : nil;
            if (found) { uri = found; break; }
        }
        if (uri) {
            NSString *name = [d[@"name"] isKindOfClass:NSString.class] ? d[@"name"] : ([d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : nil);
            NSNumber *count;
            for (NSString *key in @[@"trackCount", @"totalTracks", @"numberOfTracks", @"itemCount", @"count", @"length", @"total"]) {
                if ([d[key] isKindOfClass:NSNumber.class]) { count = d[key]; break; }
            }
            if (name.length) {
                NSString *key = name.lowercaseString;
                NSMutableArray<NSDictionary *> *list = sg_byName[key];
                if (!list) { list = [NSMutableArray array]; sg_byName[key] = list; }
                BOOL known = NO;
                for (NSDictionary *entry in list) if ([entry[@"uri"] isEqual:uri]) { known = YES; break; }
                if (!known) {
                    [list addObject:count ? @{@"uri": uri, @"count": count} : @{@"uri": uri}];
                    (*added)++;
                }
            }
        }
        for (id value in d.allValues) walkJSON(value, depth + 1, left, added);
    } else if ([node isKindOfClass:NSArray.class]) {
        for (id value in node) walkJSON(value, depth + 1, left, added);
    }
}

void SGDupWarnRegisterJSON(id json, NSURL *source) {
    @synchronized (sg_byName) {
        NSUInteger left = 200000, added = 0;
        walkJSON(json, 0, &left, &added);
        NSString *path = [NSString stringWithFormat:@"%@%@", source.host, source.path];
        if (added && ![sg_seenPaths containsObject:path]) {
            [sg_seenPaths addObject:path];
            SGLog(@"dupwarn: %lu playlists from %@", (unsigned long)added, path);
        } else if (!added && sg_sheetAt && NSDate.timeIntervalSinceReferenceDate - sg_sheetAt < 120 && ![sg_seenPaths containsObject:path]) {
            [sg_seenPaths addObject:path];
            SGLog(@"dupwarn: no playlists in %@", path);
        }
    }
}

// How many playlists the registry holds, for the experimental no-badge marker.
NSUInteger SGDupWarnRegistryCount(void) {
    @synchronized (sg_byName) {
        NSUInteger total = 0;
        for (NSArray *list in sg_byName.allValues) total += list.count;
        return total;
    }
}

NSString *SGDupWarnPlaylistURI(NSString *name, NSNumber *count) {
    if (![name isKindOfClass:NSString.class] || !name.length) return nil;
    @synchronized (sg_byName) {
        NSArray<NSDictionary *> *list = sg_byName[name.lowercaseString];
        if (!list.count) return nil;
        if (list.count == 1) {
            NSNumber *known = list.firstObject[@"count"];
            if (count && known && known.integerValue != count.integerValue) return nil;
            return list.firstObject[@"uri"];
        }
        if (count) {
            for (NSDictionary *entry in list) {
                NSNumber *known = entry[@"count"];
                if (known && known.integerValue == count.integerValue) return entry[@"uri"];
            }
        }
        return nil;
    }
}

#pragma mark - extended-metadata

// BatchedEntityRequest.entity_request, EntityRequest.entity_uri and .query, ExtensionQuery.extension_kind.
enum { kRequestEntity = 2, kEntityURI = 1, kEntityQuery = 2, kQueryKind = 1 };
// BatchedExtensionResponse.extended_metadata; EntityExtensionDataArray.header, .extension_kind and
// .extension_data; EntityExtensionData.header, .entity_uri and .extension_data; Any.type_url and .value.
enum { kReplyArrays = 2, kArrayHeader = 1, kArrayKind = 2, kArrayData = 3, kArrayStatus = 1,
       kDataHeader = 1, kDataURI = 2, kDataAny = 3, kDataStatus = 1, kAnyType = 1, kAnyValue = 2 };
// Track.name, .album and .artist; Album.name; Artist.name.
enum { kTrackName = 2, kTrackAlbum = 3, kTrackArtist = 4, kAlbumName = 2, kArtistName = 2 };
static NSString *const kTrackType = @"type.googleapis.com/spotify.metadata.Track";

static NSArray<SGPBField *> *allOf(NSArray<SGPBField *> *fields, uint32_t number, uint8_t wire) {
    NSMutableArray<SGPBField *> *found = [NSMutableArray array];
    for (SGPBField *field in fields) if (field.number == number && field.wire == wire) [found addObject:field];
    return found;
}

static NSArray<SGPBField *> *messageIn(NSArray<SGPBField *> *fields, uint32_t number) {
    SGPBField *field = allOf(fields, number, 2).firstObject;
    return field ? SGPBParse(field.payload) : nil;
}

static NSString *textIn(NSArray<SGPBField *> *fields, uint32_t number) {
    return SGPBText(allOf(fields, number, 2).firstObject);
}

static NSData *metaRequestBody(NSArray<NSString *> *uris) {
    NSMutableArray<SGPBField *> *entities = [NSMutableArray arrayWithCapacity:uris.count];
    for (NSString *uri in uris) {
        NSData *query = SGPBSerialize(@[SGPBVarint(kQueryKind, kTrackV4)]);
        NSData *entity = SGPBSerialize(@[SGPBString(kEntityURI, uri), SGPBBytes(kEntityQuery, query)]);
        [entities addObject:SGPBBytes(kRequestEntity, entity)];
    }
    return SGPBSerialize(entities);
}

// Keeps a SGDupTrack per answered URI in sg_tracks. Runs on sg_fetchQueue.
static void keepReply(NSData *reply) {
    for (SGPBField *arrayField in allOf(SGPBParse(reply), kReplyArrays, 2)) {
        NSArray<SGPBField *> *array = SGPBParse(arrayField.payload);
        if (!array) continue;
        SGPBField *kind = allOf(array, kArrayKind, 0).firstObject;
        if (kind && kind.varint != kTrackV4) continue;
        for (SGPBField *dataField in allOf(array, kArrayData, 2)) {
            NSArray<SGPBField *> *data = SGPBParse(dataField.payload);
            if (!data) continue;
            NSString *uri = textIn(data, kDataURI);
            if (!validTrackURI(uri)) continue;
            NSArray<SGPBField *> *header = messageIn(data, kDataHeader);
            if (allOf(header, kDataStatus, 0).firstObject.varint != 200) continue;
            NSArray<SGPBField *> *any = messageIn(data, kDataAny);
            if (![textIn(any, kAnyType) isEqualToString:kTrackType]) continue;
            NSArray<SGPBField *> *track = messageIn(any, kAnyValue);
            NSString *name = textIn(track, kTrackName);
            if (!name.length) continue;
            SGDupTrack *meta = [SGDupTrack new];
            meta.uri = uri;
            meta.name = name;
            meta.album = textIn(messageIn(track, kTrackAlbum), kAlbumName);
            NSArray<SGPBField *> *artists = allOf(track, kTrackArtist, 2);
            meta.artist = textIn(SGPBParse(artists.firstObject.payload), kArtistName);
            [sg_tracks setObject:meta forKey:uri];
        }
    }
}

// One batch, one retry on a refusal (the header may have expired; Spotify's next request of its own
// brings a fresh one). `done` runs on sg_fetchQueue with the URIs still missing.
static void fetchMetaBatch(NSArray<NSString *> *uris, BOOL retried, void (^done)(NSArray<NSString *> *missing)) {
    __block NSDictionary<NSString *, NSString *> *headers;
    dispatch_semaphore_t got = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *seen) {
            headers = seen;
            dispatch_semaphore_signal(got);
        });
    });
    dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
    if (!headers) { done(uris); return; }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kExtendedMetadata]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20;
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:name];
    }];
    [request setValue:@"application/x-protobuf" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/x-protobuf" forHTTPHeaderField:@"Accept"];
    request.HTTPBody = metaRequestBody(uris);
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    __block NSData *data;
    __block NSInteger status = 0;
    [[spclientReadSession() dataTaskWithRequest:request completionHandler:^(NSData *body, NSURLResponse *response, NSError *error) {
        data = body;
        status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_semaphore_signal(answered);
    }] resume];
    dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
    if (status == 200 && data.length) {
        keepReply(data);
        NSPredicate *missing = [NSPredicate predicateWithBlock:^BOOL(NSString *uri, NSDictionary *bindings) {
            return ![sg_tracks objectForKey:uri];
        }];
        NSArray<NSString *> *left = [uris filteredArrayUsingPredicate:missing];
        if (left.count && !retried) { fetchMetaBatch(left, YES, done); return; }
        done(left);
        return;
    }
    SGLog(@"dupwarn: extended-metadata status %ld for %lu tracks", (long)status, (unsigned long)uris.count);
    if (!retried) { fetchMetaBatch(uris, YES, done); return; }
    done(uris);
}

// The metadata of every URI, batched. Runs on sg_fetchQueue; `done` runs there too.
static void fetchTracks(NSArray<NSString *> *uris, void (^done)(void)) {
    NSMutableArray<NSString *> *needed = [NSMutableArray array];
    @synchronized (sg_missingAt) {
        for (NSString *uri in uris) {
            NSDate *missed = sg_missingAt[uri];
            if (missed && -missed.timeIntervalSinceNow >= kMissingKept) { [sg_missingAt removeObjectForKey:uri]; missed = nil; }
            if (!validTrackURI(uri) || missed || [sg_tracks objectForKey:uri]) continue;
            [needed addObject:uri];
        }
    }
    if (!needed.count) { done(); return; }
    __block NSUInteger at = 0;
    __block void (^walk)(void);
    walk = ^{
        if (at >= needed.count) { done(); walk = nil; return; }
        NSUInteger take = MIN(kMetaBatch, needed.count - at);
        NSArray<NSString *> *batch = [needed subarrayWithRange:NSMakeRange(at, take)];
        at += take;
        fetchMetaBatch(batch, NO, ^(NSArray<NSString *> *missing) {
            @synchronized (sg_missingAt) {
                for (NSString *uri in missing) sg_missingAt[uri] = NSDate.date;
            }
            walk();
        });
    };
    walk();
}

#pragma mark - playlist contents

// One page of a playlist's context; next_page_url leads to the rest. `done` on sg_queue with the
// track URIs in order and whether the walk completed: a failed page or the page/track cap means the
// list is partial, and a partial list is never cached or settled on.
static void fetchContents(NSString *playlistURI, NSURL *pageURL, NSMutableArray<NSString *> *into, NSUInteger pages, void (^done)(NSArray<NSString *> *, BOOL)) {
    if (pages > 12 || into.count > kMaxContents) { done(into, NO); return; }
    NSURL *url = pageURL ?: [NSURL URLWithString:[kContextResolve stringByAppendingString:playlistURI]];
    if (!spclientOrigin(url)) { done(into, NO); return; }
    SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *headers) {
        dispatch_async(sg_queue, ^{
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
            request.timeoutInterval = 20;
            request.allHTTPHeaderFields = headers;
            [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
            [[spclientReadSession() dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                dispatch_async(sg_queue, ^{
                    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                    id context = status == 200 && data.length && data.length <= 16 * 1024 * 1024 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                    NSArray *pageList = [context isKindOfClass:NSDictionary.class] && [context[@"pages"] isKindOfClass:NSArray.class] ? context[@"pages"] : nil;
                    if (!pageList.count) {
                        SGLog(@"dupwarn: context-resolve status %ld for %@", (long)status, playlistURI);
                        done(into.count ? into : nil, NO);
                        return;
                    }
                    NSString *next;
                    for (id page in pageList) {
                        if (![page isKindOfClass:NSDictionary.class]) continue;
                        for (id entry in [page[@"tracks"] isKindOfClass:NSArray.class] ? page[@"tracks"] : @[]) {
                            NSString *uri = [entry isKindOfClass:NSDictionary.class] ? entry[@"uri"] : nil;
                            if (validTrackURI(uri)) [into addObject:uri];
                        }
                        id following = page[@"next_page_url"];
                        if ([following isKindOfClass:NSString.class] && [(NSString *)following length]) next = following;
                    }
                    if (!next) { done(into, YES); return; }
                    NSURL *nextURL = [NSURL URLWithString:next relativeToURL:url].absoluteURL;
                    if (!spclientOrigin(nextURL)) { done(into, NO); return; }
                    fetchContents(playlistURI, nextURL, into, pages + 1, done);
                });
            }] resume];
        });
    });
}

#pragma mark - the check

static void settle(NSString *playlistURI, SGDupState state) {
    [sg_checking removeObject:playlistURI];
    if (state != SGDupUnknown) {
        @synchronized (sg_states) { sg_states[playlistURI] = @(state); }
    } else {
        sg_failedAt[playlistURI] = NSDate.date;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:SGDupWarnCheckedNotification object:playlistURI];
    });
}

static void runCheck(NSString *playlistURI, NSString *addedURI) {
    NSArray<NSString *> *contents = sg_contents[playlistURI];
    NSDate *at = sg_contentsAt[playlistURI];
    BOOL fresh = contents && at && -at.timeIntervalSinceNow < kContentsKept;
    void (^withContents)(NSArray<NSString *> *, BOOL) = ^(NSArray<NSString *> *uris, BOOL complete) {
        if (!complete) { settle(playlistURI, SGDupUnknown); return; }
        sg_contents[playlistURI] = uris;
        sg_contentsAt[playlistURI] = NSDate.date;
        if (!uris.count) { settle(playlistURI, SGDupNone); return; }
        dispatch_async(sg_fetchQueue, ^{
            fetchTracks([uris arrayByAddingObject:addedURI], ^{
                dispatch_async(sg_queue, ^{
                    SGDupTrack *addedTrack = [sg_tracks objectForKey:addedURI];
                    if (!addedTrack) { settle(playlistURI, SGDupUnknown); return; }
                    NSString *wantedName = norm(addedTrack.name), *wantedArtist = norm(addedTrack.artist);
                    // Albums compare as-is (lowercased): norm() would call a deluxe edition the same
                    // album, and a deluxe is another album here.
                    NSString *wantedAlbum = [addedTrack.album lowercaseString];
                    SGDupState state = SGDupNone;
                    if (wantedName.length && wantedArtist.length) {
                        for (NSString *uri in uris) {
                            SGDupTrack *other = [sg_tracks objectForKey:uri];
                            if (!other) continue;
                            // The very track again: the playlist has it already, no album question.
                            if ([uri isEqualToString:addedURI]) {
                                state = SGDupFound;
                                SGLog(@"dupwarn: %@ already is in %@", addedTrack.name, playlistURI);
                                break;
                            }
                            if (![norm(other.name) isEqualToString:wantedName] || ![norm(other.artist) isEqualToString:wantedArtist]) continue;
                            // Another track of the same song. Both albums known: only a different one
                            // warns. An album either side lacks: the other track alone warns, as before.
                            NSString *otherAlbum = [other.album lowercaseString];
                            if (wantedAlbum.length && otherAlbum.length && [wantedAlbum isEqualToString:otherAlbum]) continue;
                            state = SGDupFound;
                            SGLog(@"dupwarn: %@ also is in %@ as %@ (%@)", addedTrack.name, playlistURI, other.uri, other.album);
                            break;
                        }
                    }
                    settle(playlistURI, state);
                });
            });
        });
    };
    if (fresh) { withContents(contents, YES); return; }
    fetchContents(playlistURI, nil, [NSMutableArray array], 0, withContents);
}

void SGDupWarnCheck(NSString *playlistURI) {
    if (!playlistURI.length) return;
    dispatch_async(sg_queue, ^{
        NSString *addedURI;
        @synchronized (sg_addedLock) { addedURI = sg_added; }
        NSNumber *settled;
        @synchronized (sg_states) { settled = sg_states[playlistURI]; }
        if (!addedURI || settled || [sg_checking containsObject:playlistURI]) return;
        NSDate *failed = sg_failedAt[playlistURI];
        if (failed && -failed.timeIntervalSinceNow < kRetryAfter) return;
        [sg_checking addObject:playlistURI];
        runCheck(playlistURI, addedURI);
    });
}

// The badge pass reads it on the main queue while checks write it on sg_queue.
SGDupState SGDupWarnState(NSString *playlistURI) {
    @synchronized (sg_states) {
        NSNumber *state = sg_states[playlistURI];
        return state ? state.integerValue : SGDupUnknown;
    }
}

#pragma mark - setup

static void __attribute__((constructor)) loadDupWarnData(void) {
    sg_queue = dispatch_queue_create("sg.dupwarn", DISPATCH_QUEUE_SERIAL);
    sg_addedLock = [NSObject new];
    sg_fetchQueue = dispatch_queue_create("sg.dupwarn.fetch", DISPATCH_QUEUE_SERIAL);
    sg_tracks = [NSCache new];
    sg_tracks.countLimit = 6000;
    sg_missingAt = [NSMutableDictionary new];
    sg_contents = [NSMutableDictionary new];
    sg_contentsAt = [NSMutableDictionary new];
    sg_states = [NSMutableDictionary new];
    sg_checking = [NSMutableSet new];
    sg_failedAt = [NSMutableDictionary new];
    sg_byName = [NSMutableDictionary new];
    sg_seenPaths = [NSMutableSet new];
}
