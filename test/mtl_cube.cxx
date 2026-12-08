//
// Metal test program for the Fast Light Tool Kit (FLTK).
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

// Define 'HAVE_MTL=1' on the compiler commandline to build this program
// w/o 'config.h' (needs FLTK lib with MTL), for instance like:
//   $ fltk-config --use-vk --compile cube.cxx -DHAVE_MTL=1
// Use '-DHAVE_MTL=0' to build and test w/o OpenMTL support.

#ifndef HAVE_MTL
#include <config.h> // needed only for 'HAVE_MTL'
#endif

// ... or uncomment the next line to test w/o Metal (see also above)
// #undef HAVE_MTL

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

#include <iostream>
// Glocal constants and variables

const double fps      = 60.0;     // desired frame rate (independent of speed slider)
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
Fl_Button *exit_button, *wire, *flat;
cube_box  *lt_cube, *rt_cube;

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

#include <FL/Fl_Mtl_Library.H>
#include <FL/Fl_Mtl_Window.H>
#include <FL/math.h>

#include <glm/glm.hpp>
#define GLM_ENABLE_EXPERIMENTAL 1
#include <glm/gtx/transform.hpp>

struct MVP
{
    glm::mat4x4 model;
    glm::mat4x4 view;
    glm::mat4x4 proj;
};

class cube_box : public Fl_Mtl_Window {

    bool mtl_draw_begin() FL_OVERRIDE
        {
            // clear_rgba = {1.F, 0.F, 0.F, 0.F};
            return Fl_Mtl_Window::mtl_draw_begin();
        }
    void draw() FL_OVERRIDE
        {
            if (!valid)
            {
                valid = true;
                std::cerr << "pixel format name = " << pixel_format_name()
                          << std::endl;
            }
            
        }

    
public:
    double lasttime;
    int wire;
    double size;
    double speed;
    bool valid = false;

    void prepare() FL_OVERRIDE;
    void destroy() FL_OVERRIDE;
    
    cube_box(int x,int y,int w,int h,const char *l=0) : Fl_Mtl_Window(x,y,w,h,l) {
        end();
        mode(FL_RGB | FL_DOUBLE | FL_ALPHA | FL_DEPTH);
        lasttime = 0.0;
    }
};

// clang-format off
struct Vertex
{
    float pos[3];  // 3D position
    uint8_t color[3];  // color
};
    
std::vector<Vertex> vertices = {
    // Front face (blue) - ok
    {{0.0f, 0.0f, 0.0f}, {0, 0, 255}},
    {{1.0f, 0.0f, 0.0f}, {0, 0, 255}},
    {{1.0f, 1.0f, 0.0f}, {0, 0, 255}},
    {{0.0f, 1.0f, 0.0f}, {0, 0, 255}},

    // Back face (cyan) - ok
    {{0.0f, 0.0f, 1.0f}, {0, 255, 255}},
    {{1.0f, 0.0f, 1.0f}, {0, 255, 255}},
    {{1.0f, 1.0f, 1.0f}, {0, 255, 255}},
    {{0.0f, 1.0f, 1.0f}, {0, 255, 255}},

    // Left face (magenta)
    {{0.0f, 0.0f, 0.0f}, {255, 0, 255}},
    {{0.0f, 0.0f, 1.0f}, {255, 0, 255}},
    {{0.0f, 1.0f, 1.0f}, {255, 0, 255}},
    {{0.0f, 1.0f, 0.0f}, {255, 0, 255}},

    // Right face (red)
    {{1.0f, 0.0f, 0.0f}, {255, 0, 0}},
    {{1.0f, 0.0f, 1.0f}, {255, 0, 0}},
    {{1.0f, 1.0f, 1.0f}, {255, 0, 0}},
    {{1.0f, 1.0f, 0.0f}, {255, 0, 0}},

    // Top face (yellow)
    {{0.0f, 1.0f, 0.0f}, {255, 255, 0}},
    {{0.0f, 1.0f, 1.0f}, {255, 255, 0}},
    {{1.0f, 1.0f, 1.0f}, {255, 255, 0}},
    {{1.0f, 1.0f, 0.0f}, {255, 255, 0}},

    // Bottom face (green)
    {{0.0f, 0.0f, 0.0f}, {0, 255, 0}},
    {{0.0f, 0.0f, 1.0f}, {0, 255, 0}},
    {{1.0f, 0.0f, 1.0f}, {0, 255, 0}},
    {{1.0f, 0.0f, 0.0f}, {0, 255, 0}},
};

std::vector<uint16_t> indices = {
    0, 1, 2,  2, 3, 0,        // front
    4, 5, 6,  6, 7, 4,        // back
    8, 9,10, 10,11, 8,        // left
    12,13,14, 14,15,12,       // right
    16,17,18, 18,19,16,       // top
    20,21,22, 22,23,20        // bottom
};

void cube_box::destroy()
{
}

void cube_box::prepare()
{
}


// callback for overlay button (Fl_Button on OpenGL scene)
void show_info_cb(Fl_Widget*, void*) {
  fl_message("This is an example of using FLTK widgets inside Metal windows.\n"
             "Multiple widgets can be added to Fl_Mtl_Windows. They will be\n"
             "rendered as overlays over the scene.");
}

// overlay a button onto an OpenGL window (cube_box)
// but don't change the current group Fl_Group::current()
void overlay_button(cube_box *cube) {
  Fl_Group *curr = Fl_Group::current();
  Fl_Group::current(0);
  Fl_Widget *w = new Fl_Button(10, 10, 120, 30, "FLTK over GL");
  w->color(FL_FREE_COLOR);
  w->box(FL_BORDER_BOX);
  w->callback(show_info_cb);
  cube->add(w);
  Fl_Group::current(curr);
}

#endif // HAVE_MTL

void exit_cb(Fl_Widget *w = NULL, void *v = NULL) {

#if HAVE_MTL

  // display performance data on stdout and (for Windows!) in a message window

  double runtime = Fl::seconds_since(start);
  char buffer[120];

  sprintf(buffer, "Count =%5d, time = %7.3f sec, fps = %5.2f, requested: %5.2f",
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

#else
  done = 1;
  Fl::hide_all_windows();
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
}

void wire_cb(Fl_Widget *w, void *) {
  int wire = ((Fl_Light_Button *)w)->value();
  lt_cube->wire = wire;
  rt_cube->wire = 1 - wire;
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

// Create a form that allows resizing for A and C (MTL windows) with B fixed size/centered:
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

#define MENUBAR_H 25    // menubar height
#define MARGIN    20    // fixed margin around widgets
#define GAP       20    // fixed gap between widgets

void makeform(const char *name) {
  // Widget's XYWH's
  int form_w = 800 + 2 * MARGIN + 2 * GAP;   // main window width
  int form_h = 350 + MENUBAR_H + 2 * MARGIN; // main window height

  // main window
  form = new Fl_Window(form_w, form_h, name);
  form->callback(exit_cb);
  // menu bar
  Fl_Sys_Menu_Bar *menubar = new Fl_Sys_Menu_Bar(0, 0, form_w, MENUBAR_H);
  menubar->add("File/Print window", FL_COMMAND+'p', print_cb);
  menubar->add("File/Quit",         FL_COMMAND+'q', exit_cb);

  // Fl_Grid (layout)
  Fl_Grid *grid = new Fl_Grid(0, MENUBAR_H, form_w, 350 + 2 * MARGIN);
  grid->layout(4, 4, MARGIN, GAP);
  grid->box(FL_FLAT_BOX);

  // set column and row weights to control resizing behavior
  int cwe[] = {50,  0,  0, 50}; // column weights
  int rwe[] = { 0,  0, 50,  0}; // row weights
  grid->col_weight(cwe, 4);     // set weights for resizing
  grid->row_weight(rwe, 4);     // set weights for resizing

  // set non-default gaps for special layout purposes and labels
  grid->row_gap(0,  0);         // no gap below wire button
  grid->row_gap(2, 50);         // gap below sliders for labels

  // left Vk window
  lt_cube = new cube_box(0, 0, 350, 350, "Left Cube");

  // center group
  wire  = new Fl_Radio_Light_Button(    0, 0, 100, 25, "Wire");
  flat  = new Fl_Radio_Light_Button(    0, 0, 100, 25, "Flat");
  speed = new Fl_Slider(FL_VERT_SLIDER, 0, 0,  40, 90, "Speed");
  size  = new Fl_Slider(FL_VERT_SLIDER, 0, 0,  40, 90, "Size");
#if HAVE_MTL
  exit_button = new Fl_Button(          0, 0, 100, 25, "Stats / E&xit");
#else
  exit_button = new Fl_Button(          0, 0, 100, 25, "E&xit");
#endif
  exit_button->callback(exit_cb);
  exit_button->tooltip("Display statistics (fps) and\nchoose to exit or continue\n");

  // right MTL window
  rt_cube = new cube_box(0, 0, 350, 350, "Right Cube");

  // assign widgets to grid positions (R=row, C=col) and sizes
  // RS=rowspan, CS=colspan: R, C, RS, CS, optional alignment
  grid->widget(lt_cube,      0, 0,  4,  1);
  grid->widget(wire,         0, 1,  1,  2);
  grid->widget(flat,         1, 1,  1,  2);
  grid->widget(speed,        2, 1,  1,  1, FL_GRID_VERTICAL);
  grid->widget(size,         2, 2,  1,  1, FL_GRID_VERTICAL);
  grid->widget(exit_button,  3, 1,  1,  2);
  grid->widget(rt_cube,      0, 3,  4,  1);
  grid->layout();

#if HAVE_MTL
  //overlay_button(lt_cube);  // overlay a button onto the Metal window
#endif // HAVE_MTL

  form->end();
  form->resizable(grid);
  form->size_range(form->w(), form->h()); // minimum window size
}

int main(int argc, char **argv) {
  Fl::set_color(FL_FREE_COLOR, 255, 255, 0, 75);
  makeform(argv[0]);

  speed->bounds(60, 0);
  speed->value(lt_cube->speed = 2.0);
  speed->callback(speed_cb);

  size->bounds(4, 0.2);
  size->value(lt_cube->size = 2.0);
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
  lt_cube->size  = size->value();
  lt_cube->speed = speed->value();
  lt_cube->redraw();

  rt_cube->wire  = !wire->value();
  rt_cube->size  = lt_cube->size;
  rt_cube->speed = lt_cube->speed;
  rt_cube->redraw();

#if HAVE_MTL

  // with Metal: use a timer for drawing and measure performance
  form->wait_for_expose();
  Fl::add_timeout(0.1, timer_cb);      // start timer
  int ret = Fl::run();
  return ret;

#else // w/o MTL: no timer, no performance report

  return Fl::run();

#endif
}
