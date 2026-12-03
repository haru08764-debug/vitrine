// The warp: Fluid's cover drawn by a Metal shader the way Spicy Lyrics' background (Kawarp) draws it. The blurred
// cover is bent by two octaves of simplex noise that drift with time, strongest in the middle and nothing at the
// edges, then given a soft vignette and a little dither. The noise and the constants are Kawarp's
// (warp 1, vignette 0.3, dither 0.008, time * 0.05).
//
// It draws into a CAMetalLayer a fraction of the screen's size, 30 frames a second at most, and only while it is
// told to move; held, it keeps the last frame. If Metal or the shader is not there, `make` is nil and the owner
// keeps drawing without it.
//
// Threading: main thread only.
#import <UIKit/UIKit.h>

@interface SGRWarpRenderer : NSObject
// nil without Metal or if the shader does not compile.
+ (instancetype)make;
@property (nonatomic, readonly) CALayer *layer;
// A picture has been drawn, so the owner can stop showing what this replaces.
@property (nonatomic, readonly) BOOL ready;
@property (nonatomic, copy) void (^onReady)(void);
// The part of the layer on screen, in the layer's coordinates; empty is all of it.
@property (nonatomic) CGRect visibleRect;
// How far the noise bends the picture, 0 to 1, and how fast it moves, 1 being Kawarp's pace.
@property (nonatomic) CGFloat intensity, rate;
// Moving, or held where it is.
@property (nonatomic) BOOL moving;
// The blurred cover; the old one dissolves into it when `animated`.
- (void)setImage:(UIImage *)image animated:(BOOL)animated;
- (void)layoutForBounds:(CGRect)bounds;
@end
