// DupWarn.h says what this is. The hooks half: the Add to playlist action hands over the track, the
// sheet's table binder hands over the rows, and Spotify's URLSession delegates hand over the JSON the
// name-to-playlist map is read from. The sheet's classes are Swift ones under dotted ObjC names, so
// MSHookMessageEx stands in for %hook.
#import "Core/SGCore.h"
#import <substrate.h>
#import "Shared/Player/PlayerState.h"
#import "DupWarn.h"

static NSString *const kSuffix = @" ⚠️重複";
static char kBaseKey, kColorKey, kURIKey, kSniffKey;
static __weak UITableView *sg_table;
static NSRegularExpression *sg_countRe;

// The experimental "no badge yet" marker: gray, next to the count, saying which stage the row is
// stuck at. sg_marked says whether the visible text is base plus one of those markers.
static BOOL sg_marked(NSString *current, NSString *base) {
    if (![current hasPrefix:base]) return NO;
    NSString *rest = [current substringFromIndex:base.length];
    return [rest hasPrefix:@" ?"] || [rest hasPrefix:@" ⚠️"];
}

static void sg_mark(UILabel *label, NSString *base, NSString *suffix) {
    label.text = [base stringByAppendingString:suffix];
    label.textColor = UIColor.secondaryLabelColor;
}

// Experimental handoff diagnostics: why execute: could not hand over a track (:ivar/:nil/:err/
// :<class>), and whether the track in use is a guess from the player (≈ on the markers).
static NSString *sg_execNote;
static BOOL sg_guessed;
// Experimental sniff diagnostics: delegate calls seen, tasks completed, JSON answers parsed. The
// ?登録 marker carries them as c/d/j so a stalled registry says where the pipeline stopped.
static NSUInteger sg_sniffCalls, sg_sniffDone, sg_jsonSeen;
// Experimental: the last few parsed JSON answers, one line each, read by SGPasteDump's DUPWARN
// section: which URL, its top keys, and how many playlist-ish strings it held.
static NSMutableArray<NSString *> *sg_jsonNotes;

static void countStrings(id node, NSUInteger depth, NSUInteger *left, NSUInteger *spotify, NSUInteger *playlist, NSUInteger *maxDepth) {
    if (!*left || depth > 60) return;
    (*left)--;
    if (depth > *maxDepth) *maxDepth = depth;
    if ([node isKindOfClass:NSString.class]) {
        NSString *s = node;
        if (![s hasPrefix:@"spotify:"]) return;
        (*spotify)++;
        if ([s hasPrefix:@"spotify:playlist:"] ||
            [s rangeOfString:@"^spotify:user:[^:]+:playlist:" options:NSRegularExpressionSearch].location != NSNotFound) (*playlist)++;
        return;
    }
    if ([node isKindOfClass:NSDictionary.class]) {
        for (id v in [node allValues]) countStrings(v, depth + 1, left, spotify, playlist, maxDepth);
    } else if ([node isKindOfClass:NSArray.class]) {
        for (id v in node) countStrings(v, depth + 1, left, spotify, playlist, maxDepth);
    }
}

NSString *SGDupWarnDebugNotes(void) {
    return sg_jsonNotes.count ? [sg_jsonNotes componentsJoinedByString:@"\n"] : @"(no JSON answers parsed yet)";
}

// The row is an Encore ListRow: its subtitle label is the count ("923曲"), its title the playlist's
// name, and the row's accessibility label holds both ("mi. 923曲"). The labels' known
// accessibilityIdentifiers find them; the plain label walk is only a fallback and skips hidden
// views, because a hidden "ビデオ" tag label otherwise wins the longest-label guess.
static BOOL sg_within(UIView *v, NSString *identifier) {
    for (UIView *u = v.superview; u; u = u.superview) {
        if ([u.accessibilityIdentifier isEqualToString:identifier]) return YES;
    }
    return NO;
}

static BOOL sg_visible(UIView *v) {
    for (UIView *u = v; u; u = u.superview) {
        if (u.hidden || u.alpha < 0.01) return NO;
    }
    return YES;
}

static void badge(UITableView *table, UITableViewCell *cell) {
    __block UILabel *countLabel, *nameLabel, *fallbackCount, *fallbackName;
    __block NSString *rowLabel;
    __block NSUInteger longest = 0;
    SGForEachView(cell.contentView, ^(UIView *v) {
        if (!rowLabel && [v.accessibilityIdentifier isEqualToString:@"Playlist.Row.AddToPlaylist"]) rowLabel = v.accessibilityLabel;
        if (![v isKindOfClass:UILabel.class]) return;
        UILabel *label = (UILabel *)v;
        NSString *identifier = label.accessibilityIdentifier;
        if ([identifier isEqualToString:@"EncoreConsumerMobile.View.Granular.Subtitle"] ||
            [identifier isEqualToString:@"EncoreConsumerMobile.View.Granular.Subtitle-internal"] ||
            sg_within(label, @"EncoreConsumerMobile.View.Granular.Subtitle")) { countLabel = label; return; }
        if (sg_within(label, @"EncoreConsumerMobile.View.Granular.Title")) { nameLabel = label; return; }
        if (!sg_visible(label)) return;
        NSString *text = [label.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!text.length) return;
        if ([sg_countRe firstMatchInString:text options:0 range:NSMakeRange(0, text.length)]) {
            if (!fallbackCount || label.font.pointSize < fallbackCount.font.pointSize) fallbackCount = label;
        } else if (text.length > longest) {
            longest = text.length;
            fallbackName = label;
        }
    });
    if (!countLabel) countLabel = fallbackCount;
    if (!nameLabel) nameLabel = fallbackName;
    if (!countLabel) return;
    NSString *base = objc_getAssociatedObject(countLabel, &kBaseKey);
    NSString *current = countLabel.text ?: @"";
    if (base && ([current isEqualToString:[base stringByAppendingString:kSuffix]] || sg_marked(current, base))) {
        current = base;
    } else {
        base = current;
        objc_setAssociatedObject(countLabel, &kBaseKey, base, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(countLabel, &kColorKey, countLabel.textColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (![countLabel.text isEqualToString:base]) countLabel.text = base;
    UIColor *plain = objc_getAssociatedObject(countLabel, &kColorKey);
    if (plain && countLabel.textColor != plain) countLabel.textColor = plain;
    NSString *name = nameLabel.text;
    if (!name.length && rowLabel.length && countLabel.text.length && [rowLabel hasSuffix:countLabel.text]) {
        name = [rowLabel substringToIndex:rowLabel.length - countLabel.text.length];
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" .・、 "]];
    }
    // Experimental: when there is no badge, the row says why (removed in the final build).
    if (!name.length) { sg_mark(countLabel, base, @" ?名"); return; }

    NSString *digits = [base stringByReplacingOccurrencesOfString:@"[^0-9]" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, base.length)];
    NSNumber *count = digits.length ? @(digits.integerValue) : nil;
    NSString *uri = SGDupWarnPlaylistURI(name, count);
    objc_setAssociatedObject(cell, &kURIKey, uri, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!SGDupWarnActive()) { sg_mark(countLabel, base, sg_execNote.length ? [@" ?曲" stringByAppendingString:sg_execNote] : @" ?曲"); return; }
    NSString *approx = sg_guessed ? @"≈" : @"";
    if (!uri) {
        // ?登録c/d/j: registry empty, with the sniff pipeline's counters; ?照合c/d/j: registered
        // playlists exist but this row matches none.
        NSString *stage = SGDupWarnRegistryCount() ? @" ?照合" : @" ?登録";
        NSString *pipe = [NSString stringWithFormat:@"c%lu/d%lu/j%lu", (unsigned long)sg_sniffCalls, (unsigned long)sg_sniffDone, (unsigned long)sg_jsonSeen];
        sg_mark(countLabel, base, [[stage stringByAppendingString:pipe] stringByAppendingString:approx]);
        return;
    }
    SGDupState state = SGDupWarnState(uri);
    if (state == SGDupUnknown) { SGDupWarnCheck(uri); sg_mark(countLabel, base, [@" ?確認" stringByAppendingString:approx]); return; }
    if (state == SGDupFound) {
        countLabel.text = [[base stringByAppendingString:kSuffix] stringByAppendingString:approx];
        countLabel.textColor = UIColor.systemOrangeColor;
    }
}

static void (*sg_origWillDisplay)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *);
static void sg_willDisplay(id self, SEL _cmd, UITableView *table, UITableViewCell *cell, NSIndexPath *path) {
    sg_origWillDisplay(self, _cmd, table, cell, path);
    sg_table = table;
    @try { badge(table, cell); }
    @catch (__unused id error) {}
}

// The track the sheet is for is the action's `url`: a spotify:track: URI or a link holding one.
static NSString *trackURIOf(id url) {
    NSString *text = [url isKindOfClass:NSURL.class] ? ((NSURL *)url).absoluteString
        : [url isKindOfClass:NSString.class] ? url : nil;
    if (!text) return nil;
    NSRange mark = [text rangeOfString:@"spotify:track:[0-9A-Za-z]{22}" options:NSRegularExpressionSearch];
    if (mark.location == NSNotFound) {
        mark = [text rangeOfString:@"/track/([0-9A-Za-z]{22})" options:NSRegularExpressionSearch];
        if (mark.location == NSNotFound) return nil;
        NSString *identifier = [text substringWithRange:NSMakeRange(mark.location + 7, 22)];
        return [@"spotify:track:" stringByAppendingString:identifier];
    }
    return [text substringWithRange:mark];
}

static void (*sg_origExecute)(id, SEL, id);
static void sg_execute(id self, SEL _cmd, id argument) {
    @try {
        Ivar ivar = class_getInstanceVariable([self class], "url");
        if (!ivar) {
            sg_execNote = @":ivar";
        } else {
            id value = object_getIvar(self, ivar);
            NSString *uri = trackURIOf(value);
            if (uri) {
                sg_execNote = nil;
                sg_guessed = NO;
                SGDupWarnSetTrack(uri);
            } else {
                NSString *kind = value ? NSStringFromClass([value class]) : @"nil";
                if (kind.length > 14) kind = [kind substringToIndex:14];
                sg_execNote = [@":" stringByAppendingString:kind];
                SGLog(@"dupwarn: add-to-playlist action without a track URL (%@)", kind);
            }
        }
    }
    @catch (__unused id error) { sg_execNote = @":err"; }
    sg_origExecute(self, _cmd, argument);
}

static void (*sg_origViewDidLoad)(id, SEL);
static void sg_viewDidLoad(id self, SEL _cmd) {
    sg_origViewDidLoad(self, _cmd);
    SGDupWarnSheetOpened();
    sg_guessed = NO;
    // The sheet also opens without the Add to playlist action (the player's save button). With no
    // action heard from, the track is guessed from the player; a guessed track shows ≈.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (SGDupWarnActive()) return;
        NSString *uri = SGURIString(SGPlayerState().track.URI);
        if (![uri hasPrefix:@"spotify:track:"]) return;
        sg_guessed = YES;
        SGDupWarnSetTrack(uri);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter postNotificationName:SGDupWarnCheckedNotification object:nil];
        });
    });
}

// Spotify's own answers, through the same delegates AdBlock reads them by. Complete JSON bodies are
// scanned for playlist entries; the registry keeps what rows later match by name and count.
static void (*sg_origLoaderData)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *);
static void (*sg_origHTTPData)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *);
static void (*sg_origLoaderDone)(id, SEL, NSURLSession *, NSURLSessionTask *, NSError *);
static void (*sg_origHTTPDone)(id, SEL, NSURLSession *, NSURLSessionTask *, NSError *);

static void sniff(NSURLSessionTask *task, NSData *data) {
    if (![task.currentRequest.URL.host containsString:@"spotify"]) return;
    sg_sniffCalls++;
    NSMutableData *buffer = objc_getAssociatedObject(task, &kSniffKey);
    if (!buffer) {
        buffer = [NSMutableData new];
        objc_setAssociatedObject(task, &kSniffKey, buffer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (data.length && buffer.length <= 16 * 1024 * 1024) [buffer appendData:data];
}

static void sniffEnd(NSURLSessionTask *task, NSError *error) {
    NSData *buffer = objc_getAssociatedObject(task, &kSniffKey);
    if (buffer) { objc_setAssociatedObject(task, &kSniffKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); sg_sniffDone++; }
    if (error || buffer.length < 100) return;
    NSURL *source = task.currentRequest.URL;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        id json = [NSJSONSerialization JSONObjectWithData:buffer options:0 error:nil];
        if (!json) return;
        sg_jsonSeen++;
        NSUInteger left = 300000, spotify = 0, playlist = 0, maxDepth = 0;
        countStrings(json, 0, &left, &spotify, &playlist, &maxDepth);
        NSString *keys = @"";
        if ([json isKindOfClass:NSDictionary.class]) {
            NSArray *all = ((NSDictionary *)json).allKeys;
            keys = [[all subarrayWithRange:NSMakeRange(0, MIN(8, all.count))] componentsJoinedByString:@","];
        }
        if (!sg_jsonNotes) sg_jsonNotes = [NSMutableArray array];
        [sg_jsonNotes addObject:[NSString stringWithFormat:@"%@%@ keys=[%@] spotify=%lu playlists=%lu depth=%lu",
                                 source.host, source.path, keys, (unsigned long)spotify, (unsigned long)playlist, (unsigned long)maxDepth]];
        while (sg_jsonNotes.count > 5) [sg_jsonNotes removeObjectAtIndex:0];
        SGDupWarnRegisterJSON(json, source);
    });
}

static void sg_loaderData(id self, SEL _cmd, NSURLSession *session, NSURLSessionDataTask *task, NSData *data) {
    sg_origLoaderData(self, _cmd, session, task, data);
    sniff(task, data);
}
static void sg_httpData(id self, SEL _cmd, NSURLSession *session, NSURLSessionDataTask *task, NSData *data) {
    sg_origHTTPData(self, _cmd, session, task, data);
    sniff(task, data);
}
static void sg_loaderDone(id self, SEL _cmd, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
    sniffEnd(task, error);
    sg_origLoaderDone(self, _cmd, session, task, error);
}
static void sg_httpDone(id self, SEL _cmd, NSURLSession *session, NSURLSessionTask *task, NSError *error) {
    sniffEnd(task, error);
    sg_origHTTPDone(self, _cmd, session, task, error);
}

static void hook(NSString *className, SEL selector, IMP replacement, IMP *original) {
    Class cls = NSClassFromString(className);
    Method method = cls ? class_getInstanceMethod(cls, selector) : nil;
    if (!method) { SGLog(@"dupwarn: %@ %@ missing", className, NSStringFromSelector(selector)); return; }
    MSHookMessageEx(cls, selector, replacement, original);
}

%ctor {
    sg_countRe = [NSRegularExpression regularExpressionWithPattern:@"^[0-9０-９.,]+ ?(曲|songs?|tracks?)$" options:NSRegularExpressionCaseInsensitive error:nil];
    SGRequireClasses(@[@"PlaylistCuration_AddToPlaylistImpl.ATPAddToPlaylistAction",
                       @"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder",
                       @"PlaylistCuration_AddToPlaylistImpl.ATPViewController"]);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPAddToPlaylistAction", @selector(execute:), (IMP)sg_execute, (IMP *)&sg_origExecute);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder", @selector(tableView:willDisplayCell:forRowAtIndexPath:), (IMP)sg_willDisplay, (IMP *)&sg_origWillDisplay);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPViewController", @selector(viewDidLoad), (IMP)sg_viewDidLoad, (IMP *)&sg_origViewDidLoad);
    hook(@"SPTDataLoaderService", @selector(URLSession:dataTask:didReceiveData:), (IMP)sg_loaderData, (IMP *)&sg_origLoaderData);
    hook(@"SPTDataLoaderService", @selector(URLSession:task:didCompleteWithError:), (IMP)sg_loaderDone, (IMP *)&sg_origLoaderDone);
    hook(@"_TtC26Connectivity_HttpClientKit20HttpClientURLSession", @selector(URLSession:dataTask:didReceiveData:), (IMP)sg_httpData, (IMP *)&sg_origHTTPData);
    hook(@"_TtC26Connectivity_HttpClientKit20HttpClientURLSession", @selector(URLSession:task:didCompleteWithError:), (IMP)sg_httpDone, (IMP *)&sg_origHTTPDone);
    [NSNotificationCenter.defaultCenter addObserverForName:SGDupWarnCheckedNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) {
        NSString *uri = [note.object isKindOfClass:NSString.class] ? note.object : nil;
        for (UITableViewCell *cell in sg_table.visibleCells) {
            NSString *shown = objc_getAssociatedObject(cell, &kURIKey);
            if (!uri || !shown || [shown isEqual:uri]) {
                UITableView *table = sg_table;
                if (table) badge(table, cell);
            }
        }
    }];
}
