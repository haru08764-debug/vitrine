// The buttons beside the player's title hidden, under either look (SGKeyHideTitleButtons, off until
// switched on): the ✕ and ✓ a Mix puts there (hide this song, like it), and the add button that
// stands there elsewhere.
//
// They are the information unit's row items after the one holding the title (id
// now-playing-title-label, PlayerLyrics.x's tree): every other arranged item that holds a button is
// one of them, whatever Spotify calls it this version. They go by alpha, not hidden, since they sit
// in one of Spotify's stacks (AGENTS.md), and take no touches and say nothing to VoiceOver. Their
// place stays, so the title keeps its width.
#import "Core/SGCore.h"
#import "PlayerSettings.h"

static BOOL holdsTitle(UIView *view) {
    __block BOOL found = NO;
    SGForEachView(view, ^(UIView *v) {
        if ([v.accessibilityIdentifier isEqualToString:@"now-playing-title-label"]) found = YES;
    });
    return found;
}

static BOOL holdsButton(UIView *view) {
    __block BOOL found = NO;
    SGForEachView(view, ^(UIView *v) {
        if ([v isKindOfClass:UIButton.class]) found = YES;
    });
    return found;
}

%hook _TtC20NowPlaying_ModesImpl23InformationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIStackView *row = SGRowIn(((UIViewController *)self).viewIfLoaded);
    if (!row) return;
    for (UIView *item in row.arrangedSubviews) {
        if (item.alpha == 0 || holdsTitle(item) || !holdsButton(item)) continue;
        static BOOL logged;
        if (!logged) {
            logged = YES;
            SGLog(@"player: title buttons hidden, %@ %@", NSStringFromClass(item.class),
                  NSStringFromCGRect(item.frame));
        }
        item.alpha = 0;
        item.userInteractionEnabled = NO;
        item.accessibilityElementsHidden = YES;
    }
}
%end

%ctor {
    if (!SGHidden(SGKeyHideTitleButtons)) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl23InformationElementsUnit"]);
}
