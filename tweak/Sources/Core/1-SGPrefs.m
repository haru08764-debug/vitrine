#import "SGPrefs.h"

BOOL SGFlag(NSString *key, BOOL fallback) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    id value = [store objectForKey:key];
    if (value) return [value boolValue];
    return fallback && ![store boolForKey:SGKeyStock];
}

BOOL SGEnabled(NSString *key) {
    return SGFlag(key, YES);
}

BOOL SGHidden(NSString *key) {
    return SGFlag(key, NO);
}

void SGSetEnabled(NSString *key, BOOL on) {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:key];
}

NSInteger SGInt(NSString *key, NSInteger fallback) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return value ? [value integerValue] : fallback;
}

void SGSetInt(NSString *key, NSInteger value) {
    [NSUserDefaults.standardUserDefaults setInteger:value forKey:key];
}

NSString *const SGFlagOverridePrefix = @"spotifyglass.flag.";

id SGFlagOverride(NSString *key) {
    return [NSUserDefaults.standardUserDefaults objectForKey:[SGFlagOverridePrefix stringByAppendingString:key]];
}

void SGSetFlagOverride(NSString *key, id value) {
    key = [SGFlagOverridePrefix stringByAppendingString:key];
    if (value) [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
}

void SGMigrateKey(NSString *from, NSString *to) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    id value = [store objectForKey:from];
    if (!value || [store objectForKey:to]) return;
    [store setObject:value forKey:to];
    [store removeObjectForKey:from];
}

void SGRestartSpotify(void) {
    [NSUserDefaults.standardUserDefaults synchronize];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
}

// The settings a fresh install starts with: the owner's own export, minus what belongs to one install
// (tokens, last track, device paths). They are registered defaults, so any value the user stores wins
// and the reset row falls back to them. Runs before the other constructors.
__attribute__((constructor(101))) static void SGRegisterDefaultSettings(void) {
    static const char *json = "{\"spotifyglass.adblock.ads\":true,\"spotifyglass.adblock.premium\":true,\"spotifyglass.adblock.upsells\":true,\"spotifyglass.automix\":true,\"spotifyglass.blockTelemetry\":true,\"spotifyglass.cleanSharedLinks\":true,\"spotifyglass.flag.ios-feature-nowplayingbar.add_button\":0,\"spotifyglass.font\":1,\"spotifyglass.haptics.controls\":true,\"spotifyglass.haptics.music\":true,\"spotifyglass.lockScreenLyrics\":true,\"spotifyglass.lockscreen.artwork\":1,\"spotifyglass.lossless\":true,\"spotifyglass.lyrics.ai\":\"googlefree\",\"spotifyglass.lyrics.translateAhead\":true,\"spotifyglass.lyrics.translateAuto\":true,\"spotifyglass.lyrics.translateEverySong\":false,\"spotifyglass.lyrics.translationCache\":true,\"spotifyglass.lyricsCredit\":true,\"spotifyglass.lyricsPreferWordTiming\":true,\"spotifyglass.lyricsSimulateWords\":true,\"spotifyglass.motion.sources\":[\"applemusic\",\"canvas\"],\"spotifyglass.redesign\":true,\"spotifyglass.redesign.accent\":16395592,\"spotifyglass.redesign.accent.custom\":3666432,\"spotifyglass.redesign.album.motion\":true,\"spotifyglass.redesign.artist.logo\":true,\"spotifyglass.redesign.fluid.shader\":true,\"spotifyglass.redesign.hide.barConnect\":true,\"spotifyglass.redesign.lyrics.autoHide\":true,\"spotifyglass.redesign.lyrics.landscape\":true,\"spotifyglass.redesign.lyrics.landscapeBlur\":true,\"spotifyglass.redesign.navbar\":true,\"spotifyglass.redesign.navbar.layout\":[{\"id\":\"ホーム\",\"title\":\"ホーム\"},{\"id\":\"検索\",\"title\":\"検索\"},{\"icon\":\"music.note.square.stack.fill\",\"iconSet\":\"symbols\",\"id\":\"60ACD374-912C-4BF7-9E34-042ABA8217A0\",\"title\":\"ライブラリ\",\"uri\":\"spotify:collection\"},{\"id\":\"制作する\",\"title\":\"制作する\"},{\"hidden\":true,\"id\":\"マイライブラリ\",\"title\":\"マイライブラリ\"}],\"spotifyglass.redesign.navbar.minimize\":true,\"spotifyglass.redesign.nowPlayingBar.inlineConnect\":true,\"spotifyglass.redesign.player.background\":2,\"spotifyglass.redesign.untested\":false,\"spotifyglass.sing.button\":true,\"spotifyglass.sing.ignoreHeat\":true,\"spotifyglass.sing.prepareAhead\":true,\"spotifyglass.sing.spatial\":true,\"spotifyglass.stock\":true}";
    NSData *data = [NSData dataWithBytes:json length:strlen(json)];
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([parsed isKindOfClass:NSDictionary.class]) [NSUserDefaults.standardUserDefaults registerDefaults:parsed];
}
