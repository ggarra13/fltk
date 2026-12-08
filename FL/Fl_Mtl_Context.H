//
// Fl_Mtl_Context: Metal counterpart of Fl_Vk_Context.
//
// Like Fl_Vk_Context, this is a plain struct each Fl_Mtl_Window carries as
// `ctx`, so the pieces can be handed to other libraries or functions.
//
// What is GONE compared to Fl_Vk_Context, and why:
//   Fl_Vk_Queue / queue_mutex()      MTLCommandQueue is thread-safe.
//   instance, gpu, queue_props,      Metal has one MTLDevice; no instance,
//   queueFamilyIndex, queue_count    physical-device or queue-family layer.
//   commandPool                      Command buffers come from the queue.
//   pipelineCache                    Optional MTLBinaryArchive; not owned here.
//   allocator (VMA)                  The driver allocates; use MTLHeap if needed.
//   enabled_layers / *_extensions    Nothing to enable.  (Validation: run with
//                                    MTL_DEBUG_LAYER=1 in the environment.)
//   has_extended_dynamic_state*,     Metal state (stencil reference, depth
//   has_color_write_enable, the      stencil state, color write masks in the
//   vkCmdSet* function pointers      pipeline) is just encoder calls / state objects.
//   video_decode_queue_families      Use VideoToolbox; not part of Metal.
//
// The device and queue are process-wide and owned by Fl_Mtl_Window's shared
// state, which keeps them alive while any Fl_Mtl_Window exists.  The context
// therefore stores them UNRETAINED: do not use them after the last
// Fl_Mtl_Window has been destroyed.
//
#ifndef Fl_Mtl_Context_H
#define Fl_Mtl_Context_H

#include <FL/Fl_Export.H>

#include <cstdint>
#include <string>

#ifdef __OBJC__
#  import <Metal/Metal.h>
#  define FL_MTL_ID(proto)        id<proto>
#  define FL_MTL_CAST(proto, p)   ((__bridge id<proto>)(p))
#else
#  define FL_MTL_ID(proto)        void*
#  define FL_MTL_CAST(proto, p)   (const_cast<void*>(p))
#endif

//! What the *offscreen* (headless) target should look like.  Interactive
//! windows ignore this and choose from what the screen they are on can show.
enum class Fl_Mtl_Output_Profile { SDR, WideGamut, HDR10, ScRGB };

//! The transfer function / primaries your shaders must write for.
//!  - SRGB      : sRGB-encoded values (the pixel format is *_Unorm, NOT _sRGB,
//!                so encode in the shader).
//!  - DisplayP3 : Display P3 primaries with the sRGB transfer function.
//!  - ScRGB     : linear extended sRGB, RGBA16Float, 1.0 = SDR white, values
//!                above 1.0 are EDR headroom, negatives are allowed.
//!  - HDR10     : Rec.2020 primaries, PQ (ST 2084) encoded.
//!  - HLG       : Rec.2020 primaries, HLG encoded.
enum class Fl_Mtl_Color_Space { SRGB, DisplayP3, ScRGB, HDR10, HLG };

inline const char* fl_mtl_color_space_name(Fl_Mtl_Color_Space c)
{
  switch (c) {
  case Fl_Mtl_Color_Space::SRGB:      return "sRGB";
  case Fl_Mtl_Color_Space::DisplayP3: return "Display P3";
  case Fl_Mtl_Color_Space::ScRGB:     return "scRGB (extended linear sRGB)";
  case Fl_Mtl_Color_Space::HDR10:     return "HDR10 (ITU-R 2100 PQ)";
  case Fl_Mtl_Color_Space::HLG:       return "HLG (ITU-R 2100 HLG)";
  }
  return "?";
}

//! What the display a window is on can show (counterpart of Fl_Vk_Display_Caps).
struct Fl_Mtl_Display_Caps {
  bool hdr        = false;   //!< EDR headroom available
  bool wide_gamut = false;   //!< P3 or wider
};

struct Fl_Mtl_Impl;

struct FL_EXPORT Fl_Mtl_Context
{
  // ---- selected target format (filled when the window initialises, and
  //      refreshed by reselect_surface_format()) ----
  unsigned long       pixel_format       = 0;  //!< an MTLPixelFormat (color)
  unsigned long       depth_pixel_format = 0;  //!< MTLPixelFormatInvalid (0) if none
  Fl_Mtl_Color_Space  color_space        = Fl_Mtl_Color_Space::SRGB;
  Fl_Mtl_Display_Caps caps;

  // ---- GPU information (filled once the device exists) ----
  std::string gpu_name;
  bool        low_power      = false;
  bool        removable      = false;   //!< eGPU
  bool        unified_memory = false;
  bool        apple_gpu      = false;   //!< Apple-silicon GPU family
  uint64_t    recommended_max_working_set = 0;  //!< bytes

  // ---- shared objects (unretained; see the header comment) ----
  FL_MTL_ID(MTLDevice)       device() const { return FL_MTL_CAST(MTLDevice, m_device); }
  FL_MTL_ID(MTLCommandQueue) queue()  const { return FL_MTL_CAST(MTLCommandQueue, m_queue); }

  bool valid() const { return m_device != nullptr && m_queue != nullptr; }

private:
  friend struct Fl_Mtl_Impl;
  const void* m_device = nullptr;
  const void* m_queue  = nullptr;
};

#endif // Fl_Mtl_Context_H
