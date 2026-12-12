// Temporary diagnostic (never ship): copy the view tree to the clipboard, but ONLY when the add-to-playlist sheet is in it.
// A background timer keeps the latest sheet dump, resign-active writes it (appended, separated), and a banner confirms it.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// DupWarnSheet's experimental sniff notes; lives in the same binary.
extern NSString *SGDupWarnDebugNotes(void);

static BOOL sgpd_hit(const char *name) {
    static const char *k[] = {"ATPMainView", "ATPTableView", "ATPViewController", "ATPContainerViewController", "ATPViewControllerWrapper", "ATPPlaceholderCell", "ATPDoneButtonView", "ATPEditClipView"};
    for (unsigned i = 0; i < sizeof(k) / sizeof(k[0]); i++) if (strstr(name, k[i])) return YES;
    return NO;
}

static void sgpd_walk(UIView *v, NSUInteger depth, NSMutableString *out, BOOL *found) {
    if (depth > 40 || out.length > 150000) return;
    const char *cn = class_getName(v.class);
    if (sgpd_hit(cn)) *found = YES;
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@%s", [@"" stringByPaddingToLength:depth withString:@" " startingAtIndex:0], cn];
    [line appendFormat:@" f=%@", NSStringFromCGRect(v.frame)];
    if (v.hidden) [line appendString:@" hidden"];
    NSString *aid = v.accessibilityIdentifier;
    if (aid.length) [line appendFormat:@" id=%@", aid];
    if ([v isKindOfClass:UILabel.class]) [line appendFormat:@" text=\"%@\"", ((UILabel *)v).text ?: @""];
    else if (v.accessibilityLabel.length) [line appendFormat:@" label=\"%@\"", v.accessibilityLabel];
    [out appendFormat:@"%@\n", line];
    for (UIView *s in v.subviews) sgpd_walk(s, depth + 1, out, found);
}

static NSString *sgpd_classes(void) {
    NSMutableString *out = [NSMutableString stringWithString:@"\nCLASSES\n"];
    unsigned n = 0;
    Class *list = objc_copyClassList(&n);
    for (unsigned i = 0; i < n; i++) {
        const char *name = class_getName(list[i]);
        if (strstr(name, "PlaylistCuration_AddToPlaylist")) {
            [out appendFormat:@"%s\n", name];
            unsigned m = 0;
            Ivar *iv = class_copyIvarList(list[i], &m);
            for (unsigned j = 0; j < m; j++) [out appendFormat:@"  ivar %s %s\n", ivar_getName(iv[j]), ivar_getTypeEncoding(iv[j]) ?: ""];
            free(iv);
            Method *ms = class_copyMethodList(list[i], &m);
            for (unsigned j = 0; j < m && j < 60; j++) [out appendFormat:@"  m %s\n", sel_getName(method_getName(ms[j]))];
            free(ms);
        }
    }
    free(list);
    return out;
}

static void sgpd_vc(UIViewController *vc, NSUInteger depth, NSMutableString *out, BOOL *found) {
    if (!vc || depth > 30) return;
    const char *cn = class_getName(vc.class);
    if (sgpd_hit(cn)) *found = YES;
    [out appendFormat:@"%@VC %s view=%@\n", [@"" stringByPaddingToLength:depth withString:@" " startingAtIndex:0], cn, vc.isViewLoaded ? NSStringFromCGRect(vc.view.frame) : @"-"];
    for (UIViewController *c in vc.childViewControllers) sgpd_vc(c, depth + 1, out, found);
    if (vc.presentedViewController) sgpd_vc(vc.presentedViewController, depth + 1, out, found);
}

// Returns the tree text if it contains the sheet, else nil.
static NSString *sgpd_capture(void) {
    NSMutableString *out = [NSMutableString string];
    BOOL found = NO;
    [out appendString:@"WINDOWS\n"];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            [out appendFormat:@"WINDOW %s level=%f hidden=%d key=%d\n", class_getName(w.class), w.windowLevel, w.hidden, w.isKeyWindow];
            sgpd_vc(w.rootViewController, 1, out, &found);
        }
    }
    [out appendString:@"\nVIEWS\n"];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) sgpd_walk(w, 0, out, &found);
    }
    return found ? out : nil;
}

static NSString *sgpd_cache;
static NSDate *sgpd_cacheAt;
static NSMutableArray<NSString *> *sgpd_dumps;
static NSUInteger sgpd_pendingLen;

static void sgpd_write(NSString *tree) {
    if (!sgpd_dumps) sgpd_dumps = [NSMutableArray array];
    NSString *dump = [NSString stringWithFormat:@"VITRINE SHEET DUMP %@\n%@%@\nDUPWARN\n%@\n", NSDate.date, tree, sgpd_classes(), SGDupWarnDebugNotes()];
    [sgpd_dumps addObject:dump];
    while (sgpd_dumps.count > 3) [sgpd_dumps removeObjectAtIndex:0];
    UIPasteboard.generalPasteboard.string = [sgpd_dumps componentsJoinedByString:@"\n\n=================== NEXT DUMP ===================\n\n"];
    sgpd_pendingLen = dump.length;
}

static void sgpd_banner(void) {
    if (!sgpd_pendingLen) return;
    NSUInteger len = sgpd_pendingLen;
    sgpd_pendingLen = 0;
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.isKeyWindow) key = w;
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if (!vc) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Sheet dump copied"
        message:[NSString stringWithFormat:@"%lu chars on the clipboard. Paste it now (don't switch away again).", (unsigned long)len]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}

__attribute__((constructor)) static void sgpd_init(void) {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    // LiveContainer: the launch notification may already have fired, so start the timer directly.
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
            if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
            NSString *tree = sgpd_capture();
            if (tree) { sgpd_cache = tree; sgpd_cacheAt = NSDate.date; }
        }];
    });
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        NSString *tree = sgpd_capture();
        if (!tree && sgpd_cache && [NSDate.date timeIntervalSinceDate:sgpd_cacheAt] < 120) tree = sgpd_cache;
        if (tree) { sgpd_write(tree); sgpd_cache = nil; }
        // no sheet seen: clipboard left untouched
    }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ sgpd_banner(); });
    }];
}
