#if defined(__linux__)
#include "include/desktop_services.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdlib.h>

/* Unity tracks the unique sender name until it leaves the bus. Keep a private connection
 * across updates and release it with the desktop session. GIO is optional on Linux. */
typedef struct {
  void *(*g_dbus_connection_new_for_address_sync)(const char *, unsigned, void *, void *, void **);
  int (*g_dbus_connection_is_closed)(void *);
  int (*g_dbus_connection_emit_signal)(void *, const char *, const char *, const char *,
                                       const char *, void *, void **);
  int (*g_dbus_connection_close_sync)(void *, void *, void **);
  int (*g_dbus_connection_flush_sync)(void *, void *, void **);
  void *(*g_variant_new_parsed)(const char *, ...);
  void (*g_object_unref)(void *);
} BusFunctions;

static BusFunctions gio;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;
static bool available;

static void load_bus(void) {
  void *library = dlopen("libgio-2.0.so.0", RTLD_LOCAL | RTLD_LAZY);
  if (!library) return;
#define LOAD(name) if (!(gio.name = dlsym(library, #name))) return
  LOAD(g_dbus_connection_new_for_address_sync);
  LOAD(g_dbus_connection_is_closed);
  LOAD(g_dbus_connection_emit_signal);
  LOAD(g_dbus_connection_close_sync);
  LOAD(g_dbus_connection_flush_sync);
  LOAD(g_variant_new_parsed);
  LOAD(g_object_unref);
#undef LOAD
  available = true;
}

uintptr_t serena_badge_update(uintptr_t handle, const char *uri, int64_t count, int visible) {
  void *bus = (void *)handle;
  if (!bus) {
    const char *address = getenv("DBUS_SESSION_BUS_ADDRESS");
    if (!address || !*address || !uri) return 0;
    pthread_once(&load_once, load_bus);
    if (!available) return 0;
    enum { AUTHENTICATION_CLIENT = 1, MESSAGE_BUS_CONNECTION = 8 };
    bus = gio.g_dbus_connection_new_for_address_sync(
      address, AUTHENTICATION_CLIENT | MESSAGE_BUS_CONNECTION, NULL, NULL, NULL);
    if (!bus) return 0;
  }
  /* The format string is fixed. User values are always typed GVariant arguments. */
  void *body = gio.g_variant_new_parsed("(%s, {'count': <%x>, 'count-visible': <%b>})",
                                        uri, count, visible);
  if (!gio.g_dbus_connection_emit_signal(bus, NULL, "/com/canonical/Unity/LauncherEntry",
                                          "com.canonical.Unity.LauncherEntry", "Update",
                                          body, NULL) || gio.g_dbus_connection_is_closed(bus)) {
    gio.g_object_unref(bus);
    return 0;
  }
  return (uintptr_t)bus;
}

void serena_badge_close(uintptr_t handle) {
  if (!handle) return;
  void *bus = (void *)handle;
  gio.g_dbus_connection_flush_sync(bus, NULL, NULL);
  gio.g_dbus_connection_close_sync(bus, NULL, NULL);
  gio.g_object_unref(bus);
}
#endif
