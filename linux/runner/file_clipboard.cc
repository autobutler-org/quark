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

static void get_file_cb(GtkClipboard* clipboard, GtkSelectionData* data,
                        guint info, gpointer user_data) {
  gchar* uri = static_cast<gchar*>(user_data);
  if (info == kUriList) {
    gchar* uris[] = {uri, nullptr};
    gtk_selection_data_set_uris(data, uris);
    return;
  }
  g_autofree gchar* copied = g_strdup_printf("copy\n%s", uri);
  gtk_selection_data_set(data, gtk_selection_data_get_target(data), 8,
                         reinterpret_cast<const guchar*>(copied),
                         strlen(copied));
}

static void clear_file_cb(GtkClipboard* clipboard, gpointer user_data) {
  g_free(user_data);
}

gboolean copy_file_to_clipboard(const gchar* path) {
  g_autoptr(GError) error = nullptr;
  gchar* uri = g_filename_to_uri(path, nullptr, &error);
  if (uri == nullptr) {
    g_warning("Failed to copy a file: %s", error->message);
    return FALSE;
  }
  if (!gtk_clipboard_set_with_data(gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
                                   kTargets, G_N_ELEMENTS(kTargets),
                                   get_file_cb, clear_file_cb, uri)) {
    g_free(uri);
    return FALSE;
  }
  return TRUE;
}
