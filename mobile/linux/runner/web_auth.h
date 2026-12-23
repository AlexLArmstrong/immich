#ifndef RUNNER_WEB_AUTH_H_
#define RUNNER_WEB_AUTH_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Serves "authenticate" on the "app.alextran.immich/linux_web_auth" channel:
// opens the sign-in page in a WebKitGTK window over the app's window and
// answers with the URL of the first navigation to the callback scheme, or a
// CANCELED error when the window is closed first. It is the Linux counterpart
// of the browser tab Android and iOS sign in with.
FlMethodChannel* web_auth_channel_new(FlBinaryMessenger* messenger,
                                      GtkWindow* parent);

#endif  // RUNNER_WEB_AUTH_H_
