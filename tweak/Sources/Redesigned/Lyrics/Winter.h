// Snow over the lyrics page, the way Spicy Lyrics has it for Christmas and winter songs. A song counts as a winter
// song when its title or album names one of a list of carols and Christmas words (the same list Spicy Lyrics checks
// first; its server-side list of more songs is not used). Soft white flakes fall in three sizes over the whole page,
// which keeps its touches. Reduce Motion and Low Power Mode leave it off.
//
// Settings: Snow (Off, Winter songs, Every song; Winter songs to begin with) and its Amount. The page reads them
// when it is shown and when the song changes.
//
// Threading: main thread only.
#import <UIKit/UIKit.h>
#import "Settings/SGModPage.h"

#define SGRKeySnow @"spotifyglass.redesign.snow"
#define SGRKeySnowAmount @"spotifyglass.redesign.snow.amount"

// Puts the snow on the lyrics page's view, once; it follows the settings and the song from then on.
void SGRSnowAttach(UIView *page);
// The Lyrics page's rows for it.
NSArray<SGModRow *> *SGRSnowRows(void);
