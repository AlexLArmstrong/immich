#include "web_auth.h"

#include <webkit2/webkit2.h>

#include <utility>

static constexpr char kWebAuthChannel[] = "app.alextran.immich/linux_web_auth";

typedef struct {
  FlMethodCall* method_call;
  gchar* callback_prefix;
  GtkWidget* window;
  gboolean answered;
} AuthSession;

static void auth_session_answer(AuthSession* session,
                                FlMethodResponse* response) {
  if (session->answered) {
    return;
  }
  session->answered = TRUE;
  fl_method_call_respond(session->method_call, response, nullptr);
}

static void auth_session_free(gpointer data) {
  AuthSession* session = static_cast<AuthSession*>(data);
  g_object_unref(session->method_call);
  g_free(session->callback_prefix);
  g_free(session);
}

// The callback URL ends the sign-in: answer with it and close the window,
// which does not then count as a cancel.
static gboolean auth_session_finish_if_callback(AuthSession* session,
                                                const gchar* uri) {
  if (uri == nullptr || !g_str_has_prefix(uri, session->callback_prefix)) {
    return FALSE;
  }
  g_autoptr(FlValue) result = fl_value_new_string(uri);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  auth_session_answer(session, response);
  gtk_widget_destroy(session->window);
  return TRUE;
}

static gboolean decide_policy_cb(WebKitWebView* web_view,
                                 WebKitPolicyDecision* decision,
                                 WebKitPolicyDecisionType type,
                                 gpointer user_data) {
  if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION &&
      type != WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
    return FALSE;
  }
  WebKitNavigationAction* action = webkit_navigation_policy_decision_get_navigation_action(
      WEBKIT_NAVIGATION_POLICY_DECISION(decision));
  WebKitURIRequest* request = webkit_navigation_action_get_request(action);
  AuthSession* session = static_cast<AuthSession*>(user_data);
  const gchar* uri = webkit_uri_request_get_uri(request);
  if (uri == nullptr || !g_str_has_prefix(uri, session->callback_prefix)) {
    return FALSE;
  }
  webkit_policy_decision_ignore(decision);
  // Destroying the window from inside this signal would free the view in use.
  g_object_ref(session->window);
  g_idle_add_full(
      G_PRIORITY_DEFAULT,
      [](gpointer data) -> gboolean {
        auto* pending = static_cast<std::pair<AuthSession*, gchar*>*>(data);
        auth_session_finish_if_callback(pending->first, pending->second);
        g_object_unref(pending->first->window);
        g_free(pending->second);
        delete pending;
        return G_SOURCE_REMOVE;
      },
      new std::pair<AuthSession*, gchar*>(session, g_strdup(uri)), nullptr);
  return TRUE;
}

static void window_destroy_cb(GtkWidget* window, gpointer user_data) {
  AuthSession* session = static_cast<AuthSession*>(user_data);
  g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
      fl_method_error_response_new("CANCELED", "User canceled", nullptr));
  auth_session_answer(session, response);
}

static void authenticate(FlMethodCall* method_call, GtkWindow* parent) {
  FlValue* args = fl_method_call_get_args(method_call);
  FlValue* url = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                     ? fl_value_lookup_string(args, "url")
                     : nullptr;
  FlValue* scheme =
      args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
          ? fl_value_lookup_string(args, "callbackUrlScheme")
          : nullptr;
  if (url == nullptr || scheme == nullptr ||
      fl_value_get_type(url) != FL_VALUE_TYPE_STRING ||
      fl_value_get_type(scheme) != FL_VALUE_TYPE_STRING) {
    fl_method_call_respond_error(method_call, "INVALID_ARGUMENTS",
                                 "url and callbackUrlScheme are required",
                                 nullptr, nullptr);
    return;
  }

  AuthSession* session = g_new0(AuthSession, 1);
  session->method_call = FL_METHOD_CALL(g_object_ref(method_call));
  session->callback_prefix =
      g_strconcat(fl_value_get_string(scheme), ":", nullptr);

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  session->window = window;
  gtk_window_set_title(GTK_WINDOW(window), "Immich");
  gtk_window_set_default_size(GTK_WINDOW(window), 900, 720);
  if (parent != nullptr) {
    gtk_window_set_transient_for(GTK_WINDOW(window), parent);
    gtk_window_set_modal(GTK_WINDOW(window), TRUE);
    gtk_window_set_destroy_with_parent(GTK_WINDOW(window), TRUE);
  }

  GtkWidget* web_view = webkit_web_view_new();
  g_signal_connect(web_view, "decide-policy", G_CALLBACK(decide_policy_cb),
                   session);
  // The session lives as long as the window object, which a pending callback
  // keeps alive.
  g_object_set_data_full(G_OBJECT(window), "auth-session", session,
                         auth_session_free);
  g_signal_connect(window, "destroy", G_CALLBACK(window_destroy_cb), session);
  gtk_container_add(GTK_CONTAINER(window), web_view);
  gtk_widget_show_all(window);
  webkit_web_view_load_uri(WEBKIT_WEB_VIEW(web_view),
                           fl_value_get_string(url));
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* method_call,
                           gpointer user_data) {
  if (g_strcmp0(fl_method_call_get_name(method_call), "authenticate") == 0) {
    authenticate(method_call, GTK_WINDOW(user_data));
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

FlMethodChannel* web_auth_channel_new(FlBinaryMessenger* messenger,
                                      GtkWindow* parent) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, kWebAuthChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_call_cb, parent,
                                            nullptr);
  return channel;
}
