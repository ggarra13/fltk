//
// Fl_Mtl_Library implementation.
//
// Objective-C++ with MANUAL reference counting: compile WITHOUT -fobjc-arc.
//
// Ownership: every function that returns an Objective-C object returns it
// AUTORELEASED (+0), the normal Cocoa convention for functions that do not
// have new/alloc/copy in their name.  Internally, objects obtained from
// new*/alloc are owned (+1) and are either released here or handed to
// -autorelease on the way out.  Callers must retain what they keep (ARC
// callers do that automatically); pipelines and libraries are usually kept
// for the lifetime of the window's prepare()/destroy() cycle.
//
#include <config.h>

#if defined(__APPLE__)

#include <FL/Fl_Mtl_Library.H>

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dispatch/dispatch.h>

#ifdef FL_MTL_HAVE_SPIRV_CROSS
#  include <spirv_msl.hpp>
#endif

#if __has_feature(objc_arc)
#  error "Fl_Mtl_Library.mm uses manual retain/release: compile it WITHOUT -fobjc-arc"
#endif
#if !OS_OBJECT_USE_OBJC
#  error "Fl_Mtl_Library.mm requires OS_OBJECT_USE_OBJC=1 (the default)"
#endif

static void set_error(std::string* out, NSError* err, const char* fallback)
{
  if (!out) return;
  const char* msg = err ? [[err localizedDescription] UTF8String] : nullptr;
  *out = msg ? msg : fallback;
}

id<MTLLibrary> fl_mtl_load_library(id<MTLDevice> dev, const char* path, std::string* error)
{
  if (!dev || !path) { set_error(error, nil, "no device or path"); return nil; }
  NSError* err = nil;                                           // autoreleased by Metal
  NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
  id<MTLLibrary> lib = [dev newLibraryWithURL:url error:&err];  // new: owned (+1)
  if (!lib) { set_error(error, err, "newLibraryWithURL failed"); return nil; }
  return [lib autorelease];
}

id<MTLLibrary> fl_mtl_load_library_from_memory(id<MTLDevice> dev, const void* data,
                                               size_t size, std::string* error)
{
  if (!dev || !data || !size) { set_error(error, nil, "no device or data"); return nil; }
  NSError* err = nil;
  // DISPATCH_DATA_DESTRUCTOR_DEFAULT copies the bytes, so `data` need not
  // outlive the call.  dispatch_data_create returns an owned (+1) object.
  dispatch_data_t dd = dispatch_data_create(data, size, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&err];  // owned (+1)
  [dd release];
  if (!lib) { set_error(error, err, "newLibraryWithData failed"); return nil; }
  return [lib autorelease];
}

id<MTLLibrary> fl_mtl_load_default_library(id<MTLDevice> dev, std::string* error)
{
  if (!dev) { set_error(error, nil, "no device"); return nil; }
  NSError* err = nil;
  id<MTLLibrary> lib = [dev newDefaultLibraryWithBundle:[NSBundle mainBundle] error:&err];  // owned (+1)
  if (!lib) { set_error(error, err, "no default.metallib in the main bundle"); return nil; }
  return [lib autorelease];
}

id<MTLLibrary> fl_mtl_compile_msl(id<MTLDevice> dev, const std::string& source, std::string* error)
{
  if (!dev) { set_error(error, nil, "no device"); return nil; }
  NSError* err = nil;
  MTLCompileOptions* opts = [[MTLCompileOptions alloc] init];   // owned (+1)
  if (@available(macOS 10.15, *)) opts.languageVersion = MTLLanguageVersion2_2;
  id<MTLLibrary> lib = [dev newLibraryWithSource:[NSString stringWithUTF8String:source.c_str()]
                                         options:opts error:&err];   // owned (+1)
  [opts release];
  if (!lib) { set_error(error, err, "newLibraryWithSource failed"); return nil; }
  return [lib autorelease];
}

id<MTLFunction> fl_mtl_function(id<MTLLibrary> lib, const char* name)
{
  if (!lib || !name) return nil;
  id<MTLFunction> fn = [lib newFunctionWithName:[NSString stringWithUTF8String:name]];  // owned (+1)
  if (!fn) {   // SPIRV-Cross renames `main` to `main0`
    fn = [lib newFunctionWithName:[NSString stringWithFormat:@"%s0", name]];
  }
  return [fn autorelease];            // autorelease of nil is a no-op
}

#ifdef FL_MTL_HAVE_SPIRV_CROSS

std::string fl_mtl_spirv_to_msl(const std::vector<uint32_t>& spirv, Fl_Mtl_Stage stage,
                                const char* entry_name, bool flip_y, std::string* error)
{
  try {
    spirv_cross::CompilerMSL msl(spirv);

    spirv_cross::CompilerMSL::Options mopts;
    mopts.set_msl_version(2, 2);                       // macOS 10.15+
    mopts.platform = spirv_cross::CompilerMSL::Options::macOS;
    msl.set_msl_options(mopts);

    spirv_cross::CompilerGLSL::Options common = msl.get_common_options();
    common.vertex.flip_vert_y = flip_y;
    msl.set_common_options(common);

    spv::ExecutionModel model = spv::ExecutionModelVertex;
    switch (stage) {
    case Fl_Mtl_Stage::Vertex:   model = spv::ExecutionModelVertex;   break;
    case Fl_Mtl_Stage::Fragment: model = spv::ExecutionModelFragment; break;
    case Fl_Mtl_Stage::Compute:  model = spv::ExecutionModelGLCompute; break;
    }
    if (entry_name && *entry_name) msl.rename_entry_point("main", entry_name, model);

    return msl.compile();
  } catch (const std::exception& e) {
    if (error) *error = e.what();
    return std::string();
  }
}

id<MTLLibrary> fl_mtl_library_from_spirv(id<MTLDevice> dev, const std::vector<uint32_t>& spirv,
                                         Fl_Mtl_Stage stage, const char* entry_name,
                                         bool flip_y, std::string* error)
{
  std::string src = fl_mtl_spirv_to_msl(spirv, stage, entry_name, flip_y, error);
  if (src.empty()) return nil;
  return fl_mtl_compile_msl(dev, src, error);          // already autoreleased
}

#endif // FL_MTL_HAVE_SPIRV_CROSS

MTLRenderPipelineDescriptor* fl_mtl_pipeline_descriptor(const Fl_Mtl_Window* win,
                                                        id<MTLFunction> vertex,
                                                        id<MTLFunction> fragment)
{
  MTLRenderPipelineDescriptor* d = [[MTLRenderPipelineDescriptor alloc] init];   // owned (+1)
  d.vertexFunction   = vertex;                         // the descriptor retains these
  d.fragmentFunction = fragment;
  d.colorAttachments[0].pixelFormat = (MTLPixelFormat)win->pixel_format();

  const MTLPixelFormat dpf = (MTLPixelFormat)win->depth_pixel_format();
  if (dpf == MTLPixelFormatDepth32Float || dpf == MTLPixelFormatDepth32Float_Stencil8)
    d.depthAttachmentPixelFormat = dpf;
  if (dpf == MTLPixelFormatStencil8 || dpf == MTLPixelFormatDepth32Float_Stencil8)
    d.stencilAttachmentPixelFormat = dpf;
  return [d autorelease];
}

#endif // __APPLE__
