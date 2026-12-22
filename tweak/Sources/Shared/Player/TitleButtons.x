// Opt-in for both player looks. Keep layout space, but hide the title's small trailing action row
// from sight, touch and VoiceOver. No player actions are triggered or changed.
#import "Core/SGCore.h"
#import "PlayerSettings.h"
#import "TitleButtonRules.h"

static NSString *const kTitleIdentifier = @"now-playing-title-label";

static UIView *firstTitleIn(UIView *root, NSUInteger depth) {
    if (!root || depth > 14) return nil;
    if ([root.accessibilityIdentifier isEqualToString:kTitleIdentifier]) return root;
    for (UIView *child in root.subviews) {
        UIView *title = firstTitleIn(child, depth + 1);
        if (title) return title;
    }
    return nil;
}

static BOOL isButton(UIView *view) {
    if ([view isKindOfClass:UIButton.class]) return YES;
    if (view.isAccessibilityElement && (view.accessibilityTraits & UIAccessibilityTraitButton)) return YES;
    if (![view isKindOfClass:UIControl.class]) return NO;
    UIControlEvents events = ((UIControl *)view).allControlEvents;
    return (events & (UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered)) != 0;
}

// A custom button may be nested in a wrapper. A nested button inside a semantic button is the
// same action. Refuse mixed controls/labels rather than hiding an unknown element beside them.
static SGTitleButtonSlot slotSummary(UIView *view, NSUInteger depth) {
    if (view.hidden) return (SGTitleButtonSlot){0, false};
    if (depth > 12 || [view.accessibilityIdentifier isEqualToString:kTitleIdentifier]) return (SGTitleButtonSlot){0, true};
    if (isButton(view)) return (SGTitleButtonSlot){1, false};
    if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UILabel.class] || view.isAccessibilityElement)
        return (SGTitleButtonSlot){0, true};
    SGTitleButtonSlot result = {0, false};
    for (UIView *child in view.subviews) {
        SGTitleButtonSlot part = slotSummary(child, depth + 1);
        result.actions += part.actions;
        result.otherContent |= part.otherContent;
        if (result.actions > 2 || result.otherContent) break;
    }
    return result;
}

static void hideTitleButtons(UIView *host) {
    UIView *title = firstTitleIn(host, 0);
    for (UIView *item = title; item && item != host; item = item.superview) {
        UIView *parent = item.superview;
        if (![parent isKindOfClass:UIStackView.class]) continue;
        UIStackView *stack = (UIStackView *)parent;
        if (stack.axis != UILayoutConstraintAxisHorizontal) continue;
        NSArray<UIView *> *arranged = stack.arrangedSubviews;
        NSUInteger first = [arranged indexOfObjectIdenticalTo:item];
        if (first == NSNotFound || first + 1 >= arranged.count) continue;
        NSUInteger count = arranged.count - first - 1;
        SGTitleButtonSlot slots[6];  // a title row has at most two actions and room for a few spacers
        if (count > sizeof slots / sizeof *slots) return;
        for (NSUInteger i = 0; i < count; i++) {
            UIView *sibling = arranged[first + 1 + i];
            slots[i] = slotSummary(sibling, 0);
            if (slots[i].actions && (sibling.bounds.size.width <= 0 || sibling.bounds.size.height <= 0 ||
                                     sibling.bounds.size.width > 160 || sibling.bounds.size.height > 96))
                slots[i].otherContent = true;
        }
        SGTitleButtonDecision decision = SGTitleButtonsDecide(slots, count);
        if (decision == SGTitleButtonsNoMatch) continue;
        if (decision != SGTitleButtonsMatch) return;
        for (NSUInteger i = 0; i < count; i++) {
            if (!slots[i].actions) continue;
            UIView *sibling = arranged[first + 1 + i];
            sibling.alpha = 0;
            sibling.userInteractionEnabled = NO;
            sibling.accessibilityElementsHidden = YES;
        }
        return;
    }
}

%hook _TtC20NowPlaying_ModesImpl23InformationElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    hideTitleButtons(((UIViewController *)self).viewIfLoaded);
}
%end

%ctor {
    if (!SGHidden(SGKeyHideTitleButtons)) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl23InformationElementsUnit"]);
}
