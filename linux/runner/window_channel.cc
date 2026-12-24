// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#include "window_channel.h"

#include <cstring>

namespace {

constexpr char kReason[] = "A game is running";
constexpr char kSaverName[] = "org.freedesktop.ScreenSaver";
constexpr char kSaverPath[] = "/org/freedesktop/ScreenSaver";

struct WindowChannel {
  GtkWindow* window;
  FlMethodChannel* channel;
  bool awake;       // what the player asked for last
  guint gtk_cookie;    // held through GTK (GNOME, Xfce, a sandbox portal)
  guint saver_cookie;  // held through the screen saver service (KDE, hypridle)
};

void release_saver(guint cookie) {
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  if (bus == nullptr) return;
  g_dbus_connection_call(bus, kSaverName, kSaverPath, kSaverName, "UnInhibit",
                         g_variant_new("(u)", cookie), nullptr,
                         G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
}

void saver_answered(GObject* bus, GAsyncResult* answer, gpointer data) {
  auto* self = static_cast<WindowChannel*>(data);
  // A desktop without the service answers with an error: nothing to hold.
  g_autoptr(GVariant) value = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(bus), answer, nullptr);
  if (value == nullptr) return;
  guint cookie = 0;
  g_variant_get(value, "(u)", &cookie);
  if (self->awake && self->saver_cookie == 0) {
    self->saver_cookie = cookie;
  } else {
    release_saver(cookie);
  }
}

void keep_awake(WindowChannel* self, bool on) {
  if (self->awake == on) return;
  self->awake = on;
  GtkApplication* app = gtk_window_get_application(self->window);
  if (!on) {
    if (self->gtk_cookie != 0) {
      gtk_application_uninhibit(app, self->gtk_cookie);
      self->gtk_cookie = 0;
    }
    if (self->saver_cookie != 0) {
      release_saver(self->saver_cookie);
      self->saver_cookie = 0;
    }
    return;
  }
  self->gtk_cookie = gtk_application_inhibit(
      app, self->window, GTK_APPLICATION_INHIBIT_IDLE, kReason);
  if (self->gtk_cookie != 0) return;
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  if (bus == nullptr) return;
  // The hold ends with this program's connection, so a crash leaves none.
  g_dbus_connection_call(bus, kSaverName, kSaverPath, kSaverName, "Inhibit",
                         g_variant_new("(ss)", "ezCORE", kReason),
                         G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, -1,
                         nullptr, saver_answered, self);
}

bool is_full_screen(WindowChannel* self) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  return window != nullptr &&
         (gdk_window_get_state(window) & GDK_WINDOW_STATE_FULLSCREEN) != 0;
}

void on_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* self = static_cast<WindowChannel*>(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  const bool on = args != nullptr &&
                  fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                  fl_value_get_bool(args);
  if (strcmp(method, "keepAwake") == 0) {
    keep_awake(self, on);
  } else if (strcmp(method, "setFullScreen") == 0) {
    if (on) {
      gtk_window_fullscreen(self->window);
    } else {
      gtk_window_unfullscreen(self->window);
    }
  } else if (strcmp(method, "isFullScreen") == 0) {
    g_autoptr(FlValue) value = fl_value_new_bool(is_full_screen(self));
    fl_method_call_respond_success(call, value, nullptr);
    return;
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

}  // namespace

void ezcore_window_channel_setup(GtkWindow* window, FlView* view) {
  // One window for the life of the program, so this is never freed.
  static WindowChannel self = {};
  self.window = window;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self.channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "ezcore/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self.channel, on_call, &self,
                                            nullptr);
}
