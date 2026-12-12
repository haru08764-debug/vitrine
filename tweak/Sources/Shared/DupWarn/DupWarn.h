// Duplicate song warning on the add-to-playlist sheet: when the track the sheet was opened for
// already is in a listed playlist (the very same track, or the same song from another album), the
// playlist's row gets a warning by its track count. Experimental.
//
// The sheet's rows carry a name and a count but no URI, so the name-to-playlist map is read out of
// Spotify's own JSON answers (SGDupWarnRegisterJSON). A playlist's tracks come from spclient's
// context-resolve, their names and albums from extended-metadata, the same endpoints AlbumQueue and
// Music Haptics ask with SGSpclientHeaders.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, SGDupState) {
    SGDupUnknown,   // not checked yet, or the check failed or only read a partial track list
    SGDupNone,      // no copy of the song is in this playlist
    SGDupFound,     // the song is in this playlist already: the same track, or another album's
};

// The track the sheet was opened for, from the Add to playlist action's URL. Nil or not a track
// turns the warning off until the next sheet.
void SGDupWarnSetTrack(NSString *trackURI);
// The sheet showed; a remembered track older than this stays only when fresh.
void SGDupWarnSheetOpened(void);
BOOL SGDupWarnActive(void);

// A JSON answer of Spotify's own, any of them: playlist names, counts and URIs are read out of it.
void SGDupWarnRegisterJSON(id json, NSURL *source);
// The playlist URI for a row's name and count, when the registry names one.
NSString *SGDupWarnPlaylistURI(NSString *name, NSNumber *count);
// How many playlists the registry holds (experimental diagnostics).
NSUInteger SGDupWarnRegistryCount(void);

// The settled state of a playlist for the current track; SGDupUnknown until SGDupWarnCheck ends.
SGDupState SGDupWarnState(NSString *playlistURI);
// Starts the contents and metadata walk for one playlist unless it ran already.
void SGDupWarnCheck(NSString *playlistURI);
// Posted on the main queue when a playlist's state settles; object is the playlist URI.
extern NSNotificationName const SGDupWarnCheckedNotification;
// Experimental: the last few sniffed JSON answers, summarized one per line (read by SGPasteDump).
NSString *SGDupWarnDebugNotes(void);
