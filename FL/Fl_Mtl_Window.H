//
// Fl_Mtl_Window: a native Metal window for the Fast Light Tool Kit (FLTK).
//
// Metal counterpart of Fl_Vk_Window.  There is no instance, physical device,
// queue family, VMA allocator, swapchain, render pass, framebuffer, fence or
// semaphore here: CAMetalLayer owns the drawables, and one shared
// MTLCommandQueue serves every window.
//
// Frame contract (same as Fl_Vk_Window):  flush() calls
//     mtl_draw_begin()   waits for a free frame slot, acquires the target and,
//                        by default, calls begin_render_pass()
//     draw()             runs WITH an active render pass by default
//     mtl_draw_end()     ends the render pass
//     swap_buffers()     presents (interactive) and commits
// Set the clear colour in an override of mtl_draw_begin() before calling the
// base version, exactly as you did with vk_draw_begin().
//
// The window may be top-level or a child of another FLTK window.  A child gets
// its own host NSView, placed over its rectangle in the top-level window and
// transparent to mouse events.  That view sits ABOVE the parent's drawing, so
// FLTK widgets that overlap the child's area are hidden behind it.
//
// This header can be included from plain C++ (.cxx) files; Metal objects are
// then exposed as void*.
//
#ifndef Fl_Mtl_Window_H
#define Fl_Mtl_Window_H

#include <FL/Fl_Mtl_Context.H>
#include <FL/Fl_RGB_Image.H>
#include <FL/Fl_Window.H>

#include <cstddef>
#include <cstdint>
#include <vector>

class FL_EXPORT Fl_Mtl_Window : public Fl_Window {
  friend struct Fl_Mtl_Impl;
  Fl_Mtl_Impl* impl_;
  void init_();

protected:
  //! What the display this window is on can show.  Called whenever the
  //! (pixel format, colour space) pair is selected.  The default queries the
  //! window's NSScreen (EDR headroom and gamut).  Override it for a custom
  //! policy, e.g. to force SDR.
  virtual Fl_Mtl_Display_Caps display_caps();

  //! Target format for a headless window.  Default SDR.
  virtual Fl_Mtl_Output_Profile headless_output_profile() {
    return Fl_Mtl_Output_Profile::SDR;
  }

  //! Re-run (format, colour space) selection only and schedule a rebuild.
  //! Called automatically on screen / backing-scale / display-parameter
  //! changes; call it yourself if you override display_caps() and your answer
  //! changes.
  void reselect_surface_format();

  //! Called before draw().  Acquires this frame's target and, by default,
  //! calls begin_render_pass().  Override to set the clear colour first and
  //! then call this base version.  Return false to skip the frame.
  virtual bool mtl_draw_begin();

  //! Main drawing function.  Called with an active render pass by default.
  //! (Unlike Fl_Vk_Window it does NOT call Fl_Window::draw(): FLTK's 2D
  //! drawing and child widgets cannot render into a Metal layer.)
  void draw() FL_OVERRIDE;

  //! Called after draw().  Ends the render pass.
  virtual void mtl_draw_end();

  //! Commits the frame and (interactive) presents the drawable.
  void swap_buffers();

  //! Starts a render pass on the colour target (+ depth/stencil if enabled).
  //! Ends the previous pass first.  clear == false preserves the colour
  //! contents; depth/stencil are always cleared and not stored.
  void begin_render_pass(bool clear = true);
  void end_render_pass();

public:
  Fl_Mtl_Window(int W, int H, const char* l = 0);
  Fl_Mtl_Window(int X, int Y, int W, int H, const char* l = 0);
  virtual ~Fl_Mtl_Window();

  //! Selects headless (offscreen, no NSWindow, no CAMetalLayer) rendering.
  //! Must be set before the first show() or render_offscreen().
  void headless(bool val);
  bool headless() const;

  void show() FL_OVERRIDE;                       // no-op for headless windows
  void show(int a, char** b) { Fl_Window::show(a, b); }
  void flush() FL_OVERRIDE;
  void hide() FL_OVERRIDE;
  void resize(int, int, int, int) FL_OVERRIDE;
  int  handle(int) FL_OVERRIDE;

  //! Always non-zero if a Metal device exists (the mode bits below are
  //! honoured by every Mac).  Kept for source compatibility.
  static int can_do(int m = 0);
  int can_do_overlay() { return false; }

  //! FL_DEPTH and FL_STENCIL are honoured; everything else is ignored.
  //! Returns 0 if the mode did not change.  May be changed while shown (the
  //! depth texture is rebuilt on the next frame).
  int  mode(int a);
  Fl_Mode mode() const;

  //! Main entry point for creating pipelines / buffers.  Called after the
  //! first initialisation and after every resize, scale or format change.
  //! Pipelines depend on pixel_format() and depth_pixel_format().
  virtual void prepare() {}
  //! Release what prepare() created.  Called before every rebuild and on hide().
  //! NOTE: a subclass destructor must call hide() (or free its resources
  //! itself): this base class cannot dispatch to your destroy() while it is
  //! being destroyed.
  virtual void destroy() {}

  //! Frames the CPU may run ahead of the GPU (default: 3, Apple's advice;
  //! Fl_Vk_Window used 2).
  virtual int get_max_frames_in_flight() { return 3; }

  //! 0 = nothing, 1 = formats considered, 2 = per-candidate scores,
  //! 3 = final selection.
  virtual int log_level() const { return 0; }
  void setDebugSync(bool enable);          //!< Trace the frame lifecycle.

  //! 0 = present immediately (may tear), non-zero = wait for vertical blank.
  //! CAMetalLayer has no multi-frame interval.  Default: 1.
  void swap_interval(int v);
  int  swap_interval() const;

  //! Scale of the target relative to FLTK units (Retina).
  void  high_res(bool on);
  bool  high_res() const;
  float pixels_per_unit() const;
  int   pixel_w() const;
  int   pixel_h() const;

  void clear_color(double r, double g, double b, double a);
  void clear_depth(double d);
  void clear_stencil(uint32_t s);

  //! Counterpart of vkSetHdrMetadataEXT; used while color_space() is HDR10.
  //! output_scale is CAEDRMetadata's opticalOutputScale (100 is the usual
  //! SDR-reference value; not verified for every display).
  void set_hdr_metadata(float min_nits, float max_nits, float output_scale = 100.f);

  //! Which GPU to use on multi-GPU Macs; -1 (default) = system default.
  //! Static: call before the first Fl_Mtl_Window initialises.
  static void preferred_device_index(int index);

  //! Rebuild textures/layer on the next frame (was reinit_swapchain()).
  void schedule_rebuild();

  //! Blocks until the GPU has finished everything submitted so far
  //! (was wait_queue() / wait_device()).
  void wait_idle();

  //! @{ Accessors (the Metal counterparts of format(), colorSpace(), queue()...)
  bool buffers_ready() const;
  Fl_Mtl_Color_Space color_space() const { return ctx.color_space; }
  unsigned long pixel_format() const        { return ctx.pixel_format; }
  unsigned long depth_pixel_format() const  { return ctx.depth_pixel_format; }
  const char* pixel_format_name() const;
  FL_MTL_ID(MTLDevice)       device() const { return ctx.device(); }
  FL_MTL_ID(MTLCommandQueue) queue()  const { return ctx.queue(); }

  //! Valid inside mtl_draw_begin() .. swap_buffers().  Borrowed (+0) references:
  //! retain them if you keep them longer.
  FL_MTL_ID(MTLCommandBuffer)        command_buffer() const; // was getCurrentCommandBuffer()
  FL_MTL_ID(MTLTexture)              color_texture() const;  // was get_back_buffer_image/view()
  //! Valid inside a render pass.
  FL_MTL_ID(MTLRenderCommandEncoder) encoder() const;
  FL_MTL_ID(MTLTexture)              depth_texture() const;
  //! @}

  //! Debug groups (Xcode GPU capture).  Must be called inside a render pass.
  //! Metal has no label colour; r,g,b,a are accepted for source compatibility.
  void begin_debug_label(const char* label_name,
                         const float r = 1.F, const float g = 0.5F,
                         const float b = 0.F, const float a = 1.F);
  void end_debug_label();

  //! Window's Metal context (counterpart of Fl_Vk_Context ctx).
  Fl_Mtl_Context ctx;

  // ---- headless ----

  //! Draws one frame into the offscreen texture and waits for the GPU.  No-op
  //! for a non-headless window (use show() + the event loop instead).
  void render_offscreen();

  //! Raw pixels of the offscreen texture in its native format, top row first.
  //! Empty if not headless / not rendered.  *bytes_per_row receives the stride.
  std::vector<uint8_t> read_pixels(int x, int y, int w, int h,
                                   size_t* bytes_per_row = nullptr);

  //! RGBA Fl_RGB_Image of a region (counterpart of capture_vk_rectangle()).
  //! Only for 8-bit target formats; returns nullptr for 10-bit / float16
  //! targets (use read_pixels() for those).
  Fl_RGB_Image* capture_rectangle(int x, int y, int w, int h);
};

#endif // Fl_Mtl_Window_H
