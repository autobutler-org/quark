#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();

/**
 * my_application_should_retry:
 *
 * Returns: whether another version of Quark made room for this one, so that a
 * new #MyApplication should be run.
 */
gboolean my_application_should_retry(MyApplication* self);

#endif  // FLUTTER_MY_APPLICATION_H_
