#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/Player/PlayerState.h"
#import "Winter.h"

static NSRegularExpression *winterWords(void) {
    static NSRegularExpression *expression;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *words = @[@"christmas\\p{L}*", @"xmas", @"x-mas", @"navidad", @"weihnacht\\p{L}*", @"no\u00ebl(?!\\s+gallagher)", @"first noel",
            @"jingle bells?", @"santa claus", @"santa baby", @"santa tell me", @"here comes santa", @"sleigh ride", @"mistletoe",
            @"rudolph the red", @"run,? rudolph,? run", @"run,? run,? rudolph", @"frosty the snow ?man", @"winter wonderland", @"let it snow", @"silver bells",
            @"happy holidays", @"nutcracker", @"little drummer boy", @"carol of the bells", @"silent night", @"stille nacht",
            @"oh?,? holy night", @"deck the halls?", @"god rest (ye|you)", @"hark[!,]? the herald",
            @"away in a manger", @"oh?,? come,? all ye faithful", @"oh?,? little town of bethlehem",
            @"we wish you a merry", @"angels we have heard", @"oh?,? come,? oh?,? come,? emmanuel",
            @"good king wenceslas", @"we three kings", @"in the bleak midwinter", @"the holly and the ivy",
            @"it came upon (a|the) midnight clear", @"what child is this", @"do you hear what i hear",
            @"i saw three ships", @"ding dong merrily", @"oh?,? tannenbaum"];
        NSString *pattern = [NSString stringWithFormat:@"(?<!\\p{L})(%@)(?!\\p{L})", [words componentsJoinedByString:@"|"]];
        expression = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return expression;
}

static BOOL isWinterTrack(void) {
    SPTPlayerTrack *track = SGPlayerState().track;
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] && [track.metadata isKindOfClass:NSDictionary.class] ? track.metadata : nil;
    NSString *album = [metadata[@"album_title"] isKindOfClass:NSString.class] ? metadata[@"album_title"] : @"";
    NSString *text = [NSString stringWithFormat:@"%@\n%@", track.trackTitle ?: @"", album];
    return [winterWords() firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

// 0 Off, 1 Winter songs, 2 Every song.
static NSInteger snowChoice(void) {
    return SGInt(SGRKeySnow, 1);
}

static NSInteger amount(void) {
    return MIN(200, MAX(20, SGInt(SGRKeySnowAmount, 100)));
}

static UIImage *flake(CGFloat side) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGFloat colors[8] = {1, 1, 1, 1, 1, 1, 1, 0};
        CGGradientRef gradient = CGGradientCreateWithColorComponents(space, colors, NULL, 2);
        CGPoint middle = CGPointMake(side / 2, side / 2);
        CGContextDrawRadialGradient(context.CGContext, gradient, middle, 0, middle, side / 2, 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
    }];
}

@interface SGRSnowView : UIView <SGPlayerStateObserver>
- (void)refresh;
@end

@implementation SGRSnowView {
    CAEmitterLayer *_emitter;
    BOOL _showing;
    NSInteger _builtFor;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.alpha = 0;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    SGAddPlayerStateObserver(self);
    return self;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self refresh];
}

- (BOOL)wanted {
    if (UIAccessibilityIsReduceMotionEnabled() || NSProcessInfo.processInfo.lowPowerModeEnabled) return NO;
    NSInteger choice = snowChoice();
    return choice == 2 || (choice == 1 && isWinterTrack());
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_emitter) {
        _emitter.frame = self.bounds;
        _emitter.emitterPosition = CGPointMake(self.bounds.size.width / 2, -10);
        _emitter.emitterSize = CGSizeMake(self.bounds.size.width * 1.2, 1);
    }
    [self refresh];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self refresh];
}

// Three sizes, the small ones many and slow, the large ones few, quick and faint: depth. `amount` scales how many.
- (void)build {
    CGFloat height = MAX(400, self.bounds.size.height);
    if (!_emitter) {
        _emitter = [CAEmitterLayer layer];
        _emitter.emitterShape = kCAEmitterLayerLine;
        _emitter.renderMode = kCAEmitterLayerAdditive;
        [self.layer addSublayer:_emitter];
    }
    NSArray *kinds = @[@{@"side": @8, @"rate": @9, @"speed": @38, @"scale": @0.5, @"alpha": @0.55},
                       @{@"side": @12, @"rate": @5, @"speed": @62, @"scale": @0.8, @"alpha": @0.7},
                       @{@"side": @18, @"rate": @2, @"speed": @95, @"scale": @1.1, @"alpha": @0.85}];
    NSMutableArray *cells = [NSMutableArray array];
    CGFloat factor = amount() / 100.0;
    for (NSDictionary *kind in kinds) {
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.contents = (__bridge id)flake([kind[@"side"] doubleValue]).CGImage;
        cell.birthRate = [kind[@"rate"] floatValue] * factor;
        CGFloat speed = [kind[@"speed"] doubleValue];
        cell.velocity = speed;
        cell.velocityRange = speed * 0.3;
        cell.lifetime = height / speed * 1.15;
        cell.emissionLongitude = M_PI_2;
        cell.emissionRange = 0.4;
        cell.xAcceleration = 0;
        cell.spin = 0;
        cell.scale = [kind[@"scale"] doubleValue];
        cell.scaleRange = [kind[@"scale"] doubleValue] * 0.4;
        cell.alphaRange = 0.3;
        cell.color = [UIColor colorWithWhite:1 alpha:[kind[@"alpha"] doubleValue]].CGColor;
        [cells addObject:cell];
    }
    _emitter.emitterCells = cells;
    // Begins as if it had been falling for a page's height already, so the page is not empty at first.
    _emitter.beginTime = CACurrentMediaTime() - height / 38 * 0.5;
    _builtFor = lround(factor * 100) + (NSInteger)height * 1000;
}

- (void)refresh {
    BOOL want = [self wanted] && self.window != nil;
    if (want) {
        NSInteger key = lround(amount()) + (NSInteger)MAX(400, self.bounds.size.height) * 1000;
        if (!_emitter || _builtFor != key) [self build];
    }
    if (want == _showing) return;
    _showing = want;
    [UIView animateWithDuration:1.0 animations:^{ self.alpha = want ? 1 : 0; }];
}

@end

static char kSnowKey;

void SGRSnowAttach(UIView *page) {
    SGRSnowView *snow = objc_getAssociatedObject(page, &kSnowKey);
    if (!snow) {
        snow = [[SGRSnowView alloc] initWithFrame:page.bounds];
        objc_setAssociatedObject(page, &kSnowKey, snow, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (snow.superview != page) [page addSubview:snow];
    else if (page.subviews.lastObject != snow) [page bringSubviewToFront:snow];
    snow.frame = page.bounds;
    [snow refresh];
}

NSArray<SGModRow *> *SGRSnowRows(void) {
    return @[
        SGChoiceRow(@"Snow", @"Falls over the lyrics. Winter songs are ones named for Christmas or a carol.", SGRKeySnow, @[@"Off", @"Winter songs", @"Every song"], 1),
        SGSliderRow(@"Amount", nil, 20, 200, 10, ^double { return amount(); },
                    ^(double value) { SGSetInt(SGRKeySnowAmount, lround(value)); },
                    ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f%%", value]; }),
    ];
}
