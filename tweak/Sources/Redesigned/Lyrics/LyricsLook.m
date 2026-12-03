// The lyrics' look as stored, its presets and the preview's lines. The page is LyricsLookSettings.m.
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "LyricsLook.h"

NSNotificationName const SGRLyricsLookDidChangeNotification = @"spotifyglass.redesign.lyricsLookDidChange";

// The sliders' ranges, which a stored look is held to as well.
static const SGRLyricsLook kLeast = {22, 12, 0, 0, 0}, kMost = {40, 40, 2, 2, 2};

static SGRLyricsLook presets[] = {
    {30, 24, 1, 1, 1},          // Apple Music: its 30 pt lines, 24 pt apart
    {36, 28, 1, 1, 1},          // Large
    {25, 16, 1, 1, 1},          // Compact
    {30, 24, 0, 0, 0},          // Calm: every line sharp, and nothing held glows or waves
    {32, 26, 1.4, 1.6, 1.8},    // Vivid
};

NSArray<NSString *> *SGRLyricsLookPresetNames(void) {
    return @[@"Apple Music", @"Large", @"Compact", @"Calm", @"Vivid"];
}

SGRLyricsLook SGRLyricsLookPreset(NSUInteger index) {
    return presets[MIN(index, sizeof(presets) / sizeof(*presets) - 1)];
}

static CGFloat held(CGFloat value, CGFloat least, CGFloat most) {
    return isfinite(value) ? MAX(least, MIN(most, value)) : least;
}

static CGFloat stored(NSDictionary *look, NSString *name, CGFloat fallback, CGFloat least, CGFloat most) {
    id value = look[name];
    return [value isKindOfClass:NSNumber.class] ? held([value doubleValue], least, most) : fallback;
}

SGRLyricsLook SGRLyricsLookNow(void) {
    SGRLyricsLook look = presets[0];
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:SGRKeyLyricsLook];
    if (!saved) return look;
    look.size = stored(saved, @"size", look.size, kLeast.size, kMost.size);
    look.spacing = stored(saved, @"spacing", look.spacing, kLeast.spacing, kMost.spacing);
    look.blur = stored(saved, @"blur", look.blur, kLeast.blur, kMost.blur);
    look.glow = stored(saved, @"glow", look.glow, kLeast.glow, kMost.glow);
    look.wave = stored(saved, @"wave", look.wave, kLeast.wave, kMost.wave);
    return look;
}

void SGRSetLyricsLook(SGRLyricsLook look, id changer) {
    [NSUserDefaults.standardUserDefaults setObject:@{
        @"size": @(held(look.size, kLeast.size, kMost.size)),
        @"spacing": @(held(look.spacing, kLeast.spacing, kMost.spacing)),
        @"blur": @(held(look.blur, kLeast.blur, kMost.blur)),
        @"glow": @(held(look.glow, kLeast.glow, kMost.glow)),
        @"wave": @(held(look.wave, kLeast.wave, kMost.wave)),
    } forKey:SGRKeyLyricsLook];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRLyricsLookDidChangeNotification object:changer];
}

// Equal to the slider's step, so a look slid back onto a preset's values reads as that preset again.
static BOOL same(CGFloat a, CGFloat b) {
    return fabs(a - b) < 0.01;
}

NSInteger SGRLyricsLookPresetIndex(SGRLyricsLook look) {
    for (NSUInteger i = 0; i < sizeof(presets) / sizeof(*presets); i++) {
        SGRLyricsLook preset = presets[i];
        if (same(look.size, preset.size) && same(look.spacing, preset.spacing) && same(look.blur, preset.blur)
            && same(look.glow, preset.glow) && same(look.wave, preset.wave)) return (NSInteger)i;
    }
    return -1;
}

#pragma mark - the font, the size and the background

// The first four are the system's own designs; the rest are families iOS carries, offered where this iPhone has them.
NSArray<NSString *> *SGRLyricsFontNames(void) {
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *found = [NSMutableArray arrayWithArray:@[@"System", @"Rounded", @"Serif", @"Mono"]];
        for (NSString *family in @[@"Avenir Next", @"Futura", @"Optima", @"Georgia", @"Baskerville", @"Palatino", @"Didot", @"Hoefler Text", @"Marker Felt"]) {
            if ([UIFont fontNamesForFamilyName:family].count) [found addObject:family];
        }
        names = found;
    });
    return names;
}

NSString *SGRLyricsFontChosen(void) {
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:SGRKeyLyricsFont];
    return name && [SGRLyricsFontNames() containsObject:name] ? name : @"System";
}

void SGRSetLyricsFont(NSString *name) {
    [NSUserDefaults.standardUserDefaults setObject:name forKey:SGRKeyLyricsFont];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRLyricsLookDidChangeNotification object:nil];
}

static UIFont *design(CGFloat size, UIFontWeight weight, UIFontDescriptorSystemDesign kind) {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorWithDesign:kind];
    return descriptor ? [UIFont fontWithDescriptor:descriptor size:size] : base;
}

UIFont *SGRLyricsFont(CGFloat size, UIFontWeight weight) {
    NSString *name = SGRLyricsFontChosen();
    if ([name isEqualToString:@"Rounded"]) return design(size, weight, UIFontDescriptorSystemDesignRounded);
    if ([name isEqualToString:@"Serif"]) return design(size, weight, UIFontDescriptorSystemDesignSerif);
    if ([name isEqualToString:@"Mono"]) return design(size, weight, UIFontDescriptorSystemDesignMonospaced);
    if (![name isEqualToString:@"System"]) {
        UIFontDescriptor *descriptor = [UIFontDescriptor fontDescriptorWithFontAttributes:@{
            UIFontDescriptorFamilyAttribute: name,
            UIFontDescriptorTraitsAttribute: @{UIFontWeightTrait: @(weight)},
        }];
        UIFont *font = [UIFont fontWithDescriptor:descriptor size:size];
        if (font && [font.familyName isEqualToString:name]) return font;
    }
    return [UIFont systemFontOfSize:size weight:weight];
}

CGFloat SGRLyricsLargeScale(void) {
    return SGHidden(SGRKeyLyricsLarge) ? 1.25 : 1;
}

NSArray<SGModRow *> *SGRLyricsStyleRows(void) {
    SGModRow *font = SGMenuRow(@"Lyrics font", SGRLyricsFontNames(), ^NSString *{ return SGRLyricsFontChosen(); }, ^(NSInteger index) {
        NSArray<NSString *> *names = SGRLyricsFontNames();
        if (index >= 0 && index < (NSInteger)names.count) SGRSetLyricsFont(names[(NSUInteger)index]);
    });
    void (^apply)(BOOL) = ^(BOOL on) {
        [NSNotificationCenter.defaultCenter postNotificationName:SGRLyricsLookDidChangeNotification object:nil];
    };
    SGModRow *large = SGOptionRow(@"Large lyrics", @"The lines a quarter bigger, in the player and on the landscape screen", SGRKeyLyricsLarge);
    large.changed = apply;
    SGModRow *blur = SGOptionRow(@"Blurred background", @"The landscape screen: the cover blurred across the whole background", SGRKeyLandscapeBlur);
    blur.changed = apply;
    return @[font, large, blur];
}

#pragma mark - the preview's song

// Each word as [text, start, end] in ms; a line runs from its first word's start to its last word's end.
static SGKaraokeLine *sampleLine(NSArray<NSArray *> *timed) {
    NSMutableArray<SGKaraokeWord *> *words = [NSMutableArray array];
    for (NSArray *piece in timed) {
        SGKaraokeWord *word = [SGKaraokeWord new];
        word.text = piece[0];
        word.start = [piece[1] integerValue];
        word.end = [piece[2] integerValue];
        [words addObject:word];
    }
    SGKaraokeLine *line = [SGKaraokeLine new];
    line.words = words;
    line.start = words.firstObject.start;
    line.end = words.lastObject.end;
    line.timing = SGKaraokeTimingWords;
    return line;
}

// Words of the mod's own. The second line holds its last word for three seconds, so the glow and the wave
// show on every round.
NSArray<SGKaraokeLine *> *SGRLyricsSampleLines(void) {
    static NSArray<SGKaraokeLine *> *lines;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lines = @[
            sampleLine(@[@[@"Light", @600, @1000], @[@"comes", @1000, @1400], @[@"over", @1400, @1800], @[@"the", @1800, @2000], @[@"water", @2000, @2900]]),
            sampleLine(@[@[@"hold", @3100, @3500], @[@"on", @3500, @3800], @[@"to", @3800, @4000], @[@"the", @4000, @4200], @[@"night", @4200, @7200]]),
            sampleLine(@[@[@"we", @7500, @7800], @[@"sing", @7800, @8300], @[@"it", @8300, @8500], @[@"louder", @8500, @9500]]),
            sampleLine(@[@[@"all", @9800, @10100], @[@"the", @10100, @10300], @[@"way", @10300, @10700], @[@"home", @10700, @12000]]),
        ];
    });
    return lines;
}

NSInteger SGRLyricsSampleLength(void) {
    return 13500;   // a pause after the last line, then the first again
}
