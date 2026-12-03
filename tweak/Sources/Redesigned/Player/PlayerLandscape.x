// Player redesign: the lyrics turn sideways with the phone onto a landscape screen of their own, laid out
// as Spicy Lyrics lays its own out: the cover fills the screen's height on the left, dimmed, its trailing
// edge dissolving into the blurred art behind the lines that stand large on the right. The title, the artist and a progress
// bar sit in the bottom leading corner and never fade, and the controls rest over the cover until a touch
// asks for them.
// A track without lines keeps the screen: the cover grows to the screen's height with the title and the
// controls beside it, until a track with lines comes on.
// A track with moving artwork (its Canvas or Apple Music's animated cover) plays it where the cover stands,
// dimmed and dissolving with it; a track without one keeps its still cover, as the player does
// (PlayerMotion.x).
// The controls fade after a few seconds without a touch and come back at a tap, as in the player: the
// tap that brings them back lands on a clear shield over the screen, so it never seeks. The button in the
// top trailing corner turns the screen back to portrait, as VoiceOver's escape does, for a phone held
// flat or on its side; the screen stays shut then until the phone has stood upright again.
//
// Spotify's iPhone Info.plist allows portrait only, and UIKit asks the app delegate's
// -application:supportedInterfaceOrientationsForWindow: in its place where there is one. So the delegate
// answers landscape for this screen's own window and portrait for every other, and the scene is asked to
// turn while the window is up. Spotify's own windows never turn.
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRFluid.h"
#import "Redesigned/Lyrics/LyricsLook.h"
#import "Redesigned/Lyrics/SGRKaraokeView.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SGLastTrack.h"
#import "Player.h"

static const CGFloat kSide = 32, kCoverGap = 16, kControlSide = 44;
// The cover's share of the screen's width while the lines stand beside it; the rest is the lines'.
static const CGFloat kCoverShare = 0.42;
// The dim over the whole cover, where its dissolve into the blurred art starts, and the bottom shade
// behind the title's corner: the lines and the title read over the art, as Spicy Lyrics sets them.
static const CGFloat kCoverShade = 0.35, kCoverFadeFrom = 0.5, kBottomShade = 0.75;
// The progress bar under the artist: its height and the room the clock labels take under it.
static const CGFloat kProgressHeight = 4, kProgressGap = 6, kClockHeight = 16, kClockSize = 12;
// The title and the controls beside the cover of a track without lines.
static const CGFloat kBareInfoWidth = 300, kBareControlsWidth = 200;
static const NSTimeInterval kLandscapeRest = 4;
// The clock the progress bar runs on; position reports come between fires, so it polls.
static const NSTimeInterval kProgressRest = 0.5;

static UIWindow *sg_window;
// Shut from the screen: turning the phone again does not reopen it until it has stood upright.
static BOOL sg_shut;

#pragma mark - the screen

@interface SGRLandscapeLyricsController : UIViewController <SGPlayerStateObserver, UIGestureRecognizerDelegate>
@end

@implementation SGRLandscapeLyricsController {
    SGRArtworkField *_field;
    UIImageView *_blurBackdrop;   // the cover blurred across the whole screen, when the Lyrics page asks for it
    UIView *_blurDim;             // and the dim that keeps the lines readable over it
    NSUInteger _blurSerial;       // a blur that lands after a newer ask is dropped
    NSString *_shownTrack;        // the title and artist on show, so a change of track is told from a repeat
    UIImageView *_cover;
    UIView *_shade;             // the dim over the cover, dissolving with it into the lines' side
    CAGradientLayer *_coverFade, *_bottomShade;
    SGMarqueeLabel *_title, *_artist;
    UIView *_progressTrack, *_progressFill;
    UIView *_seekZone;          // a finger's width around the bar: a tap or a drag on it seeks
    BOOL _scrubbing;            // the bar follows the finger, not the position
    UILabel *_elapsed, *_length;
    NSTimer *_clock;            // the progress bar's own, polling the position
    UIStackView *_controls;
    UIButton *_play, *_close;
    UIView *_stage;   // the lines' own view: the karaoke view dims every sibling it has
    SGRKaraokeView *_lyrics;
    AVQueuePlayer *_motionPlayer;
    AVPlayerLooper *_motionLooper;
    AVPlayerLayer *_motion;   // the moving cover: over the still art, under the dim, masked with the cover
    NSString *_motionTrack;   // the track whose clip was asked for, so a state asks once
    NSTimer *_rest;
    UITapGestureRecognizer *_hide;   // only while the controls are up
    UIView *_shield;                 // only while they are not: the touch that brings them back
    BOOL _bare;                      // the track playing has no lines: the cover takes the screen
}

// A position as m:ss, as the player's own clock writes it.
static NSString *clockTime(double seconds) {
    NSInteger whole = MAX(0, (NSInteger)llround(seconds));
    return [NSString stringWithFormat: @"%ld:%02ld", (long)(whole / 60), (long)(whole % 60)];
}

// Portrait once the screen is on its way out, or the scene could not turn back while it fades.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return sg_window.rootViewController == self ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

// A glyph in a 44pt square, so the touch is as large as the default control whatever the glyph's size.
static UIButton *controlButton(NSString *symbol, CGFloat size, NSString *label, SEL action, id target) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    button.accessibilityLabel = label;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [button.widthAnchor constraintEqualToConstant:kControlSide].active = YES;
    [button.heightAnchor constraintEqualToConstant:kControlSide].active = YES;
    return button;
}

// The title and the artist at the phone's text size, capped where the column still holds a cover.
- (void)applyFonts {
    _title.font = SGRFont(UIFontTextStyleTitle3, UIFontWeightBold, UIContentSizeCategoryExtraExtraExtraLarge);
    _artist.font = SGRFont(UIFontTextStyleCallout, UIFontWeightRegular, UIContentSizeCategoryExtraExtraExtraLarge);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self applyFonts];
    [self.view setNeedsLayout];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    // The player's own field behind the screen, so the colors carry over from the portrait player.
    _field = [[SGRArtworkField alloc] initWithFrame:self.view.bounds];
    _field.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _field.showsBackdrop = YES;
    _field.fluid = YES;
    NSString *identity = nil;
    UIImage *art = SGRNowPlayingArtwork(NULL, &identity);
    if (art) [_field setArtwork:art identity:identity animated:NO];
    [self.view addSubview:_field];

    // The blurred cover over the field, under everything else: the cover's own trailing edge dissolves into it.
    _blurBackdrop = [[UIImageView alloc] initWithFrame:self.view.bounds];
    _blurBackdrop.contentMode = UIViewContentModeScaleAspectFill;
    _blurBackdrop.clipsToBounds = YES;
    _blurBackdrop.alpha = 0;
    _blurBackdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_blurBackdrop];
    _blurDim = [[UIView alloc] initWithFrame:self.view.bounds];
    _blurDim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.4];
    _blurDim.alpha = 0;
    _blurDim.userInteractionEnabled = NO;
    _blurDim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_blurDim];

    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    _cover.image = art;
    [self.view addSubview:_cover];

    // The moving cover plays over the still art and under the dim, so the mask dissolves it with the cover.
    _motion = [AVPlayerLayer layer];
    _motion.videoGravity = AVLayerVideoGravityResizeAspectFill;
    [_cover.layer insertSublayer:_motion atIndex:0];

    // The dim rides on the cover, so it moves with it between the two layouts. The trailing edge's fade
    // is the cover's mask, not a black gradient over it: the art dissolves into the field's blurred self
    // behind the lines, the way Spicy Lyrics lets its own art blur out under them.
    _shade = [[UIView alloc] initWithFrame:_cover.bounds];
    _shade.backgroundColor = [UIColor colorWithWhite:0 alpha:kCoverShade];
    _shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_cover addSubview:_shade];
    _coverFade = [CAGradientLayer layer];
    _coverFade.colors = @[(id)UIColor.whiteColor.CGColor, (id)UIColor.clearColor.CGColor];
    _coverFade.locations = @[@(kCoverFadeFrom), @1];
    _coverFade.startPoint = CGPointMake(0, 0.5);
    _coverFade.endPoint = CGPointMake(1, 0.5);
    _bottomShade = [CAGradientLayer layer];
    _bottomShade.colors = @[(id)UIColor.clearColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:kBottomShade].CGColor];
    _bottomShade.locations = @[@0.5, @1];
    _bottomShade.startPoint = CGPointMake(0.5, 0);
    _bottomShade.endPoint = CGPointMake(0.5, 1);
    [_cover.layer addSublayer:_bottomShade];

    // A title or artist too long for the column scrolls, as the player's own do.
    _title = [SGMarqueeLabel new];
    _title.textColor = UIColor.whiteColor;
    _artist = [SGMarqueeLabel new];
    _artist.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    [self applyFonts];
    [self.view addSubview:_title];
    [self.view addSubview:_artist];
    // Where the Music app keeps a song's minimize: the way back to the player, for a phone that is not
    // turned back.
    _close = controlButton(@"arrow.down.right.and.arrow.up.left", 17, @"Exit full screen", @selector(turnBack), self);
    [self.view addSubview:_close];

    // The progress bar and its clocks under the artist, always up, as Spicy Lyrics keeps them: they are
    // the screen's answer to how far the song has run, not a control.
    _progressTrack = [UIView new];
    _progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    _progressTrack.layer.cornerRadius = kProgressHeight / 2;
    _progressTrack.clipsToBounds = YES;
    _progressFill = [UIView new];
    _progressFill.backgroundColor = UIColor.whiteColor;
    _progressFill.layer.cornerRadius = kProgressHeight / 2;
    [_progressTrack addSubview:_progressFill];
    [self.view addSubview:_progressTrack];
    _seekZone = [UIView new];
    _seekZone.accessibilityLabel = @"Seek";
    [_seekZone addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(scrub:)]];
    [_seekZone addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(scrub:)]];
    [self.view addSubview:_seekZone];
    UIFont *clockFont = [UIFont monospacedDigitSystemFontOfSize:kClockSize weight:UIFontWeightMedium];
    _elapsed = [UILabel new];
    _elapsed.font = clockFont;
    _elapsed.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    _length = [UILabel new];
    _length.font = clockFont;
    _length.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    _length.textAlignment = NSTextAlignmentRight;
    [self.view addSubview:_elapsed];
    [self.view addSubview:_length];
    __weak SGRLandscapeLyricsController *weakClock = self;
    _clock = [NSTimer scheduledTimerWithTimeInterval:kProgressRest repeats:YES block:^(NSTimer *timer) {
        [weakClock updateProgress];
    }];

    _play = controlButton(@"pause.fill", 30, @"Pause", @selector(togglePlay), self);
    _controls = [[UIStackView alloc] initWithArrangedSubviews:@[
        controlButton(@"backward.fill", 24, @"Previous track", @selector(previous), self), _play,
        controlButton(@"forward.fill", 24, @"Next track", @selector(next), self),
    ]];
    _controls.distribution = UIStackViewDistributionEqualSpacing;
    _controls.alignment = UIStackViewAlignmentCenter;
    [self.view addSubview:_controls];

    _stage = [UIView new];
    [self.view addSubview:_stage];
    _lyrics = [[SGRKaraokeView alloc] initWithFrame:CGRectZero];
    _lyrics.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_stage addSubview:_lyrics];
    __weak SGRLandscapeLyricsController *weakSelf = self;
    _lyrics.browsingBegan = ^{ [weakSelf rest]; };

    _hide = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(rest)];
    _hide.delegate = self;   // a touch on the seek bar is the bar's, not a tap that puts the controls away
    [self.view addGestureRecognizer:_hide];
    _shield = [[UIView alloc] initWithFrame:self.view.bounds];
    _shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _shield.accessibilityElementsHidden = YES;
    [_shield addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(wake)]];
    [_shield addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(wake)]];
    [self updateBare:YES];
    SGAddPlayerStateObserver(self);
    [self playerStateDidChange:SGPlayerState()];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(artworkChanged)
                                               name:SGRNowPlayingArtworkDidChangeNotification object:nil];
    // The shield is hidden from VoiceOver, so turning it on brings the controls back and keeps them.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(wake)
                                               name:UIAccessibilityVoiceOverStatusDidChangeNotification object:nil];
    // The moving cover holds while the app is not in front and comes back with it.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateMotionPlayback)
                                               name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateMotionPlayback)
                                               name:UIApplicationDidBecomeActiveNotification object:nil];
    // The cover's color paints the progress and the controls, and the Lyrics page's switches apply at once.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applyAccent)
                                               name:SGRPlayerCoverAccentDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshBlur)
                                               name:SGRLyricsLookDidChangeNotification object:nil];
    [self applyAccent];
    [self refreshBlur];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_rest invalidate];
    [_clock invalidate];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGRect safe = UIEdgeInsetsInsetRect(bounds, self.view.safeAreaInsets);
    CGFloat titleHeight = ceil(_title.font.lineHeight), artistHeight = ceil(_artist.font.lineHeight);
    CGFloat controlsHeight = kControlSide;
    BOOL bare = _bare;
    // The art's dressing is the lines' layout's: dimmed, unfaded cornered again when the cover is alone.
    _cover.layer.cornerRadius = bare ? SGRRadiusArtwork : 0;
    _cover.layer.mask = bare ? nil : _coverFade;
    _shade.hidden = _bottomShade.hidden = bare;
    _progressTrack.hidden = _seekZone.hidden = _elapsed.hidden = _length.hidden = bare;
    if (!bare) {
        // The cover fills the screen's height on the left and dissolves to the right; the lines stand on
        // the rest, and the title, artist and progress sit in the bottom leading corner over the art.
        CGFloat coverWidth = round(bounds.size.width * kCoverShare);
        _cover.frame = CGRectMake(0, 0, coverWidth, bounds.size.height);
        _coverFade.frame = _cover.bounds;
        _bottomShade.frame = _cover.bounds;
        [self layOutMotion];
        CGFloat left = CGRectGetMinX(safe) + kSide;
        CGFloat infoWidth = coverWidth - left - kSide;
        CGFloat timesTop = CGRectGetMaxY(safe) - kClockHeight - kCoverGap;
        CGFloat barTop = timesTop - kProgressGap - kProgressHeight;
        _progressTrack.frame = CGRectMake(left, barTop, infoWidth, kProgressHeight);
        _seekZone.frame = CGRectInset(_progressTrack.frame, -8, -14);
        _elapsed.frame = CGRectMake(left, timesTop, infoWidth / 2, kClockHeight);
        _length.frame = CGRectMake(left + infoWidth / 2, timesTop, infoWidth / 2, kClockHeight);
        _artist.frame = CGRectMake(left, barTop - kCoverGap - artistHeight, infoWidth, artistHeight);
        _title.frame = CGRectMake(left, CGRectGetMinY(_artist.frame) - titleHeight, infoWidth, titleHeight);
        _controls.frame = CGRectMake(round((coverWidth - 200) / 2), CGRectGetMidY(safe) - controlsHeight / 2, 200, controlsHeight);
        _close.frame = CGRectMake(CGRectGetMaxX(safe) - kControlSide - kCoverGap, CGRectGetMinY(safe) + kCoverGap, kControlSide, kControlSide);
        CGFloat linesLeft = coverWidth;
        _stage.frame = CGRectMake(linesLeft, CGRectGetMinY(safe), CGRectGetMaxX(safe) - linesLeft - kCoverGap, safe.size.height);
        _lyrics.frame = _stage.bounds;
        [self updateProgress];
        return;
    }

    // The cover at the screen's height and the title and controls beside it, the two centered as one. The
    // lines keep their place above, so they come back from where they will stand.
    CGFloat side = safe.size.height - 2 * kSide;
    CGFloat info = MIN(kBareInfoWidth, safe.size.width - 3 * kSide - side);
    CGFloat x = CGRectGetMidX(safe) - (side + kSide + info) / 2;
    _cover.frame = CGRectMake(x, CGRectGetMidY(safe) - side / 2, side, side);
    [self layOutMotion];
    CGFloat infoLeft = x + side + kSide;
    CGFloat textHeight = MAX(titleHeight + artistHeight, kControlSide);
    CGFloat textTop = CGRectGetMidY(safe) - (textHeight + kCoverGap + controlsHeight) / 2;
    _close.frame = CGRectMake(infoLeft + info - kControlSide + 12, textTop + (textHeight - kControlSide) / 2, kControlSide, kControlSide);
    _title.frame = CGRectMake(infoLeft, textTop + (textHeight - titleHeight - artistHeight) / 2, info - kControlSide, titleHeight);
    _artist.frame = CGRectMake(infoLeft, CGRectGetMaxY(_title.frame), info - kControlSide, artistHeight);
    _controls.frame = CGRectMake(infoLeft, textTop + textHeight + kCoverGap, MIN(kBareControlsWidth, info), controlsHeight);
}

// The bar's fill and the two clocks, from the last state the player reported. The position runs on by
// itself between reports (Headers/SPTPlayer.h), so a slow poll keeps up.
- (void)updateProgress {
    if (_scrubbing) return;
    SPTPlayerState *state = SGPlayerState();
    CGFloat duration = state.duration;
    CGFloat share = duration > 0 ? MIN(MAX(state.position / duration, 0), 1) : 0;
    _progressFill.frame = CGRectMake(0, 0, _progressTrack.bounds.size.width * share, kProgressHeight);
    _elapsed.text = clockTime(state.position);
    _length.text = clockTime(duration);
}

// A tap or a drag on the bar: the fill and the elapsed clock follow the finger, and the song seeks where it lets go.
// The bar holds the finger's place a moment after, until the player has reported the new position.
- (void)scrub:(UIGestureRecognizer *)gesture {
    CGFloat width = _progressTrack.bounds.size.width;
    double duration = SGPlayerState().duration;
    UIGestureRecognizerState phase = gesture.state;
    if (phase == UIGestureRecognizerStateCancelled || phase == UIGestureRecognizerStateFailed) {
        _scrubbing = NO;
        [self updateProgress];
        return;
    }
    if (width <= 0 || duration <= 0) return;
    if (phase != UIGestureRecognizerStateBegan && phase != UIGestureRecognizerStateChanged && phase != UIGestureRecognizerStateEnded) return;
    CGFloat share = MIN(MAX([gesture locationInView:_progressTrack].x / width, 0), 1);
    _scrubbing = YES;
    _progressFill.frame = CGRectMake(0, 0, width * share, kProgressHeight);
    _elapsed.text = clockTime(share * duration);
    [self restartRest];
    if (phase != UIGestureRecognizerStateEnded) return;
    SGKaraokeSeek((NSInteger)llround(share * duration * 1000));
    __weak SGRLandscapeLyricsController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRLandscapeLyricsController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_scrubbing = NO;
        [strongSelf updateProgress];
    });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    return ![touch.view isDescendantOfView:_seekZone];
}

// The moving cover fills the cover, whatever its shape; the video's gravity crops it. A layer's frame
// animates with the view's layout without this.
- (void)layOutMotion {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _motion.frame = _cover.bounds;
    [CATransaction commit];
}

// The clip runs while the screen is in front and the song is on, and holds otherwise, as the player's own
// does (PlayerMotion.x).
- (void)updateMotionPlayback {
    if (!_motionPlayer) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive && !SGPlayerState().isPaused) [_motionPlayer play];
    else [_motionPlayer pause];
}

// The track's moving artwork, asked for once a track and let go when it has none or motion is held off:
// under Reduce Motion or Low Power Mode the still cover stays, as the player's own does. The last track
// played is not the one on, so only a track Spotify has now is walked. A Canvas that turns up after the
// walk is the player's follower's find, not this one's: the next track's ask picks it up from the store.
- (void)updateMotionFor:(SPTPlayerState *)state {
    SGShownTrack *shown = SGShownTrackNow();
    NSString *uri = shown.current ? shown.uri : nil;
    if (uri == _motionTrack || [uri isEqualToString:_motionTrack]) return;
    _motionTrack = uri;
    [self setMotionFile:nil];
    if (!uri || SGRReduceMotion() || NSProcessInfo.processInfo.lowPowerModeEnabled) return;
    __weak SGRLandscapeLyricsController *weakSelf = self;
    SGMotionClipFor(uri, shown.canvasURL, shown.artist, shown.album, SGMotionTall, SGMotionPixels(),
                    ^(NSURL *file, NSString *source) {
        SGRLandscapeLyricsController *strongSelf = weakSelf;
        if (!strongSelf || ![uri isEqualToString:strongSelf->_motionTrack]) return;
        [strongSelf setMotionFile:file];
        if (file) SGLog(@"redesign player: the landscape cover moves, %@ from %@", file.lastPathComponent, source);
        else SGLog(@"redesign player: no moving artwork for the landscape cover");
    });
}

// A clip loops muted where the cover stands; nil brings the still cover back.
- (void)setMotionFile:(NSURL *)file {
    [_motionPlayer pause];
    if (!file) {
        _motionPlayer = nil;
        _motionLooper = nil;
        _motion.player = nil;
        return;
    }
    _motionPlayer = [AVQueuePlayer new];
    _motionPlayer.muted = YES;
    _motionPlayer.preventsDisplaySleepDuringVideoPlayback = NO;
    _motionLooper = [AVPlayerLooper playerLooperWithPlayer:_motionPlayer templateItem:[AVPlayerItem playerItemWithURL:file]];
    _motion.player = _motionPlayer;
    [self updateMotionPlayback];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self restartRest];
}

// The window comes up clear and fades in as the scene turns, so the screen is never seen laid out upright.
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    UIWindow *window = self.view.window;
    if (!window || window != sg_window || size.width <= size.height) return;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        window.alpha = 1;
    } completion:nil];
}

- (void)artworkChanged {
    NSString *identity = nil;
    UIImage *art = SGRNowPlayingArtwork(NULL, &identity);
    if (!art) return;
    // On the field's clock, so the cover and the colors behind it change as one.
    UIImageView *cover = _cover;
    [UIView transitionWithView:cover duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{ cover.image = art; } completion:nil];
    [_field setArtwork:art identity:identity animated:YES];
    [self refreshBlur];
}

// The cover's color on the progress bar's fill and the glyphs of the controls, white while none is followed
// (Follow the cover, Player settings). It changes with the cover, on the field's clock.
- (void)applyAccent {
    UIColor *accent = SGRPlayerCoverAccentColor() ?: UIColor.whiteColor;
    NSMutableArray<UIView *> *glyphs = [NSMutableArray arrayWithArray:_controls.arrangedSubviews];
    if (_close) [glyphs addObject:_close];
    UIView *fill = _progressFill;
    [UIView animateWithDuration:self.view.window ? SGRCrossfade : 0 animations:^{
        fill.backgroundColor = accent;
        for (UIView *glyph in glyphs) glyph.tintColor = accent;
    }];
}

// A copy of the cover small and blurred, made off the main thread: a few dozen pixels blurred and stretched across
// the screen look like a heavy blur at the price of none.
static UIImage *blurredCopy(UIImage *image) {
    if (!image.CGImage || image.size.width < 1 || image.size.height < 1) return nil;
    CGFloat width = 96, height = MAX(1, round(width * image.size.height / image.size.width));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    UIImage *small = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(width, height) format:format]
        imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [image drawInRect:CGRectMake(0, 0, width, height)];
        }];
    CIImage *input = [CIImage imageWithCGImage:small.CGImage];
    CIFilter *filter = [CIFilter filterWithName:@"CIGaussianBlur"];
    [filter setValue:[input imageByClampingToExtent] forKey:kCIInputImageKey];
    [filter setValue:@6 forKey:kCIInputRadiusKey];
    CIImage *output = [filter.outputImage imageByCroppingToRect:input.extent];
    CIContext *context = [CIContext contextWithOptions:nil];
    CGImageRef cg = [context createCGImage:output fromRect:input.extent];
    if (!cg) return small;
    UIImage *blurred = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return blurred;
}

// The blurred background, as the Lyrics page's switch has it: on lays the cover blurred over the whole screen under
// the dimmed art and the lines; off puts the field's own back. Called when the switch changes and with every cover.
- (void)refreshBlur {
    BOOL on = SGHidden(SGRKeyLandscapeBlur);
    NSUInteger serial = ++_blurSerial;
    UIImageView *backdrop = _blurBackdrop;
    UIView *dim = _blurDim;
    void (^show)(BOOL) = ^(BOOL shown) {
        void (^change)(void) = ^{
            // With the flowing warp on (Player page, Fluid), the field behind is the Spicy Lyrics style warp, so it shows
            // under the dim in place of the still blurred cover; with it off the still blur is laid over, as before.
            backdrop.alpha = shown && !SGEnabled(SGRKeyFluidShader) ? 1 : 0;
            dim.alpha = shown ? 1 : 0;
        };
        if (self.view.window) SGRAnimate(SGRMotionFade, change, nil);
        else change();
    };
    if (!on) {
        show(NO);
        return;
    }
    NSString *identity = nil;
    UIImage *art = SGRNowPlayingArtwork(NULL, &identity);
    if (!art) return;
    __weak SGRLandscapeLyricsController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *blurred = blurredCopy(art);
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRLandscapeLyricsController *strongSelf = weakSelf;
            if (!strongSelf || !blurred || serial != strongSelf->_blurSerial) return;
            [UIView transitionWithView:backdrop duration:backdrop.alpha > 0 ? SGRCrossfade : 0
                               options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                            animations:^{ backdrop.image = blurred; } completion:nil];
            show(YES);
        });
    });
}

// A new track: the title and artist dissolve into the new ones, and the lines come in from clear as the new
// song's own arrive, with the cover and the colors changing on the field's clock (artworkChanged).
- (void)setTitle:(NSString *)title artist:(NSString *)artist changed:(BOOL)changed {
    SGMarqueeLabel *titleLabel = _title, *artistLabel = _artist;
    if (!changed || !self.view.window || SGRReduceMotion()) {
        titleLabel.text = title;
        artistLabel.text = artist;
        return;
    }
    UIViewAnimationOptions options = UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowAnimatedContent;
    [UIView transitionWithView:titleLabel duration:SGRCrossfade options:options animations:^{ titleLabel.text = title; } completion:nil];
    [UIView transitionWithView:artistLabel duration:SGRCrossfade options:options animations:^{ artistLabel.text = artist; } completion:nil];
    if (!_bare) {
        UIView *stage = _stage;
        stage.alpha = 0;
        SGRAnimate(SGRMotionFade, ^{ stage.alpha = 1; }, nil);
    }
}

// Lines in: the lines' layout at once. None (the player's own verdict, after its grace): the cover's.
// Otherwise the layout stays, so a track change does not flash between the two. A track change alone never
// takes the lines away: the player may not have heard of it yet, and would still count the last one's grace.
- (void)updateBare:(BOOL)mayGoBare {
    BOOL bare = _bare;
    if (SGRPlayerLyricsAvailable()) bare = NO;
    else if (mayGoBare && SGRPlayerLyricsNone()) bare = YES;
    if (bare == _bare) return;
    _bare = bare;
    SGLog(@"redesign player: landscape %@", bare ? @"without lines, the cover takes the screen" : @"with lines");
    // The lines leave the window while they are away, so their display link stops with them.
    if (!bare) [self.view insertSubview:_stage aboveSubview:_controls];
    UIView *stage = _stage;
    void (^change)(void) = ^{
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        stage.alpha = bare ? 0 : 1;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        if (self->_bare) [stage removeFromSuperview];
    };
    if (self.view.window) SGRAnimateLayout(self.view, change, done);
    else {
        change();
        done(YES);
    }
    // Without lines there is nothing to read past the controls, so they stay.
    if (bare) [self wake];
    else [self restartRest];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (!state) return;
    [self updateBare:NO];
    NSString *shownKey = [NSString stringWithFormat:@"%@\n%@", state.track.trackTitle ?: @"", state.track.artistName ?: @""];
    BOOL trackChanged = _shownTrack && ![shownKey isEqualToString:_shownTrack];
    _shownTrack = shownKey;
    [self setTitle:state.track.trackTitle artist:state.track.artistName changed:trackChanged];
    [_play setImage:[UIImage systemImageNamed:state.isPaused ? @"play.fill" : @"pause.fill" withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:30 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    _play.accessibilityLabel = state.isPaused ? @"Play" : @"Pause";
    _field.motionHeld = state.isPaused;
    [self updateMotionPlayback];
    [self updateMotionFor:state];
    [self updateProgress];
    // A pause brings the controls back and keeps them; playing again, from here or anywhere, starts the
    // clock. The tap on the play button cannot: the state saying so arrives a beat after it.
    if (state.isPaused) [self setControlsShown:YES];
    else if (!_rest && !_shield.superview) [self restartRest];
}

#pragma mark - controls

- (id<SPTPlayer>)player {
    id player = SGKaraokePlayer();
    return [player conformsToProtocol:@protocol(SPTPlayer)] || [player respondsToSelector:@selector(pause:)] ? player : nil;
}

- (void)togglePlay {
    id<SPTPlayer> player = self.player;
    if (SGPlayerState().isPaused) [player resume:nil];
    else [player pause:nil];
    [self restartRest];
}

- (void)previous {
    [self.player skipToPreviousTrackWithOptions:nil];
    [self restartRest];
}

- (void)next {
    [self.player skipToNextTrackWithOptions:nil];
    [self restartRest];
}

- (void)turnBack {
    sg_shut = YES;
    SGRPlayerShowLandscape(NO);
}

// VoiceOver's two-finger scrub.
- (BOOL)accessibilityPerformEscape {
    [self turnBack];
    return YES;
}

// The lines on their own, unless VoiceOver needs the controls to be there.
- (void)rest {
    if (!_bare && !UIAccessibilityIsVoiceOverRunning()) [self setControlsShown:NO];
}

- (void)wake {
    [self setControlsShown:YES];
}

- (void)setControlsShown:(BOOL)shown {
    [_rest invalidate];
    _rest = nil;
    _hide.enabled = shown;
    if (shown) [_shield removeFromSuperview];
    else if (!_shield.superview) {
        _shield.frame = self.view.bounds;
        [self.view addSubview:_shield];
    }
    // Back at a tap with the Kit's response, from where a fade out is; they go with the slow fade, as the
    // portrait player's do (PlayerLyrics.x).
    // The title, the artist and the progress stay: they are the screen's reading of the song, not
    // controls, and Spicy Lyrics keeps its own up the same way.
    SGRAnimate(shown ? SGRMotionRespond : SGRMotionFade, ^{
        for (UIView *view in @[self->_controls, self->_close]) view.alpha = shown ? 1 : 0;
        self->_lyrics.extrasHidden = !shown;
    }, nil);
    if (shown) [self restartRest];
}

- (void)restartRest {
    [_rest invalidate];
    _rest = nil;
    if (_bare || !SGEnabled(SGRKeyLyricsAutoHide) || SGPlayerState().isPaused || UIAccessibilityIsVoiceOverRunning()) return;
    __weak SGRLandscapeLyricsController *weakSelf = self;
    _rest = [NSTimer scheduledTimerWithTimeInterval:kLandscapeRest repeats:NO block:^(NSTimer *timer) {
        // A sheet over the lines (a line's meanings) keeps them up, and the clock runs again behind it.
        SGRLandscapeLyricsController *strongSelf = weakSelf;
        if (strongSelf.presentedViewController) [strongSelf restartRest];
        else [strongSelf rest];
    }];
}

@end

#pragma mark - turning

static UIInterfaceOrientationMask (*sg_origOrientations)(id, SEL, UIApplication *, UIWindow *);

static UIInterfaceOrientationMask orientationsFor(id self, SEL _cmd, UIApplication *application, UIWindow *window) {
    if (window && window == sg_window) return UIInterfaceOrientationMaskLandscape;
    return sg_origOrientations ? sg_origOrientations(self, _cmd, application, window) : UIInterfaceOrientationMaskPortrait;
}

// The delegate's own answer stays for every window but the landscape one; one that has none answers
// portrait, which is what the Info.plist said.
static void answerForOrientations(void) {
    static BOOL done;
    id delegate = UIApplication.sharedApplication.delegate;
    if (done || !delegate) return;
    done = YES;
    SEL selector = @selector(application:supportedInterfaceOrientationsForWindow:);
    Method method = class_getInstanceMethod([delegate class], selector);
    if (method) sg_origOrientations = (void *)method_setImplementation(method, (IMP)orientationsFor);
    else class_addMethod([delegate class], selector, (IMP)orientationsFor, "Q@:@@");
    SGLog(@"redesign player: landscape lyrics answer for %@ (%@)", NSStringFromClass([delegate class]), method ? @"its own answer kept" : @"portrait otherwise");
}

// A landscape window still clear when no turn is coming to fade it in.
static void reveal(UIWindow *window) {
    if (window && window == sg_window && window.alpha < 1) SGRAnimate(SGRMotionFade, ^{ window.alpha = 1; }, nil);
}

static void requestOrientations(UIWindowScene *scene, UIInterfaceOrientationMask mask) {
    __weak UIWindow *window = sg_window;
    if (@available(iOS 16.0, *)) {
        UIWindowSceneGeometryPreferencesIOS *preferences = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [scene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError *error) {
            SGLog(@"redesign player: the scene did not turn: %@", error.localizedDescription);
            dispatch_async(dispatch_get_main_queue(), ^{ reveal(window); });
        }];
    }
}

void SGRPlayerLandscapeLinesChanged(void) {
    id screen = sg_window.rootViewController;
    if ([screen isKindOfClass:SGRLandscapeLyricsController.class]) [screen updateBare:YES];
}

void SGRPlayerShowLandscape(BOOL show) {
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    if (show && !sg_window) {
        answerForOrientations();
        sg_window = [[UIWindow alloc] initWithWindowScene:scene];
        sg_window.windowLevel = UIWindowLevelNormal + 1;
        // The window is the mod's own, so what it presents (Sing's alerts, a line's meanings) is dark too.
        sg_window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        sg_window.alpha = 0;
        sg_window.rootViewController = [SGRLandscapeLyricsController new];
        [sg_window makeKeyAndVisible];
        requestOrientations(scene, UIInterfaceOrientationMaskLandscape);
        if (UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)) reveal(sg_window);
        SGLog(@"redesign player: the lyrics turn sideways");
    } else if (!show && sg_window) {
        UIWindow *window = sg_window;
        sg_window = nil;
        window.userInteractionEnabled = NO;
        // A sheet up over the lines (a line's meanings) goes with them, or it would be left on a hidden window.
        [window.rootViewController dismissViewControllerAnimated:NO completion:nil];
        if (@available(iOS 16.0, *)) [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        requestOrientations(scene, UIInterfaceOrientationMaskPortrait);
        // Faded out as the scene turns back; the player is key again once it is gone, unless the lines came
        // back meanwhile.
        SGRAnimate(SGRMotionFade, ^{ window.alpha = 0; }, ^(BOOL finished) {
            window.hidden = YES;
            if (sg_window) return;
            for (UIWindow *other in scene.windows) {
                if (other != window && !other.hidden && other.windowLevel == UIWindowLevelNormal) {
                    [other makeKeyWindow];
                    break;
                }
            }
        });
        SGLog(@"redesign player: the lyrics turn back");
    }
}

static void orientationChanged(void) {
    UIDeviceOrientation orientation = UIDevice.currentDevice.orientation;
    if (UIDeviceOrientationIsLandscape(orientation)) {
        if (!sg_shut && SGEnabled(SGRKeyLyricsLandscape) && SGRPlayerLyricsOpen()) SGRPlayerShowLandscape(YES);
    } else if (orientation == UIDeviceOrientationPortrait) {
        sg_shut = NO;
        SGRPlayerShowLandscape(NO);
    }
}

%ctor {
    if (!SGRedesignedUI()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
        [NSNotificationCenter.defaultCenter addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) { orientationChanged(); }];
    });
}
