//
// Fl_Mtl_Library: MTLLibrary loading helpers for Fl_Mtl_Window.
//
// Three ways to get a library, matching how you got shaders in Fl_Vk_Utils:
//
//  1. Offline (recommended): CMake/FlMtl.cmake's fl_mtl_add_shaders() turns
//     GLSL -> SPIR-V -> MSL -> .metallib at build time.
//        fl_mtl_load_library(dev, "/path/app.metallib")
//        fl_mtl_load_default_library(dev)          // default.metallib in the bundle
//        fl_mtl_load_library_from_memory(dev, ptr, size)
//
//  2. Runtime from MSL text:
//        fl_mtl_compile_msl(dev, source)
//
//  3. Runtime from SPIR-V (the replacement for create_shader_module()).
//     Needs SPIRV-Cross linked in (fl_mtl_link_spirv_cross() in FlMtl.cmake,
//     which defines FL_MTL_HAVE_SPIRV_CROSS).  Feed it the output of the
//     existing compile_glsl_to_spirv():
//        auto spv = compile_glsl_to_spirv(src, shaderc_vertex_shader, "a.vert", true);
//        auto lib = fl_mtl_library_from_spirv(dev, spv, Fl_Mtl_Stage::Vertex, "a_vert");
//        auto fn  = fl_mtl_function(lib, "a_vert");
//
// SPIRV-Cross renames an entry point called `main` to `main0` (MSL reserves
// `main`).  Always pass an explicit entry name so you control it;
// fl_mtl_function() also falls back to name + "0" for libraries built
// elsewhere.
//
// Vulkan -> Metal conventions to keep in mind:
//  - Vulkan clip space has Y pointing DOWN, Metal's points UP.  If your Vulkan
//    code used a normal (positive-height) viewport, pass flip_y = true.  If it
//    used a negative-height viewport to flip, pass false and remove that flip.
//    Flipping Y also flips triangle winding on screen: set
//    -[MTLRenderCommandEncoder setFrontFacingWinding:] accordingly.
//  - Descriptor (set, binding) pairs collapse into flat Metal indices.  Keep
//    binding numbers unique across sets, or you will get collisions.
//
#ifndef Fl_Mtl_Library_H
#define Fl_Mtl_Library_H

#include <FL/Fl_Mtl_Window.H>

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

enum class Fl_Mtl_Stage { Vertex, Fragment, Compute };

#ifdef FL_MTL_HAVE_SPIRV_CROSS
//! SPIR-V -> MSL source.  Callable from plain C++.  Returns "" and fills
//! *error on failure.  The entry point `main` is renamed to entry_name.
FL_EXPORT std::string fl_mtl_spirv_to_msl(const std::vector<uint32_t>& spirv,
                                          Fl_Mtl_Stage stage,
                                          const char* entry_name,
                                          bool flip_y = false,
                                          std::string* error = nullptr);
#endif

#ifdef __OBJC__

//! All of these return nil on failure and put the reason in *error.
//! Returned objects are AUTORELEASED (+0): retain what you keep.  Under manual
//! reference counting call -retain (and -release in destroy()); ARC callers
//! need do nothing.
FL_EXPORT id<MTLLibrary> fl_mtl_load_library(id<MTLDevice> dev, const char* path,
                                             std::string* error = nullptr);
FL_EXPORT id<MTLLibrary> fl_mtl_load_library_from_memory(id<MTLDevice> dev,
                                                         const void* data, size_t size,
                                                         std::string* error = nullptr);
//! default.metallib from the main bundle (what an Xcode / MACOSX_BUNDLE build produces).
FL_EXPORT id<MTLLibrary> fl_mtl_load_default_library(id<MTLDevice> dev,
                                                     std::string* error = nullptr);
FL_EXPORT id<MTLLibrary> fl_mtl_compile_msl(id<MTLDevice> dev, const std::string& source,
                                            std::string* error = nullptr);

//! Function by name; falls back to name + "0" (SPIRV-Cross's rename of `main`).
FL_EXPORT id<MTLFunction> fl_mtl_function(id<MTLLibrary> lib, const char* name);

#  ifdef FL_MTL_HAVE_SPIRV_CROSS
FL_EXPORT id<MTLLibrary> fl_mtl_library_from_spirv(id<MTLDevice> dev,
                                                   const std::vector<uint32_t>& spirv,
                                                   Fl_Mtl_Stage stage,
                                                   const char* entry_name,
                                                   bool flip_y = false,
                                                   std::string* error = nullptr);
#  endif

//! Render pipeline descriptor pre-filled with the window's colour pixel
//! format and, if it has one, its depth / stencil formats.  Pipelines MUST be
//! (re)built in Fl_Mtl_Window::prepare(), because those formats can change
//! when the window moves to another screen.
FL_EXPORT MTLRenderPipelineDescriptor*
fl_mtl_pipeline_descriptor(const Fl_Mtl_Window* win,
                           id<MTLFunction> vertex, id<MTLFunction> fragment);

#endif // __OBJC__

#endif // Fl_Mtl_Library_H
