//
// Class Fl_Wayland_Vulkan_Window_Driver for the Fast Light Tool Kit (FLTK).
//
// Copyright 2021-2023 by Bill Spitzak and others.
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

#ifndef FL_WAYLAND_VK_WINDOW_DRIVER_H
#define FL_WAYLAND_VK_WINDOW_DRIVER_H

#include <config.h>
#if HAVE_VK
#include <FL/platform.H>
#include "../../Fl_Vk_Window_Driver.H"
#include <FL/vk.h>

class Fl_Wayland_Vk_Window_Driver : public Fl_Vk_Window_Driver {
  static int explicit_sync;
  bool m_frame_skipped = false;
  int m_current_wld_scale;
  friend Fl_Vk_Window_Driver *Fl_Vk_Window_Driver::newVkWindowDriver(Fl_Vk_Window *);
  Fl_Wayland_Vk_Window_Driver(Fl_Vk_Window *win);
  virtual ~Fl_Wayland_Vk_Window_Driver();
  int get_surface_buffer_scale() const FL_OVERRIDE;
  int mode_(int m, const int *a) FL_OVERRIDE;
  void swap_buffers() FL_OVERRIDE;
  void resize(int is_a_resize, int w, int h) FL_OVERRIDE;
  void make_current_before() FL_OVERRIDE;
  void invalidate() FL_OVERRIDE {}
  int flush_begin() FL_OVERRIDE;
  Fl_Vk_Choice *find(int m, const int *alistp) FL_OVERRIDE;
  void get_list(Fl_Font_Descriptor *fd, int r) FL_OVERRIDE;
  int genlistsize() FL_OVERRIDE;
  void *GetProcAddress(const char *procName) FL_OVERRIDE;
#if !(USE_XFT || FLTK_USE_CAIRO)
  virtual Fl_Font_Descriptor **fontnum_to_fontdescriptor(int fnum) FL_OVERRIDE;
#endif
  std::vector<const char*> get_instance_extensions() FL_OVERRIDE;
  void create_surface() FL_OVERRIDE;
  static void frame_done(void *data, struct wl_callback *cb, uint32_t time);
};

#endif // HAVE_VK

#endif // FL_WAYLAND_VK_WINDOW_DRIVER_H
