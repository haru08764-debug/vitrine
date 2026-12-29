// TEMPORARY sheet probe: one question, then delete this file.
//
// The duplicate warning cannot be built before one fact is known: does the add-to-playlist sheet's row
// model carry the playlist's URI? This reads the sheet's row models (declared object ivars only, three
// levels deep, never an accessor) and logs one short line per row for the first rows of a sheet. The
// row label is reduced to its length and a fingerprint, so no playlist name is ever written. It
// draws nothing, copies nothing and sends nothing.
//
// Reading it after a build: Mod page > Share diagnostics, the "log, kept in memory" section, the lines
// that start with "sheetprobe:". With the phone on USB, `make log` shows the same lines.
//
// Silence it without removing it: set spotifyglass.sheetprobe.off to 1 in the app's defaults.
// Delete this file once the answer is in; nothing else refers to it.
#import "Core/SGCore.h"
#import <objc/runtime.h>

static NSUInteger sgsp_rows;

static BOOL sgsp_off(void) {
    static BOOL off;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ off = [NSUserDefaults.standardUserDefaults boolForKey:@"spotifyglass.sheetprobe.off"]; });
    return off;
}

// "playlist" or "track" for a URI, never the URI itself: the id stays out of the log.
static NSString *sgsp_kind(NSString *text) {
    if (![text isKindOfClass:NSString.class] || !text.length || text.length > 300) return nil;
    if ([text rangeOfString:@"^spotify:(?:user:[^:]+:)?playlist:[0-9A-Za-z]{22}$" options:NSRegularExpressionSearch].location != NSNotFound) return @"playlist";
    if ([text rangeOfString:@"^spotify:track:[0-9A-Za-z]{22}$" options:NSRegularExpressionSearch].location != NSNotFound) return @"track";
    return nil;
}

// Declared object ivars only, three levels deep, at most 300 objects: what a row model holds.
static void sgsp_walk(id node, NSString *path, int depth, NSMutableArray<NSString *> *hits, NSUInteger *budget) {
    if (!node || depth > 3 || *budget == 0) return;
    (*budget)--;
    if ([node isKindOfClass:NSString.class]) {
        NSString *kind = sgsp_kind(node);
        if (kind) [hits addObject:[NSString stringWithFormat:@"%@=<%@>", path, kind]];
        return;
    }
    if ([node isKindOfClass:NSArray.class]) {
        NSUInteger index = 0;
        for (id item in (NSArray *)node) {
            if (index >= 40) break;
            sgsp_walk(item, [NSString stringWithFormat:@"%@[%lu]", path, (unsigned long)index], depth + 1, hits, budget);
            index++;
        }
        return;
    }
    if (![node isKindOfClass:NSObject.class]) return;
    unsigned count = 0;
    Ivar *ivars = class_copyIvarList(object_getClass(node), &count);
    if (!ivars) return;
    for (unsigned i = 0; i < MIN(count, 40u); i++) {
        const char *encoding = ivar_getTypeEncoding(ivars[i]);
        if (!encoding || encoding[0] != '@' || encoding[1] == '?') continue;
        id value = nil;
        @try { value = object_getIvar(node, ivars[i]); } @catch (__unused id error) { continue; }
        const char *name = ivar_getName(ivars[i]);
        sgsp_walk(value, [path stringByAppendingFormat:@".%s", name ? name : "?"], depth + 1, hits, budget);
    }
    free(ivars);
}

// "name:encoding" for the first few, so the log says what the sheet's binder is made of.
static NSString *sgsp_ivars(id object) {
    if (!object) return @"-";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    unsigned count = 0;
    Ivar *ivars = class_copyIvarList(object_getClass(object), &count);
    if (ivars) {
        for (unsigned i = 0; i < MIN(count, 10u); i++) {
            [parts addObject:[NSString stringWithFormat:@"%s:%s", ivar_getName(ivars[i]) ?: "?", ivar_getTypeEncoding(ivars[i]) ?: "?"]];
        }
        free(ivars);
    }
    return [parts componentsJoinedByString:@" "];
}

// The row label is the playlist's name, so the log keeps only its length and a fingerprint:
// enough to tell rows apart within one log, nothing that names a playlist.
static NSString *sgsp_fnv(NSString *text) {
    const char *bytes = text.UTF8String ?: "";
    uint64_t hash = 1469598103934665603ULL;
    for (const char *p = bytes; *p; p++) { hash ^= (unsigned char)*p; hash *= 1099511628211ULL; }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

static void sgsp_row(id binder, UITableViewCell *cell, NSUInteger row) {
    id model = nil;
    const char *encoding = NULL;
    Ivar ivar = binder ? class_getInstanceVariable(object_getClass(binder), "viewModel") : NULL;
    if (ivar) {
        encoding = ivar_getTypeEncoding(ivar);
        if (encoding && encoding[0] == '@' && encoding[1] != '?') {
            @try { model = object_getIvar(binder, ivar); } @catch (__unused id error) {}
        }
    }
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    NSUInteger budget = 300;
    sgsp_walk(binder, @"binder", 0, hits, &budget);
    NSString *label = cell.accessibilityLabel;
    SGLog(@"sheetprobe: row %lu label=len:%lu fnv:%@ binder=%s model=%s ivars=[%@] uris=[%@]",
          (unsigned long)row, (unsigned long)label.length, sgsp_fnv(label),
          binder ? class_getName(object_getClass(binder)) : "nil",
          model ? class_getName(object_getClass(model)) : (encoding ? encoding : "no-viewModel"),
          sgsp_ivars(binder), hits.count ? [hits componentsJoinedByString:@","] : @"-");
}

static void (*sgsp_origWillDisplay)(id, SEL, UITableView *, UITableViewCell *, NSIndexPath *);
static void sgsp_willDisplay(id self, SEL _cmd, UITableView *table, UITableViewCell *cell, NSIndexPath *path) {
    sgsp_origWillDisplay(self, _cmd, table, cell, path);
    if (sgsp_off() || sgsp_rows >= 3) return;
    sgsp_rows++;
    @try { sgsp_row(self, cell, sgsp_rows); }
    @catch (__unused NSException *error) { SGLog(@"sheetprobe: row %lu threw", (unsigned long)sgsp_rows); }
}

static void (*sgsp_origViewDidLoad)(id, SEL);
static void sgsp_viewDidLoad(id self, SEL _cmd) {
    sgsp_origViewDidLoad(self, _cmd);
    if (sgsp_off()) return;
    sgsp_rows = 0;
    SGLog(@"sheetprobe: sheet open, %s", class_getName(object_getClass(self)));
}

static void sgsp_hook(NSString *className, SEL selector, IMP replacement, IMP *original) {
    Class cls = NSClassFromString(className);
    Method method = cls ? class_getInstanceMethod(cls, selector) : nil;
    if (!method) { SGLog(@"sheetprobe: %@ %@ missing", className, NSStringFromSelector(selector)); return; }
    *original = method_setImplementation(method, replacement);
}

__attribute__((constructor)) static void sgsp_init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (sgsp_off()) return;
        SGRequireClasses(@[@"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder",
                           @"PlaylistCuration_AddToPlaylistImpl.ATPViewController"]);
        sgsp_hook(@"PlaylistCuration_AddToPlaylistImpl.ATPTableBinder", @selector(tableView:willDisplayCell:forRowAtIndexPath:), (IMP)sgsp_willDisplay, (IMP *)&sgsp_origWillDisplay);
        sgsp_hook(@"PlaylistCuration_AddToPlaylistImpl.ATPViewController", @selector(viewDidLoad), (IMP)sgsp_viewDidLoad, (IMP *)&sgsp_origViewDidLoad);
        SGLog(@"sheetprobe: armed");
    });
}
