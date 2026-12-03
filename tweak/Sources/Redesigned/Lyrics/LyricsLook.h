// How the redesign's lyrics are set, from the Lyrics page: the size of the words, the room between two
// lines, how strongly the lines away from the one sung blur, and how strongly a held word glows and its
// letters wave. A preset sets all five, the sheet of sliders each one; they apply at once to every lyrics
// view there is, the Lyrics page's own preview among them (LyricsLookSettings.m).
#import <UIKit/UIKit.h>
#import "Shared/Lyrics/Lyrics.h"

// size and spacing in points; blur, glow and wave as shares of Apple Music's, 1 being theirs and 0 none.
typedef struct {
    CGFloat size, spacing, blur, glow, wave;
} SGRLyricsLook;

// The five as one dictionary; unset is the first preset, Apple Music's.
#define SGRKeyLyricsLook @"spotifyglass.redesign.lyricsLook"

// Posted on the main queue when the look changes; the object is whoever changed it, nil for none named.
extern NSNotificationName const SGRLyricsLookDidChangeNotification;

// The face the lines are set in, by name from SGRLyricsFontNames (System, Rounded, Serif, Mono, then the families
// this iPhone carries); unset is System. Large lyrics sets the lines a quarter bigger, off until switched on. The
// landscape screen's blurred background lays the cover blurred across the whole of it, off until switched on. Each
// applies at once.
#define SGRKeyLyricsFont @"spotifyglass.redesign.lyricsFont"
#define SGRKeyLyricsLarge @"spotifyglass.redesign.lyricsLarge"
#define SGRKeyLandscapeBlur @"spotifyglass.redesign.lyrics.landscapeBlur"
NSArray<NSString *> *SGRLyricsFontNames(void);
NSString *SGRLyricsFontChosen(void);
void SGRSetLyricsFont(NSString *name);
// The lyrics' font at a size and weight, in the face chosen; the system's where a family is not on this iPhone.
UIFont *SGRLyricsFont(CGFloat size, UIFontWeight weight);
// 1.25 while Large lyrics is on, else 1: applied to the size and the room between lines where they are laid out.
CGFloat SGRLyricsLargeScale(void);
// The rows of the Lyrics page for the three, in order: the font, Large lyrics, the landscape's blurred background.
@class SGModRow;
NSArray<SGModRow *> *SGRLyricsStyleRows(void);

SGRLyricsLook SGRLyricsLookNow(void);
void SGRSetLyricsLook(SGRLyricsLook look, id changer);

// The presets, by name, Apple Music's first.
NSArray<NSString *> *SGRLyricsLookPresetNames(void);
SGRLyricsLook SGRLyricsLookPreset(NSUInteger index);
// The preset the look is, or -1 for a look of the sliders' own.
NSInteger SGRLyricsLookPresetIndex(SGRLyricsLook look);

// A few lines of the preview's own, words timed, one held long enough to glow and wave, and how long
// they take to come round again.
NSArray<SGKaraokeLine *> *SGRLyricsSampleLines(void);
NSInteger SGRLyricsSampleLength(void);

// LyricsLookSettings.m: the Lyrics page in the redesign, leading with the preview, the presets under it
// and their sliders in a sheet, then `sections`.
@class SGModSection;
UIViewController *SGRLyricsSettingsPage(NSString *title, NSString *intro, NSArray<SGModSection *> *sections);
