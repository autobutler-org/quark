#include "file_clipboard.h"

#include <string.h>

// What a paste can ask for: a list of files, or the form GNOME's file manager
// reads, whose first line says the file is copied and not moved.
enum { kUriList, kCopiedFiles };

// Never the path as text: a paste would take the text and not the file.
static const GtkTargetEntry kTargets[] = {
    {const_cast<gchar*>("text/uri-list"), 0, kUriList},
    {const_cast<gchar*>("x-special/gnome-copied-files"), 0, kCopiedFiles},
};

static void get_files_cb(GtkClipboard* clipboard, GtkSelectionData* data,
                         guint info, gpointer user_data) {
  gchar** uris = static_cast<gchar**>(user_data);
  if (info == kUriList) {
    gtk_selection_data_set_uris(data, uris);
    return;
  }
  g_autofree gchar* list = g_strjoinv("\n", uris);
  g_autofree gchar* copied = g_strdup_printf("copy\n%s", list);
  gtk_selection_data_set(data, gtk_selection_data_get_target(data), 8,
                         reinterpret_cast<const guchar*>(copied),
                         strlen(copied));
}

static void clear_files_cb(GtkClipboard* clipboard, gpointer user_data) {
  g_strfreev(static_cast<gchar**>(user_data));
}

gboolean copy_files_to_clipboard(const gchar* const* paths) {
  const guint count = g_strv_length(const_cast<gchar**>(paths));
  if (count == 0) return FALSE;
  g_auto(GStrv) uris = g_new0(gchar*, count + 1);
  for (guint i = 0; i < count; i++) {
    g_autoptr(GError) error = nullptr;
    uris[i] = g_filename_to_uri(paths[i], nullptr, &error);
    if (uris[i] == nullptr) {
      g_warning("Failed to copy a file: %s", error->message);
      return FALSE;
    }
  }
  if (!gtk_clipboard_set_with_data(gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
                                   kTargets, G_N_ELEMENTS(kTargets),
                                   get_files_cb, clear_files_cb, uris)) {
    return FALSE;
  }
  // The clipboard has them now, until clear_files_cb.
  uris = nullptr;
  return TRUE;
}
