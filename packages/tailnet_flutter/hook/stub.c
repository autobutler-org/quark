/* cspell:words stdlib strdup tsnetbridge */
/*
 * Stand-in for hosts without the embedded tailnet node (macOS and Windows).
 * The Dart side never calls these there. They exist so those builds can link.
 * Kept out of cmd/tsnetbridge: cgo would otherwise link it beside the real
 * exports and fail with duplicate symbols.
 */
#include <stdlib.h>
#include <string.h>

#ifdef _MSC_VER
/* A DLL exports nothing on its own, and strdup is only deprecated by name. */
#pragma warning(disable : 4996)
#pragma comment(linker, "/EXPORT:tailnet_start")
#pragma comment(linker, "/EXPORT:tailnet_start_background")
#pragma comment(linker, "/EXPORT:tailnet_stop")
#pragma comment(linker, "/EXPORT:tailnet_stop_background")
#pragma comment(linker, "/EXPORT:tailnet_status")
#pragma comment(linker, "/EXPORT:tailnet_token")
#pragma comment(linker, "/EXPORT:tailnet_peer_status")
#pragma comment(linker, "/EXPORT:tailnet_ping")
#pragma comment(linker, "/EXPORT:tailnet_free")
#endif

int tailnet_start(const char *state_dir, const char *control_url,
                      const char *auth_key, const char *hostname,
                      const char *upstream, const char *cert_sha256) {
  (void)state_dir;
  (void)control_url;
  (void)auth_key;
  (void)hostname;
  (void)upstream;
  (void)cert_sha256;
  return -1;
}

int tailnet_start_background(const char *state_dir, const char *control_url,
                             const char *auth_key, const char *hostname,
                             const char *upstream, const char *cert_sha256) {
  return tailnet_start(state_dir, control_url, auth_key, hostname, upstream,
                       cert_sha256);
}

void tailnet_stop(void) {}

void tailnet_stop_background(void) {}

char *tailnet_status(void) {
  const char *s =
      "{\"state\":\"Stopped\",\"tailnetIPs\":[],\"port\":0,\"error\":\"\"}";
  return strdup(s);
}

char *tailnet_token(void) { return strdup(""); }

char *tailnet_peer_status(void) {
  const char *s = "{\"state\":\"Stopped\",\"upstream\":null,\"network\":null,"
                  "\"pathChanges\":[],\"requests\":[]}";
  return strdup(s);
}

char *tailnet_ping(int count) {
  (void)count;
  const char *s = "{\"tunnel\":null,\"tcp\":{\"sent\":0,\"received\":0,"
                  "\"minMs\":0,\"avgMs\":0,\"error\":\"no node\"}}";
  return strdup(s);
}

void tailnet_free(void *p) { free(p); }
