#include "my_application.h"

int main(int argc, char** argv) {
  int status;
  gboolean retry;
  do {
    g_autoptr(MyApplication) app = my_application_new();
    status = g_application_run(G_APPLICATION(app), argc, argv);
    retry = my_application_should_retry(app);
  } while (retry);
  return status;
}
