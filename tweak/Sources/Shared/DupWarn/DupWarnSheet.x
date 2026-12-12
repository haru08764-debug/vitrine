// DupWarn.h says what this is. The hooks half: the Add to playlist action hands over the track, the
// sheet's table binder hands over the rows. This diagnostic inspects only explicitly typed model
// fields on the sheet. The sheet's classes are Swift ones under dotted ObjC names, so
// MSHookMessageEx stands in for %hook.
#import "Core/SGCore.h"
#import <substrate.h>
#import "Shared/Player/PlayerState.h"
#import "DupWarn.h"

static NSString *const kSuffix = @" ⚠️重複";
static char kBaseKey, kColorKey, kURIKey;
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
// The sheet uses Swift models. Absent encodings and inline value types are never read as objects.
static NSMutableArray<NSString *> *sg_modelNotes;
static NSRegularExpression *sg_playlistURIRe;

static Ivar modelIvar(id owner, const char *name) {
    return owner ? class_getInstanceVariable(object_getClass(owner), name) : NULL;
}

static id typedObjectIvar(id owner, Ivar ivar) {
    const char *encoding = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return encoding && encoding[0] == '@' && encoding[1] != '?' ? object_getIvar(owner, ivar) : nil;
}

// Report metadata only. Never invoke arbitrary accessors or print a model, a string value, or an ID.
static void noteModel(id owner, const char *name) {
    if (!owner) return;
    Ivar ivar = modelIvar(owner, name);
    const char *encoding = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    id model = typedObjectIvar(owner, ivar);
    Class cls = model ? object_getClass(model) : Nil;
    NSMutableArray<NSString *> *properties = [NSMutableArray array];
    NSMutableArray<NSString *> *uriFields = [NSMutableArray array];
    if (cls) {
        unsigned count = 0;
        objc_property_t *list = class_copyPropertyList(cls, &count);
        for (unsigned i = 0; i < MIN(count, 24u); i++) {
            const char *property = property_getName(list[i]);
            if (property) [properties addObject:[NSString stringWithUTF8String:property]];
        }
        free(list);
        // Probe only declared identifier fields, never recurse into unrelated objects.
        for (NSString *field in @[@"uri", @"URI", @"url", @"URL", @"playlistURI", @"playlistURL"]) {
            id raw = typedObjectIvar(model, modelIvar(model, field.UTF8String));
            if (!raw) {
                NSString *backing = [@"_" stringByAppendingString:field];
                raw = typedObjectIvar(model, modelIvar(model, backing.UTF8String));
            }
            NSString *value = SGURIString(raw);
            if (value.length && value.length <= 256 &&
                [sg_playlistURIRe numberOfMatchesInString:value options:0 range:NSMakeRange(0, value.length)]) {
                [uriFields addObject:field];
            }
        }
    }
    NSString *line = [NSString stringWithFormat:@"%s.%s encoding=%s class=%s properties=[%@] playlist-uri-fields=[%@]",
        class_getName(object_getClass(owner)), name, encoding && *encoding ? encoding : "unavailable",
        cls ? class_getName(cls) : "unavailable", [properties componentsJoinedByString:@","],
        [uriFields componentsJoinedByString:@","]];
    if (!sg_modelNotes) sg_modelNotes = [NSMutableArray array];
    if (![sg_modelNotes containsObject:line] && sg_modelNotes.count < 12) [sg_modelNotes addObject:line];
}

NSString *SGDupWarnDebugNotes(void) {
    return sg_modelNotes.count ? [sg_modelNotes componentsJoinedByString:@"\n"] : @"(no sheet model inspected yet)";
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
        sg_mark(countLabel, base, [@" ?モデル" stringByAppendingString:approx]);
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
    @try { noteModel(self, "viewModel"); }
    @catch (__unused NSException *error) {}
    @try { badge(table, cell); }
    @catch (__unused NSException *error) {}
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
        } else if (!ivar_getTypeEncoding(ivar) || ivar_getTypeEncoding(ivar)[0] != '@' || ivar_getTypeEncoding(ivar)[1] == '?') {
            sg_execNote = @":type";
        } else {
            id value = typedObjectIvar(self, ivar);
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
    @try {
        noteModel(self, "viewBinder");
        noteModel(typedObjectIvar(self, modelIvar(self, "viewBinder")), "renderedModel");
    } @catch (__unused NSException *error) {}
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

static void hook(NSString *className, SEL selector, IMP replacement, IMP *original) {
    Class cls = NSClassFromString(className);
    Method method = cls ? class_getInstanceMethod(cls, selector) : nil;
    if (!method) { SGLog(@"dupwarn: %@ %@ missing", className, NSStringFromSelector(selector)); return; }
    MSHookMessageEx(cls, selector, replacement, original);
}

%ctor {
    sg_playlistURIRe = [NSRegularExpression regularExpressionWithPattern:@"^spotify:(?:user:[^:]+:)?playlist:[0-9A-Za-z]{22}\\z" options:0 error:nil];
    sg_countRe = [NSRegularExpression regularExpressionWithPattern:@"^[0-9０-９.,]+ ?(曲|songs?|tracks?)$" options:NSRegularExpressionCaseInsensitive error:nil];
    SGRequireClasses(@[@"PlaylistCuration_AddToPlaylistImpl.ATPAddToPlaylistAction",
                       @"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder",
                       @"PlaylistCuration_AddToPlaylistImpl.ATPViewController"]);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPAddToPlaylistAction", @selector(execute:), (IMP)sg_execute, (IMP *)&sg_origExecute);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder", @selector(tableView:willDisplayCell:forRowAtIndexPath:), (IMP)sg_willDisplay, (IMP *)&sg_origWillDisplay);
    hook(@"PlaylistCuration_AddToPlaylistImpl.ATPViewController", @selector(viewDidLoad), (IMP)sg_viewDidLoad, (IMP *)&sg_origViewDidLoad);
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
