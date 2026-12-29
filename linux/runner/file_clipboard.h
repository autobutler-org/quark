#ifndef RUNNER_FILE_CLIPBOARD_H_
#define RUNNER_FILE_CLIPBOARD_H_

#include <gtk/gtk.h>

// Puts the file at the absolute `path` on the clipboard as a file manager does,
// so that it can be pasted into an email or a chat. False when it could not.
gboolean copy_file_to_clipboard(const gchar* path);

#endif  // RUNNER_FILE_CLIPBOARD_H_
