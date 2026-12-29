#ifndef RUNNER_FILE_CLIPBOARD_H_
#define RUNNER_FILE_CLIPBOARD_H_

#include <gtk/gtk.h>

// Puts the files at the absolute `paths`, a null-terminated list, on the
// clipboard as a file manager does, so that they can be pasted into an email or
// a chat. False when it could not, or when there are none.
gboolean copy_files_to_clipboard(const gchar* const* paths);

#endif  // RUNNER_FILE_CLIPBOARD_H_
