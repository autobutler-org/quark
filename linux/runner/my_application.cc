#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <sys/stat.h>

#include "file_clipboard.h"
#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // The one window, null before the first activation.
  GtkWindow* window;
  // Dart asks it to hide or show the window, and is asked to make room.
  FlMethodChannel* window_channel;
  // Dart asks it to copy a file.
  FlMethodChannel* clipboard_channel;
  // Whether the window stays hidden, as after `--background`.
  gboolean background;
  gboolean had_first_frame;
  // Whether another Quark made room and this process should try again.
  gboolean retry;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Starts Quark without a window (#5578), as the start-at-login entry does.
static const gchar kBackgroundArgument[] = "--background";

// Actions the running Quark offers a second one over D-Bus. The state of
// kStatusAction is whether its window is hidden, and which program it is.
static const gchar kStatusAction[] = "background-status";
static const gchar kMakeRoomAction[] = "make-room";

// Whether this is the quark-de session, which keeps Quark running and starts
// it again whenever it exits.
static gboolean in_quark_session() {
  const gchar* desktops = g_getenv("XDG_CURRENT_DESKTOP");
  g_auto(GStrv) names = g_strsplit(desktops ? desktops : "", ":", -1);
  return g_strv_contains(names, "Quark");
}

// Names the program this process runs, so that another version of it, or the
// same one after an update, has another name. An AppImage is mounted at a new
// place each time, so it is named by its own file.
static gchar* program_identity() {
  g_autofree gchar* path = g_file_read_link("/proc/self/exe", nullptr);
  const gchar* image = g_getenv("APPIMAGE");
  const gchar* mounted = g_getenv("APPDIR");
  // Both are also set in anything another AppImage starts.
  if (path && image && mounted && *mounted && g_str_has_prefix(path, mounted)) {
    g_free(path);
    path = g_strdup(image);
  }
  struct stat info = {};
  if (path) stat(path, &info);
  return g_strdup_printf("%s|%" G_GINT64_FORMAT "|%" G_GINT64_FORMAT,
                         path ? path : "", (gint64)info.st_mtime,
                         (gint64)info.st_size);
}

static void update_status(MyApplication* self) {
  GAction* action =
      g_action_map_lookup_action(G_ACTION_MAP(self), kStatusAction);
  if (action == nullptr) return;
  g_autoptr(GVariant) state = g_action_get_state(action);
  const gchar* program;
  g_variant_get(state, "(b&s)", nullptr, &program);
  g_simple_action_set_state(
      G_SIMPLE_ACTION(action),
      g_variant_new("(bs)", self->background, program));
}

static void hide_window(MyApplication* self) {
  self->background = TRUE;
  gtk_widget_hide(GTK_WIDGET(self->window));
  update_status(self);
}

static void show_window(MyApplication* self) {
  self->background = FALSE;
  // Before the first frame there is nothing to show yet.
  if (self->had_first_frame) gtk_window_present(self->window);
  update_status(self);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  self->had_first_frame = TRUE;
  if (!self->background) show_window(self);
}

// Handles a call from Dart's `LinuxComputerBackground`.
static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(GError) error = nullptr;
  if (g_strcmp0(method, "hide") == 0) {
    hide_window(self);
  } else if (g_strcmp0(method, "show") == 0) {
    show_window(self);
  } else {
    fl_method_call_respond_not_implemented(call, &error);
    return;
  }
  if (!fl_method_call_respond_success(call, nullptr, &error)) {
    g_warning("Failed to answer %s: %s", method, error->message);
  }
}

// Handles a call from Dart's `copyFilesToClipboard`.
static void clipboard_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                                gpointer user_data) {
  g_autoptr(GError) error = nullptr;
  FlValue* list = fl_method_call_get_args(call);
  if (g_strcmp0(fl_method_call_get_name(call), "copyFiles") != 0 ||
      fl_value_get_type(list) != FL_VALUE_TYPE_LIST) {
    fl_method_call_respond_not_implemented(call, &error);
    return;
  }
  const size_t count = fl_value_get_length(list);
  // Borrows the strings from `list`.
  g_autofree const gchar** paths = g_new0(const gchar*, count + 1);
  for (size_t i = 0; i < count; i++) {
    FlValue* path = fl_value_get_list_value(list, i);
    if (fl_value_get_type(path) != FL_VALUE_TYPE_STRING) {
      fl_method_call_respond_not_implemented(call, &error);
      return;
    }
    paths[i] = fl_value_get_string(path);
  }
  g_autoptr(FlValue) copied =
      fl_value_new_bool(copy_files_to_clipboard(paths));
  if (!fl_method_call_respond_success(call, copied, &error)) {
    g_warning("Failed to answer copyFiles: %s", error->message);
  }
}

static void window_destroy_cb(MyApplication* self) { self->window = nullptr; }

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // Opened again while it runs.
  if (self->window != nullptr) {
    show_window(self);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_signal_connect_swapped(window, "destroy", G_CALLBACK(window_destroy_cb),
                           self);

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Quark");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Quark");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "org.autobutler.quark/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_method_cb, self, nullptr);
  self->clipboard_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "org.autobutler.quark/clipboard", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->clipboard_channel,
                                            clipboard_method_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Asks the Quark that is running to exit when it is another program than this
// one and has no window open, so that opening a new version is not answered by
// the old one. Answers whether it is gone.
static gboolean replace_running(GApplication* application) {
  GActionGroup* running = G_ACTION_GROUP(application);
  g_autoptr(GVariant) state =
      g_action_group_get_action_state(running, kStatusAction);
  if (state == nullptr ||
      !g_variant_is_of_type(state, G_VARIANT_TYPE("(bs)"))) {
    return FALSE;
  }
  gboolean hidden;
  const gchar* program;
  g_variant_get(state, "(b&s)", &hidden, &program);
  g_autofree gchar* own = program_identity();
  if (!hidden || g_strcmp0(program, own) == 0) return FALSE;

  g_action_group_activate_action(running, kMakeRoomAction, nullptr);
  GDBusConnection* bus = g_application_get_dbus_connection(application);
  // Ten seconds, for uploads to be let go of.
  for (int i = 0; i < 100; i++) {
    g_autoptr(GVariant) answer = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "NameHasOwner",
        g_variant_new("(s)", g_application_get_application_id(application)),
        G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, nullptr);
    gboolean owned = TRUE;
    if (answer != nullptr) g_variant_get(answer, "(b)", &owned);
    if (!owned) return TRUE;
    g_usleep(100 * 1000);
  }
  return FALSE;
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  self->background = g_strv_contains(self->dart_entrypoint_arguments,
                                     kBackgroundArgument);
  // The session runs Quark itself.
  if (self->background && in_quark_session()) {
    *exit_status = 0;
    return TRUE;
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  *exit_status = 0;
  if (g_application_get_is_remote(application)) {
    // Started at login, but already running.
    if (self->background) return TRUE;
    self->retry = replace_running(application);
    if (self->retry) return TRUE;
  }
  g_application_activate(application);

  return TRUE;
}

static gboolean quit_cb(gpointer user_data) {
  g_application_quit(G_APPLICATION(user_data));
  return G_SOURCE_REMOVE;
}

// Exits for another version of Quark, unless a window was opened meanwhile.
// Dart does it, since it has a notice to take back, and is given three seconds.
static void make_room_cb(MyApplication* self) {
  if (!self->background) return;
  if (self->window_channel != nullptr) {
    fl_method_channel_invoke_method(self->window_channel, "makeRoom", nullptr,
                                    nullptr, nullptr, nullptr);
  }
  g_timeout_add_seconds(3, quit_cb, self);
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  g_autofree gchar* program = program_identity();
  g_autoptr(GSimpleAction) status = g_simple_action_new_stateful(
      kStatusAction, nullptr,
      g_variant_new("(bs)", MY_APPLICATION(application)->background, program));
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(status));
  g_autoptr(GSimpleAction) make_room =
      g_simple_action_new(kMakeRoomAction, nullptr);
  g_signal_connect_swapped(make_room, "activate", G_CALLBACK(make_room_cb),
                           application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(make_room));
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  g_clear_object(&self->clipboard_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // Opening Quark again shows the one that is running (#5578). Not in the
  // quark-de session, which takes an exit for a crash, nor in a debug build,
  // which would show the installed app.
  GApplicationFlags flags = G_APPLICATION_NON_UNIQUE;
#ifdef NDEBUG
  // The name for no flags depends on the version of GLib.
  if (!in_quark_session()) flags = static_cast<GApplicationFlags>(0);
#endif

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}

gboolean my_application_should_retry(MyApplication* self) {
  return self->retry;
}
