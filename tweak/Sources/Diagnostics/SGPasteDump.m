// Temporary diagnostic: when Spotify is switched away from, copy the visible view tree to the clipboard.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static void sgpd_walk(UIView *v, NSUInteger depth, NSMutableString *out) {
    if (depth > 40 || out.length > 150000) return;
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@%@", [@"" stringByPaddingToLength:depth withString:@" " startingAtIndex:0], NSStringFromClass(v.class)];
    [line appendFormat:@" f=%@", NSStringFromCGRect(v.frame)];
    if (v.hidden) [line appendString:@" hidden"];
    NSString *aid = v.accessibilityIdentifier;
    if (aid.length) [line appendFormat:@" id=%@", aid];
    if ([v isKindOfClass:UILabel.class]) [line appendFormat:@" text=\"%@\"", ((UILabel *)v).text ?: @""];
    else if (v.accessibilityLabel.length) [line appendFormat:@" label=\"%@\"", v.accessibilityLabel];
    [out appendFormat:@"%@\n", line];
    for (UIView *s in v.subviews) sgpd_walk(s, depth + 1, out);
}

static void sgpd_dump(void) {
    NSMutableString *out = [NSMutableString stringWithString:@"VITRINE TREE DUMP\n"];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) sgpd_walk(w, 0, out);
    }
    [out appendString:@"\nCLASSES\n"];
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
    UIPasteboard.generalPasteboard.string = out;
}

__attribute__((constructor)) static void sgpd_init(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { sgpd_dump(); }];
}
