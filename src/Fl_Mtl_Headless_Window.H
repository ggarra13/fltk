//
// Fl_Mtl_Headless_Window -- CLI / offscreen Metal rendering for FLTK.
//
// Pure convenience: equivalent to `Fl_Mtl_Window win(W, H, l); win.headless(true);`
//
//   Fl_Mtl_Headless_Window win(1920, 1080);
//   win.render_offscreen();
//   Fl_RGB_Image* img = win.capture_rectangle(0, 0, win.pixel_w(), win.pixel_h());
//
#ifndef Fl_Mtl_Headless_Window_H
#define Fl_Mtl_Headless_Window_H

#include <FL/Fl_Mtl_Window.H>

class FL_EXPORT Fl_Mtl_Headless_Window : public Fl_Mtl_Window {
public:
  Fl_Mtl_Headless_Window(int W, int H, const char* l = 0) : Fl_Mtl_Window(W, H, l) {
    headless(true);
  }
  Fl_Mtl_Headless_Window(int X, int Y, int W, int H, const char* l = 0)
    : Fl_Mtl_Window(X, Y, W, H, l) {
    headless(true);
  }
};

#endif // Fl_Mtl_Headless_Window_H
