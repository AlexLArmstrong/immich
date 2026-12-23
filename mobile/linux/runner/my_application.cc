#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "web_auth.h"

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  // Files opened with the app ("Open with" or the command line) that Dart has not taken yet.
  GPtrArray* opened_files;
  FlMethodChannel* open_channel;
  // Dart hides the window to finish a backup after it was closed.
  FlMethodChannel* window_channel;
  FlMethodChannel* web_auth_channel;
  // Started with --background (at login): the window stays hidden until the app is opened.
  gboolean launched_hidden;
  gboolean hidden;
};

static constexpr char kOpenChannel[] = "app.alextran.immich/linux_open";
static constexpr char kWindowChannel[] = "app.alextran.immich/linux_window";

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (!self->hidden) {
    gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  }
}

// Dart takes the files with "takeOpenedFiles", at startup and whenever "filesOpened" tells it there are new ones.
static void open_channel_method_cb(FlMethodChannel* channel,
                                   FlMethodCall* method_call,
                                   gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(fl_method_call_get_name(method_call), "takeOpenedFiles") ==
      0) {
    g_autoptr(FlValue) files = fl_value_new_list();
    for (guint i = 0; i < self->opened_files->len; i++) {
      fl_value_append_take(
          files, fl_value_new_string(static_cast<const gchar*>(
                     g_ptr_array_index(self->opened_files, i))));
    }
    g_ptr_array_set_size(self->opened_files, 0);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(files));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

// Closing the window asks Dart whether to quit. To finish a backup first, it
// keeps the app running and calls "hide" instead, and "quit" once it is done.
static void window_channel_method_cb(FlMethodChannel* channel,
                                     FlMethodCall* method_call,
                                     gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "hide") == 0) {
    self->hidden = TRUE;
    gtk_widget_hide(GTK_WIDGET(self->window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "launchedHidden") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(self->launched_hidden);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "quit") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    g_application_quit(G_APPLICATION(self));
    return;
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

static void create_window(MyApplication* self) {
  GApplication* application = G_APPLICATION(self);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;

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
    gtk_header_bar_set_title(header_bar, "Immich");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Immich");
  }

  gtk_window_set_default_size(window, 1280, 720);
  // Matches the desktop file, so docks and phone shells show the right name and icon.
  gtk_window_set_icon_name(window, APPLICATION_ID);

  g_autoptr(FlDartProject) project = fl_dart_project_new();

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
  self->open_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), kOpenChannel,
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->open_channel, open_channel_method_cb, self, nullptr);

  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), kWindowChannel,
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_channel_method_cb, self, nullptr);

  self->web_auth_channel = web_auth_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), window);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::activate. A second launch activates the running
// instance, which then just comes to the front, also when it was finishing a
// backup with its window hidden.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window == nullptr) {
    create_window(self);
    return;
  }
  if (self->hidden) {
    self->hidden = FALSE;
    fl_method_channel_invoke_method(self->window_channel, "shown", nullptr,
                                    nullptr, nullptr, nullptr);
  }
  gtk_window_present(self->window);
}

// Implements GApplication::handle_local_options. With --background, an
// instance that is already running is left alone, and a new one starts hidden.
static gint my_application_handle_local_options(GApplication* application,
                                                GVariantDict* options) {
  MyApplication* self = MY_APPLICATION(application);
  if (!g_variant_dict_contains(options, "background")) {
    return -1;
  }
  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    return 1;
  }
  if (g_application_get_is_remote(application)) {
    return 0;
  }
  self->launched_hidden = TRUE;
  self->hidden = TRUE;
  return -1;
}

// Implements GApplication::open, for files passed on the command line or
// with "Open with", also to an instance that is already running.
static void my_application_open(GApplication* application, GFile** files,
                                gint n_files, const gchar* hint) {
  MyApplication* self = MY_APPLICATION(application);
  for (gint i = 0; i < n_files; i++) {
    gchar* path = g_file_get_path(files[i]);
    if (path != nullptr) {
      g_ptr_array_add(self->opened_files, path);
    }
  }
  my_application_activate(application);
  if (self->open_channel != nullptr) {
    fl_method_channel_invoke_method(self->open_channel, "filesOpened", nullptr,
                                    nullptr, nullptr, nullptr);
  }
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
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
  g_clear_pointer(&self->opened_files, g_ptr_array_unref);
  g_clear_object(&self->open_channel);
  g_clear_object(&self->window_channel);
  g_clear_object(&self->web_auth_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->handle_local_options =
      my_application_handle_local_options;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->opened_files = g_ptr_array_new_with_free_func(g_free);
  g_application_add_main_option(
      G_APPLICATION(self), "background", 0, G_OPTION_FLAG_NONE,
      G_OPTION_ARG_NONE, "Start without a window and back up new photos",
      nullptr);
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_HANDLES_OPEN, nullptr));
}
