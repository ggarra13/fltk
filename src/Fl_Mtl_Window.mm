//
// Fl_Mtl_Window implementation (macOS, Metal) for the Fast Light Tool Kit (FLTK).
//
// Objective-C++ with MANUAL reference counting: compile WITHOUT -fobjc-arc
// (this is how the other FLTK Cocoa sources are built).  Link against the
// Metal, QuartzCore and Cocoa frameworks.
//
// Ownership conventions used below
//   * Objects from new*/alloc/copy*/Create* are owned (+1): we release them.
//   * Everything else (commandBuffer, nextDrawable, [CAMetalLayer layer],
//     renderPassDescriptor, NSString/NSArray convenience constructors, ...)
//     is autoreleased: anything we keep in a member is retained on assignment
//     (FL_RETAIN_ASSIGN) and released in release_objects().
//   * Entry points that can run without an enclosing run-loop pool (headless
//     CLI use has no NSApplication) open their own @autoreleasepool.
//
#include <config.h>

#if defined(__APPLE__)

#include <FL/Fl.H>
#include <FL/Fl_Mtl_Window.H>
#include <FL/platform.H>

#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dispatch/dispatch.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

#if __has_feature(objc_arc)
#  error "Fl_Mtl_Window.mm uses manual retain/release: compile it WITHOUT -fobjc-arc"
#endif
// dispatch_semaphore_t must be an Objective-C object (the default since 10.8)
// so that blocks retain it and [sem release] is valid.
#if !OS_OBJECT_USE_OBJC
#  error "Fl_Mtl_Window.mm requires OS_OBJECT_USE_OBJC=1 (the default)"
#endif

// ---- manual reference counting helpers ------------------------------------
// Store an autoreleased (or borrowed) object: retain the new one, release the old.
#define FL_RETAIN_ASSIGN(slot, val) \
  do { id _fl_n = (val); [_fl_n retain]; [slot release]; slot = _fl_n; } while (0)
// Store an object we already own (+1): release the old one, take ownership.
#define FL_TAKE(slot, val) \
  do { id _fl_n = (val); [slot release]; slot = _fl_n; } while (0)
// Release and clear.
#define FL_RELEASE(slot) \
  do { [slot release]; slot = nil; } while (0)

// ---------------------------------------------------------------------------
// Host view used when an Fl_Mtl_Window is a CHILD of another FLTK window: it
// carries the CAMetalLayer, sits over the child's rectangle inside the
// top-level window's content view, and is transparent to mouse events so that
// FLTK's own views keep receiving them (and dispatch them to the child).
// ---------------------------------------------------------------------------
@interface Fl_Mtl_HostView : NSView
@end
@implementation Fl_Mtl_HostView
- (NSView*)hitTest:(NSPoint)aPoint { return nil; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)isOpaque { return YES; }
@end

// Top-level window containing w, and w's position inside it in FLTK units.
// (FLTK coordinates are relative to the enclosing *window*, so walk window()
// links, not group parents.)
static Fl_Window* top_window_of(const Fl_Window* w, int& xo, int& yo)
{
  xo = yo = 0;
  const Fl_Window* cur = w;
  while (cur->window()) { xo += cur->x(); yo += cur->y(); cur = cur->window(); }
  return const_cast<Fl_Window*>(cur);
}

// ---------------------------------------------------------------------------
// Process-wide state (replaces m_instance / m_device / m_allocator / m_queue)
// ---------------------------------------------------------------------------
namespace {

id<MTLDevice>       g_device       = nil;   // owned (+1)
id<MTLCommandQueue> g_queue        = nil;   // owned (+1); thread-safe: no mutex
int                 g_windows      = 0;
int                 g_device_index = -1;

const int64_t kFrameSlotTimeoutNs = 1000000000;   // same 1 s as kFenceTimeout

bool ensure_device()
{
  if (g_device) return true;
  if (g_device_index >= 0) {
    NSArray* all = MTLCopyAllDevices();                  // Copy: owned (+1)
    if ((NSUInteger)g_device_index < [all count])
      g_device = [[all objectAtIndex:(NSUInteger)g_device_index] retain];
    [all release];
  }
  if (!g_device) g_device = MTLCreateSystemDefaultDevice();   // Create: owned (+1)
  if (!g_device) {
    fprintf(stderr, "Fl_Mtl_Window: no Metal device available\n");
    return false;
  }
  g_queue = [g_device newCommandQueue];                  // new: owned (+1)
  g_queue.label = @"FLTK";
  return g_queue != nil;
}

// ---------------------------------------------------------------------------
// Format selection.  Same idea and same scores as score_pair() in
// Fl_Vk_Window_Driver_format.cxx, minus what Metal cannot do:
//  - CAMetalLayer has no RGBA16Unorm, so the "16-bit UNORM" tier is gone.
//  - Metal cannot enumerate formats, so the candidate list is built here.
// ---------------------------------------------------------------------------
struct Candidate { MTLPixelFormat pf; Fl_Mtl_Color_Space cs; };

bool is10 (MTLPixelFormat f) { return f == MTLPixelFormatBGR10A2Unorm || f == MTLPixelFormatRGB10A2Unorm; }
bool is8  (MTLPixelFormat f) { return f == MTLPixelFormatBGRA8Unorm   || f == MTLPixelFormatRGBA8Unorm; }
bool is16f(MTLPixelFormat f) { return f == MTLPixelFormatRGBA16Float; }

int score_pair(const Candidate& c, const Fl_Mtl_Display_Caps& caps)
{
  const bool f10 = is10(c.pf), f8 = is8(c.pf), f16 = is16f(c.pf);
  int cs = 0;
  switch (c.cs) {
  case Fl_Mtl_Color_Space::HDR10:
    if (!caps.hdr || !(f10 || f16)) return -1;
    cs = 4000; break;
  case Fl_Mtl_Color_Space::HLG:
    if (!caps.hdr || !(f10 || f16)) return -1;
    cs = 3000; break;
  case Fl_Mtl_Color_Space::ScRGB:
    if (!caps.hdr || !f16) return -1;     // needs values < 0 and > 1
    cs = 1500; break;
  case Fl_Mtl_Color_Space::DisplayP3:
    cs = caps.wide_gamut ? 2000 : 0; break;
  case Fl_Mtl_Color_Space::SRGB:
    cs = 500; break;
  }
  const int f = f10 ? 1500 : (f8 ? 500 : 0);   // float16 gets no bonus (as before)
  return cs + f;
}

Fl_Mtl_Display_Caps caps_for_profile(Fl_Mtl_Output_Profile p)
{
  Fl_Mtl_Display_Caps c;
  switch (p) {
  case Fl_Mtl_Output_Profile::HDR10:
  case Fl_Mtl_Output_Profile::ScRGB:      c.hdr = true; c.wide_gamut = true; break;
  case Fl_Mtl_Output_Profile::WideGamut:  c.wide_gamut = true; break;
  case Fl_Mtl_Output_Profile::SDR:        break;
  }
  return c;
}

Fl_Mtl_Display_Caps caps_for_window(NSWindow* win)
{
  Fl_Mtl_Display_Caps c;
  NSScreen* s = [win screen];
  if (!s) s = [NSScreen mainScreen];
  if (!s) return c;
  // Use the *potential* headroom: the "current" value stays at 1.0 until some
  // EDR content is already on screen, which would make HDR undetectable.
  CGFloat headroom = [s maximumExtendedDynamicRangeColorComponentValue];
  if (@available(macOS 10.15, *))
    headroom = [s maximumPotentialExtendedDynamicRangeColorComponentValue];
  c.hdr = headroom > 1.0;
  CGColorSpaceRef scs = [[s colorSpace] CGColorSpace];   // borrowed: do not release
  c.wide_gamut = scs && CGColorSpaceIsWideGamutRGB(scs);
  return c;
}

std::vector<Candidate> interactive_candidates()
{
  std::vector<Candidate> v;
  v.push_back({MTLPixelFormatRGBA16Float, Fl_Mtl_Color_Space::ScRGB});
  if (@available(macOS 11.0, *)) {
    v.push_back({MTLPixelFormatBGR10A2Unorm, Fl_Mtl_Color_Space::HDR10});
    v.push_back({MTLPixelFormatBGR10A2Unorm, Fl_Mtl_Color_Space::HLG});
  }
  v.push_back({MTLPixelFormatBGR10A2Unorm, Fl_Mtl_Color_Space::DisplayP3});
  v.push_back({MTLPixelFormatBGRA8Unorm,   Fl_Mtl_Color_Space::DisplayP3});
  v.push_back({MTLPixelFormatBGR10A2Unorm, Fl_Mtl_Color_Space::SRGB});
  v.push_back({MTLPixelFormatBGRA8Unorm,   Fl_Mtl_Color_Space::SRGB});
  return v;
}

std::vector<Candidate> headless_candidates(Fl_Mtl_Output_Profile p)
{
  // Vulkan's A2B10G10R10 is Metal's RGB10A2.  Every Mac GPU can render to
  // these formats, so no per-format capability probe is needed.
  std::vector<Candidate> v;
  switch (p) {
  case Fl_Mtl_Output_Profile::HDR10:
    v.push_back({MTLPixelFormatRGB10A2Unorm, Fl_Mtl_Color_Space::HDR10});
    v.push_back({MTLPixelFormatRGBA16Float,  Fl_Mtl_Color_Space::HDR10});
    break;
  case Fl_Mtl_Output_Profile::ScRGB:
    v.push_back({MTLPixelFormatRGBA16Float,  Fl_Mtl_Color_Space::ScRGB});
    break;
  case Fl_Mtl_Output_Profile::WideGamut:
    v.push_back({MTLPixelFormatRGB10A2Unorm, Fl_Mtl_Color_Space::DisplayP3});
    v.push_back({MTLPixelFormatRGBA8Unorm,   Fl_Mtl_Color_Space::DisplayP3});
    break;
  case Fl_Mtl_Output_Profile::SDR:
    break;
  }
  v.push_back({MTLPixelFormatRGBA8Unorm, Fl_Mtl_Color_Space::SRGB});
  v.push_back({MTLPixelFormatBGRA8Unorm, Fl_Mtl_Color_Space::SRGB});
  return v;
}

const char* pf_name(MTLPixelFormat f)
{
  switch (f) {
  case MTLPixelFormatBGRA8Unorm:   return "BGRA8Unorm";
  case MTLPixelFormatRGBA8Unorm:   return "RGBA8Unorm";
  case MTLPixelFormatBGR10A2Unorm: return "BGR10A2Unorm";
  case MTLPixelFormatRGB10A2Unorm: return "RGB10A2Unorm";
  case MTLPixelFormatRGBA16Float:  return "RGBA16Float";
  case MTLPixelFormatDepth32Float: return "Depth32Float";
  case MTLPixelFormatDepth32Float_Stencil8: return "Depth32Float_Stencil8";
  case MTLPixelFormatStencil8:     return "Stencil8";
  case MTLPixelFormatInvalid:      return "none";
  default:                         return "?";
  }
}

// Returns an owned (+1) CGColorSpace (Create rule); the caller must
// CGColorSpaceRelease() it.  HDR10/HLG candidates are only generated on
// macOS 11+, so the @available guards here can't be bypassed.
CGColorSpaceRef create_cgcolorspace(Fl_Mtl_Color_Space c)
{
  CFStringRef n = kCGColorSpaceSRGB;
  switch (c) {
  case Fl_Mtl_Color_Space::DisplayP3: n = kCGColorSpaceDisplayP3; break;
  case Fl_Mtl_Color_Space::ScRGB:     n = kCGColorSpaceExtendedLinearSRGB; break;
  case Fl_Mtl_Color_Space::HDR10:
    if (@available(macOS 11.0, *)) n = kCGColorSpaceITUR_2100_PQ;
    break;
  case Fl_Mtl_Color_Space::HLG:
    if (@available(macOS 11.0, *)) n = kCGColorSpaceITUR_2100_HLG;
    break;
  case Fl_Mtl_Color_Space::SRGB: break;
  }
  return CGColorSpaceCreateWithName(n);
}

// "new" in the name is deliberate: the returned texture is OWNED (+1).
id<MTLTexture> new_target_texture(MTLPixelFormat f, uint32_t W, uint32_t H,
                                  MTLTextureUsage usage)
{
  MTLTextureDescriptor* td =    // autoreleased
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:W height:H mipmapped:NO];
  td.usage       = usage;
  td.storageMode = MTLStorageModePrivate;
  return [g_device newTextureWithDescriptor:td];
}

} // anonymous namespace

// ---------------------------------------------------------------------------
// Per-window state.  Replaces Fl_Vk_Window's m_swapchain / m_buffers /
// m_frames / m_depth / m_surface and Fl_Vk_Window_Driver's swapchain key.
//
// Every object member below is OWNED by this struct (retained) and released
// in release_objects().
// ---------------------------------------------------------------------------
struct Fl_Mtl_Impl {
  Fl_Mtl_Window* w = nullptr;

  // configuration
  int  mode = FL_RGB | FL_DEPTH | FL_DOUBLE;
  bool headless = false, high_res = true, debug_sync = false;
  int  swap_interval = 1;
  double clear_rgba[4] = {0, 0, 0, 0};
  double clear_depth = 1.0;
  uint32_t clear_stencil = 0;
  bool have_hdr_meta = false;
  float hdr_min = 0.f, hdr_max = 1000.f, hdr_scale = 100.f;

  // selected format
  MTLPixelFormat pf  = MTLPixelFormatBGRA8Unorm;
  MTLPixelFormat dpf = MTLPixelFormatInvalid;
  Fl_Mtl_Color_Space cs = Fl_Mtl_Color_Space::SRGB;
  Fl_Mtl_Display_Caps caps;

  // Metal objects (owned)
  CAMetalLayer*  layer = nil;
  NSArray*       observers = nil;
  NSView*        overlay = nil;       // host view when this is a child window (owned)
  id<MTLTexture> offscreen = nil, depth = nil, target = nil;
  id<CAMetalDrawable> drawable = nil;
  id<MTLCommandBuffer> cmd = nil;
  id<MTLRenderCommandEncoder> enc = nil;
  dispatch_semaphore_t sem = nil;     // frames in flight (replaces fences)

  // state
  uint32_t pw = 0, ph = 0;
  bool ready = false, prepared = false, needs_rebuild = false;
  bool frame_open = false, rendered = false;

  Fl_Mtl_Impl() {}
  ~Fl_Mtl_Impl() { release_objects(); }
  Fl_Mtl_Impl(const Fl_Mtl_Impl&) = delete;              // would double-release
  Fl_Mtl_Impl& operator=(const Fl_Mtl_Impl&) = delete;

  void release_objects()
  {
    FL_RELEASE(enc);
    FL_RELEASE(cmd);
    FL_RELEASE(drawable);
    FL_RELEASE(target);
    FL_RELEASE(offscreen);
    FL_RELEASE(depth);
    FL_RELEASE(layer);
    FL_RELEASE(observers);
    [overlay removeFromSuperview];   // no-op if nil / not attached
    FL_RELEASE(overlay);
    FL_RELEASE(sem);
  }

  // ---- helpers ----
  int lg() const { return w->log_level(); }
  // The TOP-LEVEL NSWindow, also for a child Fl_Mtl_Window.
  NSWindow* nswindow() const
  {
    if (headless) return nil;
    int xo, yo;
    return (NSWindow*)fl_xid(top_window_of(w, xo, yo));
  }
  NSView* host_view() const { return overlay ? overlay : [nswindow() contentView]; }
  void update_overlay_frame();

  void sync_ctx();
  void select_format();
  bool compute_size(NSWindow* win, uint32_t& outW, uint32_t& outH) const;
  void apply_edr();
  void apply_layer(NSWindow* win, uint32_t W, uint32_t H);
  bool create_layer();
  bool make_offscreen(uint32_t W, uint32_t H);
  void make_depth(uint32_t W, uint32_t H);
  bool init();
  bool rebuild();
  void teardown();
  void wait_idle();
  void abort_frame();
  bool begin_frame();
  void begin_pass(bool clear);
  void end_pass();
  void commit_frame();
  std::vector<uint8_t> read_pixels(int x, int y, int rw, int rh, size_t* bpr_out);
};

// Publishes the selected format and device info into Fl_Mtl_Window::ctx.
void Fl_Mtl_Impl::sync_ctx()
{
  @autoreleasepool {
    Fl_Mtl_Context& c = w->ctx;
    c.m_device = g_device;          // unretained: g_device outlives every window
    c.m_queue  = g_queue;
    c.pixel_format       = (unsigned long)pf;
    c.depth_pixel_format = (unsigned long)dpf;
    c.color_space        = cs;
    c.caps               = caps;
    if (g_device) {
      const char* nm = [[g_device name] UTF8String];
      c.gpu_name       = nm ? nm : "";
      c.low_power      = [g_device isLowPower];
      c.removable      = [g_device isRemovable];
      c.recommended_max_working_set = [g_device recommendedMaxWorkingSetSize];
      if (@available(macOS 10.15, *)) {
        c.unified_memory = [g_device hasUnifiedMemory];
        c.apple_gpu      = [g_device supportsFamily:MTLGPUFamilyApple1];
      }
    }
  }
}

void Fl_Mtl_Impl::select_format()
{
  @autoreleasepool {
    std::vector<Candidate> cands;
    if (headless) {
      const Fl_Mtl_Output_Profile prof = w->headless_output_profile();
      caps  = caps_for_profile(prof);
      cands = headless_candidates(prof);
    } else {
      caps  = w->display_caps();
      cands = interactive_candidates();
    }

    Candidate sel = { MTLPixelFormatBGRA8Unorm, Fl_Mtl_Color_Space::SRGB };
    int best = -1;
    for (size_t i = 0; i < cands.size(); ++i) {
      const int s = score_pair(cands[i], caps);
      if (lg() > 1)
        printf("[%zu] format = %s color space = %s score = %d\n", i,
               pf_name(cands[i].pf), fl_mtl_color_space_name(cands[i].cs), s);
      if (s > best) { best = s; sel = cands[i]; }
    }
    pf = sel.pf;
    cs = sel.cs;
    if (lg() > 2)
      printf("\tSelected %s format = %s\n\tSelected color space = %s\n"
             "\tdisplay caps: hdr=%d wide_gamut=%d\n",
             headless ? "offscreen" : "window", pf_name(pf),
             fl_mtl_color_space_name(cs), caps.hdr, caps.wide_gamut);
    sync_ctx();
  }
}

bool Fl_Mtl_Impl::compute_size(NSWindow* win, uint32_t& outW, uint32_t& outH) const
{
  if (headless) {
    outW = (uint32_t)std::max(0, w->w());
    outH = (uint32_t)std::max(0, w->h());
  } else {
    if (!win) return false;
    NSView* view = host_view();
    const CGFloat scale = high_res ? [win backingScaleFactor] : 1.0;
    outW = (uint32_t)std::lround([view bounds].size.width  * scale);
    outH = (uint32_t)std::lround([view bounds].size.height * scale);
  }
  return outW > 0 && outH > 0;
}

void Fl_Mtl_Impl::apply_edr()
{
  if (!layer) return;
  if (@available(macOS 11.0, *)) {
    // The layer retains the metadata object (autoreleased here).
    if (cs == Fl_Mtl_Color_Space::HDR10 && have_hdr_meta)
      layer.EDRMetadata = [CAEDRMetadata HDR10MetadataWithMinLuminance:hdr_min
                                                          maxLuminance:hdr_max
                                                    opticalOutputScale:hdr_scale];
    else if (cs == Fl_Mtl_Color_Space::HLG)
      layer.EDRMetadata = [CAEDRMetadata HLGMetadata];
    else
      layer.EDRMetadata = nil;
  }
}

// Sets everything on the layer that the Vulkan code expressed through
// VkSwapchainCreateInfoKHR.  Changing a CAMetalLayer property is the whole
// "recreate swapchain" step.
void Fl_Mtl_Impl::apply_layer(NSWindow* win, uint32_t W, uint32_t H)
{
  NSView* view = host_view();
  const CGFloat scale = high_res ? [win backingScaleFactor] : 1.0;

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  // Do NOT set layer.frame here.  For a layer-hosted view AppKit manages the
  // root layer's geometry, and a frame is expressed in the SUPERVIEW's
  // coordinates (view.frame, not view.bounds): assigning bounds moved a child
  // window's layer to the parent's bottom-left corner.
  layer.contentsScale = scale;
  layer.drawableSize  = CGSizeMake(W, H);
  layer.pixelFormat   = pf;
  CGColorSpaceRef csref = create_cgcolorspace(cs);   // owned (+1)
  layer.colorspace    = csref;                        // the layer retains its own reference
  CGColorSpaceRelease(csref);
  layer.wantsExtendedDynamicRangeContent =
      (cs == Fl_Mtl_Color_Space::ScRGB || cs == Fl_Mtl_Color_Space::HDR10 ||
       cs == Fl_Mtl_Color_Space::HLG);
  layer.opaque          = YES;
  layer.framebufferOnly = NO;     // the Vulkan swapchain had TRANSFER_SRC/DST usage
  if (@available(macOS 10.13.2, *)) {
    layer.displaySyncEnabled   = (swap_interval != 0);
    layer.maximumDrawableCount = 3;
  }
  apply_edr();
  [CATransaction commit];

  pw = W; ph = H;
}

// Places the host view of a child window over the child's rectangle.
void Fl_Mtl_Impl::update_overlay_frame()
{
  if (!overlay) return;
  NSView* pv = [overlay superview];
  if (!pv) return;
  int xo, yo;
  top_window_of(w, xo, yo);
  NSRect f;
  f.size = NSMakeSize(w->w(), w->h());
  f.origin.x = xo;
  f.origin.y = [pv isFlipped] ? yo : [pv bounds].size.height - yo - w->h();
  if (!NSEqualRects([overlay frame], f)) {
    [overlay setFrame:f];
    if (debug_sync)
      fprintf(stderr, "%s host view frame = (%g, %g, %g, %g) in parent %s, parent height %g\n",
              w->label() ? w->label() : "(unlabeled)", f.origin.x, f.origin.y,
              f.size.width, f.size.height, [pv isFlipped] ? "flipped" : "non-flipped",
              [pv bounds].size.height);
  }
}

bool Fl_Mtl_Impl::create_layer()
{
  NSWindow* win = nswindow();            // top-level NSWindow
  if (!win) return false;

  // Where the layer lives.  Top-level window: its content view.  Child of
  // another FLTK window: a dedicated host view over the child's rectangle.
  NSView* view = nil;
  if (w->window()) {
    NSView* parentView = [win contentView];
    NSView* v = [[Fl_Mtl_HostView alloc] initWithFrame:NSZeroRect];   // owned (+1)
    [parentView addSubview:v positioned:NSWindowAbove relativeTo:nil];
    FL_TAKE(overlay, v);                  // the superview holds its own reference
    // FLTK measures from the top-left.  In a non-flipped parent keep the
    // distance to the TOP constant when the parent window is resized.
    [overlay setAutoresizingMask:[parentView isFlipped] ? NSViewNotSizable
                                                        : NSViewMinYMargin];
    update_overlay_frame();
    view = overlay;
  } else {
    view = [win contentView];
  }

  // Layer-hosting view: set the layer first, then wantsLayer (same order as
  // the old create_surface()).  The view retains the layer; we retain our own
  // reference too.
  CAMetalLayer* l = [CAMetalLayer layer];            // autoreleased
  l.device = g_device;
  [view setLayer:l];
  [view setWantsLayer:YES];
  FL_RETAIN_ASSIGN(layer, l);

  // Replaces the manual reselect_surface_format() call sites.  The block
  // captures only a C++ pointer, so there is nothing for it to retain; it is
  // copied to the heap by addObserverForName:.  Observers are removed in
  // teardown(), before this window can go away.
  Fl_Mtl_Window* self = w;
  void (^handler)(NSNotification*) = ^(NSNotification*) { self->reselect_surface_format(); };
  NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
  NSOperationQueue* mq = [NSOperationQueue mainQueue];
  id t1 = [nc addObserverForName:NSWindowDidChangeScreenNotification
                          object:win queue:mq usingBlock:handler];
  id t2 = [nc addObserverForName:NSWindowDidChangeBackingPropertiesNotification
                          object:win queue:mq usingBlock:handler];
  id t3 = [nc addObserverForName:NSApplicationDidChangeScreenParametersNotification
                          object:nil queue:mq usingBlock:handler];
  NSArray* arr = [[NSArray alloc] initWithObjects:t1, t2, t3, nil];   // owned; retains the tokens
  FL_TAKE(observers, arr);
  return true;
}

bool Fl_Mtl_Impl::make_offscreen(uint32_t W, uint32_t H)
{
  FL_TAKE(offscreen, new_target_texture(pf, W, H,
                         MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead));
  if (!offscreen) { fprintf(stderr, "Fl_Mtl_Window: offscreen texture creation failed\n"); return false; }
  offscreen.label = @"Fl_Mtl_Window offscreen";
  pw = W; ph = H;
  return true;
}

// D24_UNORM_S8_UINT (used by the Vulkan code) does not exist on Apple-silicon
// GPUs, so depth+stencil uses Depth32Float_Stencil8 everywhere.
void Fl_Mtl_Impl::make_depth(uint32_t W, uint32_t H)
{
  FL_RELEASE(depth);
  const bool has_depth = mode & FL_DEPTH, has_stencil = mode & FL_STENCIL;
  if (!has_depth && !has_stencil) { dpf = MTLPixelFormatInvalid; sync_ctx(); return; }
  dpf = has_stencil ? (has_depth ? MTLPixelFormatDepth32Float_Stencil8
                                 : MTLPixelFormatStencil8)
                    : MTLPixelFormatDepth32Float;
  FL_TAKE(depth, new_target_texture(dpf, W, H, MTLTextureUsageRenderTarget));
  if (depth) depth.label = @"Fl_Mtl_Window depth/stencil";
  else fprintf(stderr, "Fl_Mtl_Window: depth texture creation failed\n");
  sync_ctx();
}

bool Fl_Mtl_Impl::init()
{
  @autoreleasepool {
    if (!ensure_device()) return false;
    sync_ctx();

    if (!headless && !create_layer()) return false;
    select_format();

    NSWindow* win = nswindow();
    uint32_t W, H;
    if (!compute_size(win, W, H)) { teardown(); return false; }

    if (headless) { if (!make_offscreen(W, H)) return false; }
    else          { apply_layer(win, W, H); }
    make_depth(W, H);

    FL_TAKE(sem, dispatch_semaphore_create(std::max(1, w->get_max_frames_in_flight())));
    ready = true;
    needs_rebuild = false;
    prepared = true;
    w->prepare();
    return true;
  }
}

// Replaces recreate_swapchain().  No wait_device() is needed: Metal command
// buffers retain the resources they use, so old textures live until the GPU
// is done with them.
bool Fl_Mtl_Impl::rebuild()
{
  @autoreleasepool {
    if (!ready) return false;
    NSWindow* win = nswindow();
    uint32_t W, H;
    if (!compute_size(win, W, H)) { needs_rebuild = true; return false; }  // minimised: retry later

    if (prepared) { w->destroy(); prepared = false; }
    if (headless) { if (!make_offscreen(W, H)) { needs_rebuild = true; return false; } }
    else          { apply_layer(win, W, H); }
    make_depth(W, H);
    needs_rebuild = false;
    prepared = true;
    w->prepare();
    return true;
  }
}

void Fl_Mtl_Impl::wait_idle()
{
  if (!g_queue) return;
  @autoreleasepool {
    id<MTLCommandBuffer> cb = [g_queue commandBuffer];   // autoreleased; queue is in-order
    [cb commit];
    [cb waitUntilCompleted];
  }
}

void Fl_Mtl_Impl::abort_frame()
{
  if (enc) { [enc endEncoding]; FL_RELEASE(enc); }   // an un-ended encoder crashes on release
  FL_RELEASE(cmd);
  FL_RELEASE(drawable);
  FL_RELEASE(target);
  if (frame_open) { dispatch_semaphore_signal(sem); frame_open = false; }
  rendered = false;
}

void Fl_Mtl_Impl::teardown()
{
  @autoreleasepool {
    abort_frame();
    if (ready) wait_idle();
    if (prepared) { w->destroy(); prepared = false; }

    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    for (id tok in observers) [nc removeObserver:tok];

    // Completion handlers still in flight hold their own reference to `sem`
    // (the block retained it), so releasing ours here is safe.
    release_objects();
    pw = ph = 0;
    ready = false;
  }
}

bool Fl_Mtl_Impl::begin_frame()
{
  if (!ready || frame_open) return false;
  if (needs_rebuild && !rebuild()) return false;

  // Replaces vkWaitForFences on the per-frame fence.
  if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, kFrameSlotTimeoutNs)) != 0) {
    if (debug_sync || lg()) fprintf(stderr, "Fl_Mtl_Window: timed out waiting for a frame slot\n");
    return false;
  }

  if (headless) {
    FL_RETAIN_ASSIGN(target, offscreen);
  } else {
    // Replaces vkAcquireNextImageKHR.  Blocks up to ~1 s, then returns nil.
    // nextDrawable is autoreleased: retain it for the lifetime of the frame.
    FL_RETAIN_ASSIGN(drawable, [layer nextDrawable]);
    if (!drawable) {
      dispatch_semaphore_signal(sem);
      if (debug_sync || lg()) fprintf(stderr, "Fl_Mtl_Window: nextDrawable timed out\n");
      return false;
    }
    FL_RETAIN_ASSIGN(target, [drawable texture]);
  }

  FL_RETAIN_ASSIGN(cmd, [g_queue commandBuffer]);
  if (!cmd) {
    FL_RELEASE(drawable); FL_RELEASE(target);
    dispatch_semaphore_signal(sem);
    return false;
  }
  cmd.label = [NSString stringWithFormat:@"%s Main Command Buffer",
                                         w->label() ? w->label() : "(unknown)"];
  frame_open = true;
  rendered = false;
  if (debug_sync)
    fprintf(stderr, "%s begin frame %zux%zu\n", w->label() ? w->label() : "(unlabeled)",
            (size_t)[target width], (size_t)[target height]);
  return true;
}

void Fl_Mtl_Impl::end_pass()
{
  if (enc) { [enc endEncoding]; FL_RELEASE(enc); }
}

void Fl_Mtl_Impl::begin_pass(bool clear)
{
  if (!frame_open) return;
  end_pass();

  MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];  // autoreleased
  MTLRenderPassColorAttachmentDescriptor* ca = rp.colorAttachments[0];
  ca.texture     = target;
  ca.loadAction  = clear ? MTLLoadActionClear : MTLLoadActionLoad;
  ca.storeAction = MTLStoreActionStore;
  ca.clearColor  = MTLClearColorMake(clear_rgba[0], clear_rgba[1], clear_rgba[2], clear_rgba[3]);

  if (depth) {
    const bool has_d = (dpf == MTLPixelFormatDepth32Float ||
                        dpf == MTLPixelFormatDepth32Float_Stencil8);
    const bool has_s = (dpf == MTLPixelFormatStencil8 ||
                        dpf == MTLPixelFormatDepth32Float_Stencil8);
    if (has_d) {
      rp.depthAttachment.texture     = depth;
      rp.depthAttachment.loadAction  = MTLLoadActionClear;
      rp.depthAttachment.storeAction = MTLStoreActionDontCare;
      rp.depthAttachment.clearDepth  = clear_depth;
    }
    if (has_s) {
      rp.stencilAttachment.texture      = depth;
      rp.stencilAttachment.loadAction   = MTLLoadActionClear;
      rp.stencilAttachment.storeAction  = MTLStoreActionDontCare;
      rp.stencilAttachment.clearStencil = clear_stencil;
    }
  }

  FL_RETAIN_ASSIGN(enc, [cmd renderCommandEncoderWithDescriptor:rp]);   // autoreleased
  rendered = true;
}

// Replaces swap_buffers(): vkQueueSubmit + vkQueuePresentKHR.
void Fl_Mtl_Impl::commit_frame()
{
  if (!frame_open) return;
  end_pass();

  // Never present a drawable nothing was drawn to.
  if (!rendered) { abort_frame(); return; }

  if (drawable) [cmd presentDrawable:drawable];

  // The completion handler runs on a Metal thread, possibly after this window
  // is gone.  It captures only the semaphore; the block retains it when
  // addCompletedHandler: copies the block (OS_OBJECT_USE_OBJC), so it stays alive.
  dispatch_semaphore_t s = sem;
  [cmd addCompletedHandler:^(id<MTLCommandBuffer> cb) {
    if ([cb error])
      fprintf(stderr, "Fl_Mtl_Window: command buffer failed: %s\n",
              [[[cb error] localizedDescription] UTF8String]);
    dispatch_semaphore_signal(s);
  }];
  [cmd commit];
  FL_RELEASE(cmd);          // the queue keeps it alive until it has run
  FL_RELEASE(drawable);
  FL_RELEASE(target);
  frame_open = false;
  if (debug_sync) fprintf(stderr, "%s committed frame\n", w->label() ? w->label() : "(unlabeled)");
}

std::vector<uint8_t> Fl_Mtl_Impl::read_pixels(int x, int y, int rw, int rh, size_t* bpr_out)
{
  std::vector<uint8_t> out;
  if (!headless || !offscreen) return out;

  x = std::max(0, x); y = std::max(0, y);
  rw = std::min(rw, (int)pw - x);
  rh = std::min(rh, (int)ph - y);
  if (rw <= 0 || rh <= 0) return out;

  const size_t bpp = (pf == MTLPixelFormatRGBA16Float) ? 8 : 4;
  const size_t bpr = (size_t)rw * bpp;

  @autoreleasepool {
    id<MTLBuffer> buf = [g_device newBufferWithLength:bpr * rh      // new: owned (+1)
                                              options:MTLResourceStorageModeShared];
    if (!buf) return out;

    id<MTLCommandBuffer> cb = [g_queue commandBuffer];              // autoreleased
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];       // autoreleased
    [blit copyFromTexture:offscreen sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(x, y, 0)
               sourceSize:MTLSizeMake(rw, rh, 1)
                 toBuffer:buf destinationOffset:0
    destinationBytesPerRow:bpr destinationBytesPerImage:bpr * rh];
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];

    const uint8_t* p = (const uint8_t*)[buf contents];
    out.assign(p, p + bpr * rh);
    [buf release];
  }
  if (bpr_out) *bpr_out = bpr;
  return out;
}

// ---------------------------------------------------------------------------
// Fl_Mtl_Window
// ---------------------------------------------------------------------------
void Fl_Mtl_Window::init_()
{
  end();                // no children
  box(FL_NO_BOX);
  impl_ = new Fl_Mtl_Impl;
  impl_->w = this;
  ++g_windows;
}

Fl_Mtl_Window::Fl_Mtl_Window(int W, int H, const char* l) : Fl_Window(W, H, l) { init_(); }
Fl_Mtl_Window::Fl_Mtl_Window(int X, int Y, int W, int H, const char* l) : Fl_Window(X, Y, W, H, l) { init_(); }

Fl_Mtl_Window::~Fl_Mtl_Window()
{
  impl_->teardown();
  delete impl_;                 // ~Fl_Mtl_Impl releases whatever is left
  impl_ = nullptr;
  if (--g_windows == 0) {       // last window out: drop the shared device and queue
    FL_RELEASE(g_queue);
    FL_RELEASE(g_device);
  }
}

int Fl_Mtl_Window::can_do(int)
{
  if (g_device) return 1;
  id<MTLDevice> d = MTLCreateSystemDefaultDevice();   // Create: owned (+1)
  const int ok = (d != nil);
  [d release];
  return ok;
}

int Fl_Mtl_Window::mode(int m)
{
  if (impl_->mode == m) return 0;
  impl_->mode = m;
  if (impl_->ready) impl_->needs_rebuild = true;
  return m;
}
Fl_Mode Fl_Mtl_Window::mode() const { return (Fl_Mode)impl_->mode; }

void Fl_Mtl_Window::headless(bool on)
{
  if (impl_->ready) { fprintf(stderr, "Fl_Mtl_Window::headless() ignored: already initialised\n"); return; }
  impl_->headless = on;
}
bool Fl_Mtl_Window::headless() const { return impl_->headless; }

void Fl_Mtl_Window::high_res(bool on)
{
  if (impl_->high_res == on) return;
  impl_->high_res = on;
  if (impl_->ready) impl_->needs_rebuild = true;
}
bool Fl_Mtl_Window::high_res() const { return impl_->high_res; }

void Fl_Mtl_Window::swap_interval(int v)
{
  if (impl_->headless || impl_->swap_interval == v) return;
  impl_->swap_interval = v;
  if (impl_->ready) impl_->needs_rebuild = true;   // re-applies displaySyncEnabled
}
int Fl_Mtl_Window::swap_interval() const { return impl_->swap_interval; }

void Fl_Mtl_Window::clear_color(double r, double g, double b, double a)
{ impl_->clear_rgba[0] = r; impl_->clear_rgba[1] = g; impl_->clear_rgba[2] = b; impl_->clear_rgba[3] = a; }
void Fl_Mtl_Window::clear_depth(double d)     { impl_->clear_depth = d; }
void Fl_Mtl_Window::clear_stencil(uint32_t s) { impl_->clear_stencil = s; }
void Fl_Mtl_Window::setDebugSync(bool enable) { impl_->debug_sync = enable; }
void Fl_Mtl_Window::preferred_device_index(int index) { g_device_index = index; }
void Fl_Mtl_Window::schedule_rebuild()        { if (impl_->ready) impl_->needs_rebuild = true; }
void Fl_Mtl_Window::wait_idle()               { impl_->wait_idle(); }

void Fl_Mtl_Window::set_hdr_metadata(float min_nits, float max_nits, float output_scale)
{
  impl_->hdr_min = min_nits; impl_->hdr_max = max_nits; impl_->hdr_scale = output_scale;
  impl_->have_hdr_meta = true;
  impl_->apply_edr();
}

float Fl_Mtl_Window::pixels_per_unit() const
{
  if (impl_->headless || !impl_->high_res || !shown()) return 1.f;
  NSWindow* win = impl_->nswindow();
  return win ? (float)[win backingScaleFactor] : 1.f;
}
int Fl_Mtl_Window::pixel_w() const
{ return impl_->pw ? (int)impl_->pw : (int)std::lround(w() * pixels_per_unit()); }
int Fl_Mtl_Window::pixel_h() const
{ return impl_->ph ? (int)impl_->ph : (int)std::lround(h() * pixels_per_unit()); }

bool Fl_Mtl_Window::buffers_ready() const
{
  return impl_->ready && (impl_->headless ? impl_->offscreen != nil : impl_->layer != nil);
}

const char* Fl_Mtl_Window::pixel_format_name() const { return pf_name(impl_->pf); }

// Borrowed (+0) references: valid until swap_buffers() / the next rebuild.
// Retain them if you need them longer.
id<MTLCommandBuffer>        Fl_Mtl_Window::command_buffer() const { return impl_->cmd; }
id<MTLRenderCommandEncoder> Fl_Mtl_Window::encoder() const        { return impl_->enc; }
id<MTLTexture>              Fl_Mtl_Window::color_texture() const  { return impl_->target; }
id<MTLTexture>              Fl_Mtl_Window::depth_texture() const  { return impl_->depth; }

void Fl_Mtl_Window::begin_debug_label(const char* name, float, float, float, float)
{
  if (impl_->enc && name)
    [impl_->enc pushDebugGroup:[NSString stringWithUTF8String:name]];
}
void Fl_Mtl_Window::end_debug_label()
{
  if (impl_->enc) [impl_->enc popDebugGroup];
}

Fl_Mtl_Display_Caps Fl_Mtl_Window::display_caps()
{
  NSWindow* win = impl_->nswindow();
  return win ? caps_for_window(win) : Fl_Mtl_Display_Caps();
}

void Fl_Mtl_Window::reselect_surface_format()
{
  if (!impl_->ready) return;
  impl_->select_format();
  impl_->needs_rebuild = true;
  redraw();
}

void Fl_Mtl_Window::show()
{
  if (impl_->headless) return;     // nothing to map
  if (!parent() && !shown()) Fl_Window::default_size_range();
  Fl_Window::show();
}

void Fl_Mtl_Window::hide()
{
  impl_->teardown();
  Fl_Window::hide();
}

void Fl_Mtl_Window::resize(int X, int Y, int W, int H)
{
  const bool changed = (W != w() || H != h());
  Fl_Window::resize(X, Y, W, H);
  impl_->update_overlay_frame();        // moves/resizes a child window's host view
  if (changed && impl_->ready) impl_->needs_rebuild = true;
}

int Fl_Mtl_Window::handle(int event) { return Fl_Window::handle(event); }

// By default the render pass is already active here (see the header).
void Fl_Mtl_Window::draw() {}

bool Fl_Mtl_Window::mtl_draw_begin()
{
  if (!impl_->begin_frame()) return false;
  begin_render_pass();
  return true;
}
void Fl_Mtl_Window::mtl_draw_end()            { end_render_pass(); }
void Fl_Mtl_Window::swap_buffers()            { impl_->commit_frame(); }
void Fl_Mtl_Window::begin_render_pass(bool c) { impl_->begin_pass(c); }
void Fl_Mtl_Window::end_render_pass()         { impl_->end_pass(); }

void Fl_Mtl_Window::flush()
{
  // Everything autoreleased during the frame (command buffer, drawable,
  // descriptors, strings) is drained when this pool exits; what we keep was
  // retained explicitly.
  @autoreleasepool {
    if (!shown() || pixel_w() <= 0 || pixel_h() <= 0) return;

    // Metal setup needs the NSWindow, so it happens here and not in show().
    if (!buffers_ready()) {
      if (!impl_->init() || !buffers_ready()) {
        fprintf(stderr, "%s Metal initialization failed\n", label() ? label() : "(unlabeled window)");
        return;
      }
    }
    if (!mtl_draw_begin()) return;
    draw();
    mtl_draw_end();
    swap_buffers();
    clear_damage();
  }
}

void Fl_Mtl_Window::render_offscreen()
{
  if (!impl_->headless) return;   // interactive windows: show() + the event loop
  @autoreleasepool {
    if (!buffers_ready()) {
      if (!impl_->init() || !buffers_ready()) {
        fprintf(stderr, "Headless Metal initialization failed\n");
        return;
      }
    }
    if (!mtl_draw_begin()) return;
    draw();
    mtl_draw_end();
    swap_buffers();
    impl_->wait_idle();           // caller reads the texture right after this
    clear_damage();
  }
}

std::vector<uint8_t> Fl_Mtl_Window::read_pixels(int x, int y, int rw, int rh, size_t* bpr)
{
  return impl_->read_pixels(x, y, rw, rh, bpr);   // opens its own pool
}

Fl_RGB_Image* Fl_Mtl_Window::capture_rectangle(int x, int y, int rw, int rh)
{
  const MTLPixelFormat f = impl_->pf;
  if (f != MTLPixelFormatBGRA8Unorm && f != MTLPixelFormatRGBA8Unorm) return nullptr;

  size_t bpr = 0;
  std::vector<uint8_t> px = read_pixels(x, y, rw, rh, &bpr);
  if (px.empty()) return nullptr;
  rw = (int)(bpr / 4);
  rh = (int)(px.size() / bpr);

  uchar* rgba = new uchar[(size_t)rw * rh * 4];
  const bool swap = (f == MTLPixelFormatBGRA8Unorm);
  for (size_t i = 0, n = (size_t)rw * rh; i < n; ++i) {
    const uint8_t* s = &px[i * 4];
    uchar* d = &rgba[i * 4];
    d[0] = swap ? s[2] : s[0];
    d[1] = s[1];
    d[2] = swap ? s[0] : s[2];
    d[3] = s[3];
  }
  Fl_RGB_Image* img = new Fl_RGB_Image(rgba, rw, rh, 4);
  img->alloc_array = 1;
  return img;
}

#endif // __APPLE__
