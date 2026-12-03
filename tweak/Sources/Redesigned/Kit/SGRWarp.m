#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import "Core/SGCore.h"
#import "SGRWarp.h"

static NSString *const kSource = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct U { float2 size; float2 vis0; float2 vis; float time; float aspect; float warp; float dither; float blend; float pad; };\n"
"struct VOut { float4 pos [[position]]; };\n"
"vertex VOut vmain(uint vid [[vertex_id]]) {\n"
"  float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));\n"
"  VOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;\n"
"}\n"
"float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }\n"
"float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }\n"
"float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }\n"
"float snoise(float2 v) {\n"
"  const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);\n"
"  float2 i = floor(v + dot(v, C.yy));\n"
"  float2 x0 = v - i + dot(i, C.xx);\n"
"  float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);\n"
"  float4 x12 = x0.xyxy + C.xxzz;\n"
"  x12.xy -= i1;\n"
"  i = mod289(i);\n"
"  float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));\n"
"  float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);\n"
"  m = m * m; m = m * m;\n"
"  float3 x = 2.0 * fract(p * C.www) - 1.0;\n"
"  float3 h = abs(x) - 0.5;\n"
"  float3 ox = floor(x + 0.5);\n"
"  float3 a0 = x - ox;\n"
"  m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);\n"
"  float3 g;\n"
"  g.x = a0.x * x0.x + h.x * x0.y;\n"
"  g.yz = a0.yz * float2(x12.x, x12.z) + h.yz * float2(x12.y, x12.w);\n"
"  return 130.0 * dot(m, g);\n"
"}\n"
"float hash3(float3 p) {\n"
"  p = fract(p * 0.1031);\n"
"  p += dot(p, p.zyx + 31.32);\n"
"  return fract((p.x + p.y) * p.z);\n"
"}\n"
"fragment float4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], texture2d<float> old [[texture(1)]], constant U &u [[buffer(0)]]) {\n"
"  constexpr sampler s(filter::linear, address::clamp_to_edge);\n"
"  float2 uv = (in.pos.xy / u.size - u.vis0) / u.vis;\n"
"  float t = u.time * 0.05;\n"
"  float2 c = uv - 0.5;\n"
"  float centerWeight = 1.0 - smoothstep(0.0, 0.7, length(c));\n"
"  float n1 = snoise(uv * 0.35 + float2(t, t * 0.7));\n"
"  float n2 = snoise(uv * 0.35 + float2(-t * 0.8, t * 0.5) + float2(50.0, 50.0));\n"
"  float n3 = snoise(uv * 0.9 + float2(t * 1.2, -t) + float2(100.0, 0.0));\n"
"  float n4 = snoise(uv * 0.9 + float2(-t, t * 1.1) + float2(0.0, 100.0));\n"
"  float2 warp = float2(n1 * 0.65 + n3 * 0.35, n2 * 0.65 + n4 * 0.35) * centerWeight;\n"
"  float2 w = clamp(uv + warp * u.warp, 0.0, 1.0);\n"
"  float2 tc = u.aspect < 1.0 ? float2(0.5 + (w.x - 0.5) * u.aspect, w.y) : float2(w.x, 0.5 + (w.y - 0.5) / u.aspect);\n"
"  float3 color = mix(old.sample(s, tc).rgb, tex.sample(s, tc).rgb, u.blend);\n"
"  color *= 1.0 - dot(c, c) * 0.3;\n"
"  float noise = hash3(float3(floor(in.pos.xy), floor(u.time * 60.0)));\n"
"  color += (noise - 0.5) * u.dither;\n"
"  return float4(color, 1.0);\n"
"}\n";

typedef struct { float size[2], vis0[2], vis[2]; float time, aspect, warp, dither, blend, pad; } SGRWarpUniforms;

static const CGFloat kDrawableShare = 0.3;   // of the layer's size in points, the picture being soft
static const CFTimeInterval kFrame = 1.0 / 30, kBlendLength = 0.5;

// The display link holds its target, so it is given this, which holds the renderer weakly.
@interface SGRWarpTick : NSObject
@property (nonatomic, weak) SGRWarpRenderer *target;
- (void)tick:(CADisplayLink *)link;
@end

@interface SGRWarpRenderer ()
- (void)step:(CADisplayLink *)link;
@end

@implementation SGRWarpTick
- (void)tick:(CADisplayLink *)link {
    SGRWarpRenderer *target = self.target;
    if (!target) [link invalidate];
    else [target step:link];
}
@end

@implementation SGRWarpRenderer {
    CAMetalLayer *_metal;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLTexture> _texture, _old;
    CADisplayLink *_link;
    CFTimeInterval _lastTick, _lastDraw, _blendStart;
    double _time;
    BOOL _blending, _drawn;
    CGSize _boundsSize;
}

+ (instancetype)make {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return nil;
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
    if (!library) { SGLog(@"warp: the shader did not compile: %@", error.localizedDescription); return nil; }
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"vmain"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"fmain"];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (!pipeline) { SGLog(@"warp: no pipeline: %@", error.localizedDescription); return nil; }
    SGRWarpRenderer *renderer = [SGRWarpRenderer new];
    renderer->_device = device;
    renderer->_queue = [device newCommandQueue];
    renderer->_pipeline = pipeline;
    if (!renderer->_queue) return nil;
    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.device = device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = YES;
    layer.opaque = YES;
    layer.magnificationFilter = kCAFilterLinear;
    renderer->_metal = layer;
    renderer->_intensity = 1;
    renderer->_rate = 1;
    return renderer;
}

- (CALayer *)layer { return _metal; }
- (BOOL)ready { return _drawn; }
- (BOOL)moving { return _moving; }

@synthesize moving = _moving;

- (void)dealloc { [_link invalidate]; }

- (void)layoutForBounds:(CGRect)bounds {
    _metal.frame = bounds;
    _boundsSize = bounds.size;
    if (bounds.size.width < 1 || bounds.size.height < 1) return;
    CGSize size = CGSizeMake(MAX(16, round(bounds.size.width * kDrawableShare)), MAX(16, round(bounds.size.height * kDrawableShare)));
    if (!CGSizeEqualToSize(size, _metal.drawableSize)) {
        _metal.drawableSize = size;
        [self draw];
    }
}

- (void)setVisibleRect:(CGRect)rect {
    _visibleRect = rect;
    [self draw];
}

- (id<MTLTexture>)textureFor:(UIImage *)image {
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg);
    if (!w || !h) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!bitmap) return nil;
    CGContextDrawImage(bitmap, CGRectMake(0, 0, w, h), cg);
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
    id<MTLTexture> texture = [_device newTextureWithDescriptor:descriptor];
    [texture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:CGBitmapContextGetData(bitmap) bytesPerRow:w * 4];
    CGContextRelease(bitmap);
    return texture;
}

- (void)setImage:(UIImage *)image animated:(BOOL)animated {
    id<MTLTexture> texture = [self textureFor:image];
    if (!texture) return;
    _old = animated && _texture ? _texture : texture;
    _texture = texture;
    _blending = animated && _old != texture;
    _blendStart = CACurrentMediaTime();
    [self draw];
    [self updateLink];
}

- (void)setMoving:(BOOL)moving {
    if (moving == _moving) return;
    _moving = moving;
    [self updateLink];
}

- (void)updateLink {
    BOOL wanted = _moving || _blending;
    if (wanted && !_link) {
        SGRWarpTick *tick = [SGRWarpTick new];
        tick.target = self;
        _link = [CADisplayLink displayLinkWithTarget:tick selector:@selector(tick:)];
        // Asked for 30 and allowed more, so it can fall in with the player's own 120 Hz animations rather than hold them down.
        _link.preferredFrameRateRange = CAFrameRateRangeMake(15, 120, 30);
        _lastTick = CACurrentMediaTime();
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } else if (!wanted && _link) {
        [_link invalidate];
        _link = nil;
    }
}

- (void)step:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _lastDraw < kFrame - 0.004) return;
    CFTimeInterval dt = MIN(0.1, now - _lastTick);
    _lastTick = now;
    if (_moving) _time += dt * _rate;
    if (_blending && now - _blendStart >= kBlendLength) { _blending = NO; _old = _texture; [self updateLink]; }
    [self draw];
}

- (void)draw {
    if (!_texture || !_pipeline || _metal.drawableSize.width < 1 || _boundsSize.width < 1) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    _lastDraw = CACurrentMediaTime();
    CGRect bounds = CGRectMake(0, 0, _boundsSize.width, _boundsSize.height);
    CGRect vis = CGRectIsEmpty(_visibleRect) ? bounds : _visibleRect;
    SGRWarpUniforms u = {
        .size = {(float)_metal.drawableSize.width, (float)_metal.drawableSize.height},
        .vis0 = {(float)(vis.origin.x / bounds.size.width), (float)(vis.origin.y / bounds.size.height)},
        .vis = {(float)(vis.size.width / bounds.size.width), (float)(vis.size.height / bounds.size.height)},
        .time = (float)_time,
        .aspect = (float)(vis.size.width / MAX(1, vis.size.height)),
        .warp = (float)_intensity,
        .dither = 0.008f,
        .blend = _blending ? (float)MIN(1, (CACurrentMediaTime() - _blendStart) / kBlendLength) : 1,
    };
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    if (!drawable) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [_queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:_pipeline];
    [encoder setFragmentTexture:_texture atIndex:0];
    [encoder setFragmentTexture:(_old ?: _texture) atIndex:1];
    [encoder setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [buffer presentDrawable:drawable];
    [buffer commit];
    if (!_drawn) {
        _drawn = YES;
        if (self.onReady) self.onReady();
    }
}

@end
