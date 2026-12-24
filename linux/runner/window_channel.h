// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZCORE_WINDOW_CHANNEL_H_
#define EZCORE_WINDOW_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

/* Answers ezcore/window: keepAwake, isFullScreen and setFullScreen act on
 * [window], which holds [view]. */
void ezcore_window_channel_setup(GtkWindow* window, FlView* view);

#endif  // EZCORE_WINDOW_CHANNEL_H_
