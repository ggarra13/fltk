//
// Metal test program for the Fast Light Tool Kit (FLTK).
//
// Modified to have 2 cubes to test multiple Metal windows
//
// Copyright 1998-2024 by Bill Spitzak and others.
//
// This library is free software. Distribution and use rights are outlined in
// the file "COPYING" which should have been included with this file.  If this
// file is missing or damaged, see the license at:
//
//     https://www.fltk.org/COPYING.php
//
// Please see the following page on how to report bugs and issues:
//
//     https://www.fltk.org/bugs.php
//

// This is the Metal port of cube.cxx. It uses Metal (Objective-C++) calls,
// so compile it as Objective-C++, without ARC. In test/CMakeLists.txt:
//
//   set_source_files_properties(mtl_cube.cxx PROPERTIES
//                               COMPILE_OPTIONS "-xobjective-c++")
//
// and configure FLTK with -DFLTK_BUILD_MTL=ON.
// Use '-DHAVE_MTL=0' to build and test w/o Metal support.

#ifndef HAVE_MTL
#include <config.h> // needed only for 'HAVE_MTL'
#endif

#include <FL/Fl.H>
#include <FL/fl_ask.H>
#include <FL/Fl_Window.H>
#include <FL/Fl_Box.H>
#include <FL/Fl_Button.H>
#include <FL/Fl_Radio_Light_Button.H>
#include <FL/Fl_Slider.H>
#include <FL/Fl_Sys_Menu_Bar.H>
#include <FL/Fl_Printer.H>      // demo printing
#include <FL/Fl_Grid.H>         // grid layout

// Glocal constants and variables

const double fps      = 120.0;     // desired frame rate (independent of speed slider)
const double delay    = 1.0/fps;  // calculated timer delay
int count             = -2;       // initialize loop (draw) counter
int done              =  0;       // set to 1 in exit button callback
Fl_Timestamp start;               // taken at start of main or after reset

#define DEBUG_TIMER (0)           // >0: detailed debugging, see code (should be 0)

#if (DEBUG_TIMER)
const double dx       = 0.001;    // max. allowed deviation from delta time
const double d_min    = delay - dx;
const double d_max    = delay + dx;
#endif // DEBUG_TIMER

// Global pointers to widgets

class cube_box;

Fl_Window *form;
Fl_Slider *speed, *size;
Fl_Button *exit_button, *wire, *flat, *stats_button;
cube_box  *lt_cube, *rt_cube;
Fl_Box    *lt_caption, *rt_caption;

#if !HAVE_MTL
class cube_box : public Fl_Box {
public:
  double lasttime;
  int wire;
  double size;
  double speed;
  cube_box(int x,int y,int w,int h,const char *l=0) : Fl_Box(FL_DOWN_BOX,x,y,w,h,l) {
    label("This demo does\nnot work without Metal");
  }
};
#else

#ifndef __OBJC__
#  error "Compile mtl_cube.cxx as Objective-C++ (-xobjective-c++)"
#endif

#include <FL/Fl_Mtl_Window.H>
#include <FL/Fl_Mtl_Library.H>

// Metal clip space has depth 0..1 (OpenGL: -1..1)
#define GLM_FORCE_DEPTH_ZERO_TO_ONE
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>

/* The shaders */
static const char *shader_source = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct Vertex   { packed_float3 pos; packed_uchar4 color; };
struct Varyings { float4 position [[position]]; float4 color; };

vertex Varyings cube_vertex(uint id [[vertex_id]],
                            const device Vertex *v [[buffer(0)]],
                            constant float4x4 &mvp [[buffer(1)]]) {
  Varyings out;
  out.position = mvp * float4(float3(v[id].pos), 1.0);
  out.color    = float4(uchar4(v[id].color)) / 255.0;
  return out;
}

fragment float4 cube_fragment(Varyings in [[stage_in]]) {
  return in.color;
}
)MSL";

/* The cube definition */
struct Vertex {
  float pos[3];
  uint8_t color[4];
};

static const float corner[8][3] = {
  {0,0,0}, {1,0,0}, {1,1,0}, {0,1,0},
  {0,0,1}, {1,0,1}, {1,1,1}, {0,1,1}
};

// same faces and colors as drawcube() in cube.cxx
static const struct { int v[4]; uint8_t color[4]; } face[6] = {
  {{0,1,2,3}, {  0,  0,255,255}},
  {{4,5,6,7}, {  0,255,255,255}},
  {{0,1,5,4}, {255,  0,255,255}},
  {{2,3,7,6}, {255,255,  0,255}},
  {{0,4,7,3}, {  0,255,  0,255}},
  {{1,2,6,5}, {255,  0,  0,255}}
};

class cube_box : public Fl_Mtl_Window {
  id<MTLRenderPipelineState> pipeline;
  id<MTLDepthStencilState> depth_state;
  id<MTLBuffer> vertex_buffer, triangle_buffer, line_buffer;

  void draw() FL_OVERRIDE;
  int handle(int) FL_OVERRIDE;
protected:
  // Always render in SDR sRGB, so the colors match the OpenGL version
  Fl_Mtl_Display_Caps display_caps() FL_OVERRIDE { return Fl_Mtl_Display_Caps(); }
public:
  double lasttime;
  int wire;
  double size;
  double speed;

  cube_box(int x,int y,int w,int h,const char *l=0) : Fl_Mtl_Window(x,y,w,h,l),
    pipeline(nil), depth_state(nil),
    vertex_buffer(nil), triangle_buffer(nil), line_buffer(nil),
    lasttime(0.0), wire(0), size(2.0), speed(2.0) {
    end();
    mode(FL_RGB | FL_DOUBLE | FL_DEPTH);
    clear_color(0.4, 0.4, 0.4, 1.0);
  }
  ~cube_box() { hide(); }   // calls destroy() while we still exist

  void prepare() FL_OVERRIDE;
  void destroy() FL_OVERRIDE;
};

// called after initialization and after every resize or format change
void cube_box::prepare() {
  std::string error;
  id<MTLLibrary> lib = fl_mtl_compile_msl(device(), shader_source, &error);
  if (!lib) {
    fprintf(stderr, "Shader compilation failed: %s\n", error.c_str());
    return;
  }

  MTLRenderPipelineDescriptor *pd =
    fl_mtl_pipeline_descriptor(this, fl_mtl_function(lib, "cube_vertex"),
                                     fl_mtl_function(lib, "cube_fragment"));
  NSError *err = nil;
  pipeline = [device() newRenderPipelineStateWithDescriptor:pd error:&err];
  if (!pipeline) {
    fprintf(stderr, "Pipeline creation failed: %s\n",
            [[err localizedDescription] UTF8String]);
    return;
  }

  MTLDepthStencilDescriptor *dd = [[MTLDepthStencilDescriptor alloc] init];
  dd.depthCompareFunction = MTLCompareFunctionLess;
  dd.depthWriteEnabled = YES;
  depth_state = [device() newDepthStencilStateWithDescriptor:dd];
  [dd release];

  // Metal has no GL_POLYGON or GL_LINE_LOOP: build triangle and line lists
  Vertex vertices[24];
  uint16_t triangles[36], lines[48];
  static const int tri[6]  = {0,1,2, 2,3,0};
  static const int edge[8] = {0,1, 1,2, 2,3, 3,0};
  for (int f = 0; f < 6; f++) {
    for (int i = 0; i < 4; i++) {
      memcpy(vertices[4*f+i].pos, corner[face[f].v[i]], 3 * sizeof(float));
      memcpy(vertices[4*f+i].color, face[f].color, 4);
    }
    for (int i = 0; i < 6; i++) triangles[6*f+i] = uint16_t(4*f + tri[i]);
    for (int i = 0; i < 8; i++) lines[8*f+i]     = uint16_t(4*f + edge[i]);
  }
  vertex_buffer   = [device() newBufferWithBytes:vertices length:sizeof(vertices)
                                         options:MTLResourceStorageModeShared];
  triangle_buffer = [device() newBufferWithBytes:triangles length:sizeof(triangles)
                                         options:MTLResourceStorageModeShared];
  line_buffer     = [device() newBufferWithBytes:lines length:sizeof(lines)
                                         options:MTLResourceStorageModeShared];
}

void cube_box::destroy() {
  [pipeline release];        pipeline = nil;
  [depth_state release];     depth_state = nil;
  [vertex_buffer release];   vertex_buffer = nil;
  [triangle_buffer release]; triangle_buffer = nil;
  [line_buffer release];     line_buffer = nil;
}

void cube_box::draw() {
  id<MTLRenderCommandEncoder> enc = encoder();
  if (!enc || !pipeline) return;    // e.g. when printing
  lasttime = lasttime + speed;

  const glm::vec3 x_axis(1,0,0), y_axis(0,1,0), z_axis(0,0,1);
  glm::mat4 m = glm::frustum(-1.f, 1.f, -1.f, 1.f, 2.f, 10000.f);
  m = glm::translate(m, glm::vec3(0, 0, -10));
  m = glm::rotate(m, glm::radians(float(lasttime*1.6)), z_axis);
  m = glm::rotate(m, glm::radians(float(lasttime*4.2)), x_axis);
  m = glm::rotate(m, glm::radians(float(lasttime*2.3)), y_axis);
  m = glm::translate(m, glm::vec3(-1.0f, 1.2f, -1.5f));
  m = glm::scale(m, glm::vec3(float(size)));

  [enc setRenderPipelineState:pipeline];
  [enc setDepthStencilState:depth_state];
  [enc setVertexBuffer:vertex_buffer offset:0 atIndex:0];
  [enc setVertexBytes:&m length:sizeof(m) atIndex:1];
  [enc drawIndexedPrimitives:(wire ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle)
                  indexCount:(wire ? 48 : 36)
                   indexType:MTLIndexTypeUInt16
                 indexBuffer:(wire ? line_buffer : triangle_buffer)
           indexBufferOffset:0];
}

int cube_box::handle(int e) {
  switch (e) {
    case FL_ENTER: cursor(FL_CURSOR_CROSS);   break;
    case FL_LEAVE: cursor(FL_CURSOR_DEFAULT); break;
  }
  return Fl_Mtl_Window::handle(e);
}

// callback for the demo button below the left cube
void show_info_cb(Fl_Widget*, void*) {
  fl_message("This is an example of using FLTK widgets with Metal windows.\n"
             "Fl_Mtl_Window cannot draw FLTK widgets over the scene,\n"
             "so they are placed next to it.");
}

#endif // HAVE_MTL

void exit_cb(Fl_Widget *w = NULL, void *v = NULL) {
  done = 1;
  Fl::hide_all_windows();
}

void stats_cb(Fl_Widget *w = NULL, void *v = NULL) {

#if HAVE_MTL

  // display performance data on stdout and (for Windows!) in a message window

  double runtime = Fl::seconds_since(start);
  char buffer[120];

  snprintf(buffer, sizeof(buffer), "Count =%5d, time = %7.3f sec, fps = %5.2f, requested: %5.2f",
          count, runtime, count / runtime, fps);
  printf("%s\n", buffer);
  fflush(stdout);

  int choice = fl_choice("%s", "E&xit", "&Continue", "&Reset", buffer);
  switch(choice) {
    case 0:                     // exit program, close all windows
      done = 1;
      Fl::hide_all_windows();
      break;
    case 2:                     // reset
      count = -2;
      printf("*** RESET ***\n");
      fflush(stdout);
      break;
    default:                    // continue
      break;
  }
#endif
}

#if HAVE_MTL

void timer_cb(void *data) {
  static Fl_Timestamp last = Fl::now();
  static Fl_Timestamp now;
  count++;
  if (count == 0) {
    start = Fl::now();
    last  = start;
  } else if (count > 0) {
    now = Fl::now();
#if (DEBUG_TIMER)
    double delta = Fl::seconds_since(last);
    if ((delta < d_min || delta > d_max) && count > 1) {
      printf("Count =%5d, delay should be %7.5f but %7.5f is outside [%7.5f .. %7.5f]\n",
             count, delay, delta, d_min, d_max);
      fflush(stdout);
    }
#endif // DEBUG_TIMER
  }

#if (DEBUG_TIMER > 1)
  if (count > 0 && count <= DEBUG_TIMER) { // log the first N iterations
    double runtime = Fl::seconds_since(start);
    printf("Count =%5d, time = %7.3f sec, fps = %5.2f, requested: %5.2f\n",
            count, runtime, count / runtime, fps);
    fflush(stdout);
  }
#endif // (DEBUG_TIMER > 1)

  lt_cube->redraw();
  rt_cube->redraw();
  Fl::repeat_timeout(delay, timer_cb);
  last = Fl::now();
}

#endif // HAVE_MTL

void update_captions() {
  lt_caption->label(lt_cube->wire ? "Cube: wire" : "Cube: flat");
  rt_caption->label(rt_cube->wire ? "Cube: wire" : "Cube: flat");
  lt_caption->parent()->redraw();
}

void speed_cb(Fl_Widget *w, void *) {
  lt_cube->speed = rt_cube->speed = ((Fl_Slider *)w)->value();
}

void size_cb(Fl_Widget *w, void *) {
  lt_cube->size = rt_cube->size = ((Fl_Slider *)w)->value();
}

void flat_cb(Fl_Widget *w, void *) {
  int flat = ((Fl_Light_Button *)w)->value();
  lt_cube->wire = 1 - flat;
  rt_cube->wire = flat;
  update_captions();
}

void wire_cb(Fl_Widget *w, void *) {
  int wire = ((Fl_Light_Button *)w)->value();
  lt_cube->wire = wire;
  rt_cube->wire = 1 - wire;
  update_captions();
}

// print screen demo
void print_cb(Fl_Widget *w, void *data) {
  Fl_Printer printer;
  Fl_Window *win = Fl::first_window();
  if (!win) return;
  if (printer.start_job(1)) return;
  if (printer.start_page()) return;
  printer.scale(0.5, 0.5);
  printer.print_widget(win);
  printer.end_page();
  printer.end_job();
}

// Create a form that allows resizing for A and C (Metal windows) with B fixed size/centered:
//
//      |<--------------------------------------->|<---------------------->|
//      .          lt_cube            center      :       rt_cube          .
//      .            350                100       :         350            .
//      .  |<------------------->|  |<-------->|  |<------------------->|  .
//      ....................................................................
//      :  .......................  ............  .......................  :  __
//      :  :                     :  :          :  :                     :  :
//      :  :          A          :  :    B     :  :          C          :  :     h = 350
//      :  :                     :  :          :  :                     :  :
//      :  :.....................:  :..........:  :.....................:  :  __
//      :..................................................................:  __ MARGIN
//
//      |  |                     |  |          |  |
//     MARGIN                    GAP           GAP

int MENUBAR_H        = 25;    // menubar height - updated by sys menubar
constexpr int MARGIN = 20;    // fixed margin around widgets
constexpr int GAP    = 20;    // fixed gap between widgets

void makeform(const char *name) {
  // Widget's XYWH's
  int form_w = 800 + 2 * MARGIN + 2 * GAP;   // main window width
  int form_h = 415 + MENUBAR_H + 2 * MARGIN; // main window height

  // main window
  form = new Fl_Window(form_w, form_h, name);
  form->callback(exit_cb);
  // menu bar
  Fl_Sys_Menu_Bar *menubar = new Fl_Sys_Menu_Bar(0, 0, form_w, MENUBAR_H);
  menubar->add("File/Print window", FL_COMMAND+'p', print_cb);
  menubar->add("File/Quit",         FL_COMMAND+'q', exit_cb);

  // update menubar height if there is a system menu bar (e.g. on macOS)
  if (menubar->is_global()) {
    MENUBAR_H = 0;
  }

  // Fl_Grid (layout)
  Fl_Grid *grid = new Fl_Grid(0, MENUBAR_H, form_w, form_h - MENUBAR_H);
  grid->layout(7, 4, MARGIN, GAP);
  grid->box(FL_FLAT_BOX);

  // set column and row weights to control resizing behavior
  int cwe[] = { 50, 0, 0, 50}; // column weights
  int rwe[] = { 0, 0, 50, 0, 0, 0, 0}; // row weights
  grid->col_weight(cwe, 4);     // set weights for resizing
  grid->row_weight(rwe, 7);     // set weights for resizing

  // set non-default gaps for special layout purposes and labels
  grid->row_gap(0,  0);         // no gap below wire button
  grid->row_gap(2, 30);         // gap below sliders for labels
  grid->row_gap(3,  0);         // no gap below statisctics button

  grid->row_gap(4,  5);         // gap above captions
  grid->row_gap(5,  5);         // gap above demo button

  // left Metal window
  lt_cube = new cube_box(0, 0, 350, 350);

  // center group
  wire  = new Fl_Radio_Light_Button(    0, 0, 100, 25, "Wire");
  flat  = new Fl_Radio_Light_Button(    0, 0, 100, 25, "Flat");
  speed = new Fl_Slider(FL_VERT_SLIDER, 0, 0,  40, 90, "Speed");
  size  = new Fl_Slider(FL_VERT_SLIDER, 0, 0,  40, 90, "Size");
  stats_button = new Fl_Button(         0, 0, 100, 25, "Statistics");
  stats_button->callback(stats_cb);
  stats_button->tooltip("Display a dialog box with some statistics (fps)\n");
  exit_button = new Fl_Button(          0, 0, 100, 25, "E&xit");
  exit_button->callback(exit_cb);

  // right Metal window
  rt_cube = new cube_box(0, 0, 350, 350);

  lt_caption = new Fl_Box(0, 0, 350, 25, "Cube: flat");
  rt_caption = new Fl_Box(0, 0, 350, 25, "Cube: wire");

  // assign widgets to grid positions (R=row, C=col) and sizes
  // RS=rowspan, CS=colspan: R, C, RS, CS, optional alignment
  grid->widget(lt_cube,      0, 0,  5,  1);
  grid->widget(wire,         0, 1,  1,  2);
  grid->widget(flat,         1, 1,  1,  2);
  grid->widget(speed,        2, 1,  1,  1, FL_GRID_VERTICAL);
  grid->widget(size,         2, 2,  1,  1, FL_GRID_VERTICAL);
  grid->widget(stats_button, 3, 1,  1,  2);
  grid->widget(exit_button,  4, 1,  1,  2);
  grid->widget(rt_cube,      0, 3,  5,  1);

  grid->widget(lt_caption,   5, 0);
  grid->widget(rt_caption,   5, 3);

#if HAVE_MTL
  Fl_Button *info = new Fl_Button(0, 0, 140, 30, "FLTK with Metal");
  info->color(FL_FREE_COLOR);
  info->box(FL_BORDER_BOX);
  info->callback(show_info_cb);
  grid->widget(info, 6, 0, FL_GRID_CENTER);
#endif // HAVE_MTL

  form->end();
  form->resizable(grid);
  form->size_range(form->w(), form->h()); // minimum window size
}

int main(int argc, char **argv) {
  Fl::set_color(FL_FREE_COLOR, 255, 255, 0, 75);
  makeform(argv[0]);

  speed->bounds(6, 0);
  speed->value(lt_cube->speed = rt_cube->speed = 2.0);
  speed->callback(speed_cb);

  size->bounds(4, 0.2);
  size->value(lt_cube->size = rt_cube->size = 2.0);
  size->callback(size_cb);

  flat->value(1);
  flat->callback(flat_cb);
  wire->value(0);
  wire->callback(wire_cb);

  form->label("Metal Cube Demo");
  form->show(argc,argv);
  lt_cube->show();
  rt_cube->show();

  lt_cube->wire  = wire->value();
  rt_cube->wire  = !wire->value();
  lt_cube->size  = rt_cube->size = size->value();
  lt_cube->speed = rt_cube->speed = speed->value();
  update_captions();
  lt_cube->redraw();
  rt_cube->redraw();

#if HAVE_MTL

  // with Metal: use a timer for drawing and measure performance

  form->wait_for_expose();
  Fl::add_timeout(0.1, timer_cb);      // start timer
  int ret = Fl::run();
  return ret;

#else // w/o Metal: no timer, no performance report

  return Fl::run();

#endif
}
