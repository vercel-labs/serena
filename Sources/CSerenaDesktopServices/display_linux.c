#if defined(__linux__)
#include "include/display_observer.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

typedef void (*SignalHandler)(void *, const char *, const char *, const char *, const char *,
                              void *, void *);

/* Optional GIO. Isolate the settings subscriptions on a private thread-default main
 * context so neither SDL nor an embedded toolkit has to dispatch these signals. */
typedef struct {
  void *(*g_settings_schema_source_get_default)(void);
  void *(*g_settings_schema_source_lookup)(void *, const char *, int);
  int (*g_settings_schema_has_key)(void *, const char *);
  void (*g_settings_schema_unref)(void *);
  void *(*g_settings_new_full)(void *, void *, const char *);
  int (*g_settings_get_boolean)(void *, const char *);
  char *(*g_settings_get_string)(void *, const char *);
  void (*g_free)(void *);
  void (*g_object_unref)(void *);
  unsigned long (*g_signal_connect_data)(void *, const char *, void (*)(void), void *,
                                         void (*)(void *, void *), unsigned);
  void (*g_signal_handler_disconnect)(void *, unsigned long);
  void *(*g_main_context_new)(void);
  void (*g_main_context_push_thread_default)(void *);
  void (*g_main_context_pop_thread_default)(void *);
  int (*g_main_context_iteration)(void *, int);
  void (*g_main_context_wakeup)(void *);
  void (*g_main_context_unref)(void *);
  void *(*g_cancellable_new)(void);
  void (*g_cancellable_cancel)(void *);
  void *(*g_dbus_connection_new_for_address_sync)(const char *, unsigned, void *, void *, void **);
  unsigned (*g_dbus_connection_signal_subscribe)(
      void *, const char *, const char *, const char *, const char *, const char *, unsigned,
      SignalHandler, void *, void (*)(void *));
  void (*g_dbus_connection_signal_unsubscribe)(void *, unsigned);
  const char *(*g_variant_get_type_string)(void *);
  void *(*g_variant_get_child_value)(void *, size_t);
  int (*g_variant_get_boolean)(void *);
  int (*g_variant_lookup)(void *, const char *, const char *, ...);
  void (*g_variant_unref)(void *);
} SettingsFunctions;

static SettingsFunctions gio;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;
static bool available;

static void load_settings(void) {
  /* GLib retains registered types and a shared D-Bus worker for the process lifetime. */
  void *lib = dlopen("libgio-2.0.so.0", RTLD_LOCAL | RTLD_LAZY);
  if (!lib) return;
#define LOAD(name) if (!(gio.name = dlsym(lib, #name))) return
  LOAD(g_settings_schema_source_get_default);
  LOAD(g_settings_schema_source_lookup);
  LOAD(g_settings_schema_has_key);
  LOAD(g_settings_schema_unref);
  LOAD(g_settings_new_full);
  LOAD(g_settings_get_boolean);
  LOAD(g_settings_get_string);
  LOAD(g_free);
  LOAD(g_object_unref);
  LOAD(g_signal_connect_data);
  LOAD(g_signal_handler_disconnect);
  LOAD(g_main_context_new);
  LOAD(g_main_context_push_thread_default);
  LOAD(g_main_context_pop_thread_default);
  LOAD(g_main_context_iteration);
  LOAD(g_main_context_wakeup);
  LOAD(g_main_context_unref);
  LOAD(g_cancellable_new);
  LOAD(g_cancellable_cancel);
  LOAD(g_dbus_connection_new_for_address_sync);
  LOAD(g_dbus_connection_signal_subscribe);
  LOAD(g_dbus_connection_signal_unsubscribe);
  LOAD(g_variant_get_type_string);
  LOAD(g_variant_get_child_value);
  LOAD(g_variant_get_boolean);
  LOAD(g_variant_lookup);
  LOAD(g_variant_unref);
#undef LOAD
  available = true;
}

typedef struct {
  void *schema;
  void *settings;
  unsigned long handler;
} Group;

typedef struct {
  Group ui, accessibility, apps;
  void *context;
  void *cancellable;
  bool displayOff;
  unsigned subscriptions; /* listener-thread context owns registration and destruction */
  pthread_t thread;
  atomic_bool stopped;
  uintptr_t token;
  SerenaDisplayChanged changed;
  int report_initial;
  int dispose_on_exit; /* accessed only by the listener thread */
  SerenaDisplayOptions previous;
} Observer;

static bool has_key(Group g, const char *key) {
  return g.settings && gio.g_settings_schema_has_key(g.schema, key);
}

static bool flag(Group g, const char *key, bool fallback) {
  return has_key(g, key) ? gio.g_settings_get_boolean(g.settings, key) != 0 : fallback;
}

static uint32_t accent(Group ui) {
  if (!has_key(ui, "accent-color")) return 0;
  char *value = gio.g_settings_get_string(ui.settings, "accent-color");
  if (!value) return 0;
  const char *names[] = {"blue", "teal", "green", "yellow", "orange",
                         "red", "pink", "purple", "slate"};
  const uint32_t colors[] = {0x3584e4, 0x2190a4, 0x3a944a, 0xc88800, 0xed5b00,
                             0xe62d42, 0xd56199, 0x9141ac, 0x6f8396};
  uint32_t result = 0;
  for (size_t i = 0; i < sizeof(colors) / sizeof(colors[0]); ++i) {
    if (strcmp(names[i], value) == 0) result = 0xff000000u | colors[i];
  }
  gio.g_free(value);
  return result;
}

static SerenaDisplayOptions snapshot(Observer *o) {
  bool contrast = flag(o->accessibility, "high-contrast", false);
  return (SerenaDisplayOptions){
    !flag(o->ui, "enable-animations", true),
    contrast || flag(o->accessibility, "reduce-transparency", false),
    contrast, flag(o->apps, "screen-reader-enabled", false), accent(o->ui),
    SERENA_DISPLAY_OPTIONS_CHANGED
  };
}

static void changed(void *settings, const char *key, void *user) {
  (void)settings;
  (void)key;
  Observer *o = user;
  if (atomic_load(&o->stopped)) return;
  SerenaDisplayOptions next = snapshot(o);
  if (memcmp(&o->previous, &next, sizeof(next)) == 0) return;
  o->previous = next;
  o->changed(o->token, next);
}

static Group subscribe(Observer *o, void *source, const char *name) {
  Group g = {0};
  g.schema = gio.g_settings_schema_source_lookup(source, name, 1);
  if (!g.schema) return g;
  g.settings = gio.g_settings_new_full(g.schema, NULL, NULL);
  if (g.settings) {
    g.handler = gio.g_signal_connect_data(g.settings, "changed", (void (*)(void))changed,
                                          o, NULL, 0);
  }
  return g;
}

static void unsubscribe(Group g) {
  if (g.handler) gio.g_signal_handler_disconnect(g.settings, g.handler);
  if (g.settings) gio.g_object_unref(g.settings);
  if (g.schema) gio.g_settings_schema_unref(g.schema);
}

static void destroy(Observer *o);

typedef struct {
  void *bus;
  unsigned subscription;
} PowerSource;

static void power_signal(void *connection, const char *sender, const char *path,
                         const char *interface, const char *signal, void *parameters, void *user) {
  (void)connection;
  (void)sender;
  (void)path;
  (void)interface;
  Observer *o = user;
  if (atomic_load(&o->stopped)) return;
  const char *type = gio.g_variant_get_type_string(parameters);
  if (!strcmp(signal, "PrepareForSleep") && !strcmp(type, "(b)")) {
    void *sleep = gio.g_variant_get_child_value(parameters, 0);
    bool resumed = !gio.g_variant_get_boolean(sleep);
    gio.g_variant_unref(sleep);
    if (resumed) o->changed(o->token, (SerenaDisplayOptions){.event = SERENA_SYSTEM_WAKE});
  } else if (!strcmp(signal, "PropertiesChanged") && !strcmp(type, "(sa{sv}as)")) {
    void *properties = gio.g_variant_get_child_value(parameters, 1);
    int32_t mode;
    if (gio.g_variant_lookup(properties, "PowerSaveMode", "i", &mode)) {
      /* Mutter reports 0 for on, 1 through 3 for standby, suspend or off, and -1 for unknown. */
      bool resumed = o->displayOff && mode == 0;
      o->displayOff = mode >= 1 && mode <= 3;
      if (resumed) o->changed(o->token, (SerenaDisplayOptions){.event = SERENA_DISPLAYS_DID_WAKE});
    }
    gio.g_variant_unref(properties);
  }
}

static void subscription_destroyed(void *user) {
  Observer *o = user;
  --o->subscriptions;
}

static PowerSource power_source(Observer *o, const char *address, const char *sender,
                                const char *interface, const char *signal, const char *path,
                                const char *arg0) {
  PowerSource source = {0};
  if (!address || !*address || atomic_load(&o->stopped)) return source;
  enum { AUTHENTICATION_CLIENT = 1, MESSAGE_BUS_CONNECTION = 8 };
  source.bus = gio.g_dbus_connection_new_for_address_sync(
      address, AUTHENTICATION_CLIENT | MESSAGE_BUS_CONNECTION, NULL, o->cancellable, NULL);
  if (source.bus) {
    source.subscription = gio.g_dbus_connection_signal_subscribe(
        source.bus, sender, interface, signal, path, arg0, 0, power_signal, o,
        subscription_destroyed);
    if (source.subscription) ++o->subscriptions;
  }
  return source;
}

static void unsubscribe_source(PowerSource source) {
  if (source.subscription) {
    gio.g_dbus_connection_signal_unsubscribe(source.bus, source.subscription);
  }
}

static void *dispatch(void *user) {
  Observer *o = user;
  gio.g_main_context_push_thread_default(o->context);
  if (o->report_initial && !atomic_load(&o->stopped)) o->changed(o->token, o->previous);
  const char *systemBus = getenv("DBUS_SYSTEM_BUS_ADDRESS");
  if (!systemBus) systemBus = "unix:path=/run/dbus/system_bus_socket";
  PowerSource system = power_source(
      o, systemBus, "org.freedesktop.login1", "org.freedesktop.login1.Manager",
      "PrepareForSleep", "/org/freedesktop/login1", NULL);
  PowerSource display = power_source(
      o, getenv("DBUS_SESSION_BUS_ADDRESS"), "org.gnome.Mutter.DisplayConfig",
      "org.freedesktop.DBus.Properties", "PropertiesChanged", "/org/gnome/Mutter/DisplayConfig",
      "org.gnome.Mutter.DisplayConfig");
  while (!atomic_load(&o->stopped)) gio.g_main_context_iteration(o->context, 1);
  /* GIO may still own queued signal deliveries after unsubscribe. No callbacks reach
   * Swift once stopped, but keep this thread-default context alive for both destroy notifiers. */
  unsubscribe_source(display);
  unsubscribe_source(system);
  while (o->subscriptions) gio.g_main_context_iteration(o->context, 1);
  if (display.bus) gio.g_object_unref(display.bus);
  if (system.bus) gio.g_object_unref(system.bus);
  gio.g_main_context_pop_thread_default(o->context);
  if (o->dispose_on_exit) destroy(o);
  return NULL;
}

static void destroy(Observer *o) {
  unsubscribe(o->ui);
  unsubscribe(o->accessibility);
  unsubscribe(o->apps);
  gio.g_object_unref(o->cancellable);
  gio.g_main_context_unref(o->context);
  free(o);
}

SerenaDisplayConnection serena_display_observe(uintptr_t token, int report_initial,
                                                SerenaDisplayChanged callback) {
  SerenaDisplayConnection connection = {0};
  pthread_once(&load_once, load_settings);
  if (!available) return connection;
  void *source = gio.g_settings_schema_source_get_default();
  Observer *o = calloc(1, sizeof(*o));
  if (!o) return connection;
  atomic_init(&o->stopped, false);
  o->token = token;
  o->changed = callback;
  o->report_initial = report_initial;
  o->context = gio.g_main_context_new();
  o->cancellable = gio.g_cancellable_new();
  gio.g_main_context_push_thread_default(o->context);
  if (source) {
    o->ui = subscribe(o, source, "org.gnome.desktop.interface");
    o->accessibility = subscribe(o, source, "org.gnome.desktop.a11y.interface");
    o->apps = subscribe(o, source, "org.gnome.desktop.a11y.applications");
  }
  connection.initial = o->previous = snapshot(o);
  gio.g_main_context_pop_thread_default(o->context);
  if (pthread_create(&o->thread, NULL, dispatch, o) != 0) {
    destroy(o);
    return connection;
  }
  connection.handle = (uintptr_t)o;
  return connection;
}

void serena_display_stop(uintptr_t handle) {
  Observer *o = (Observer *)handle;
  if (!o) return;
  atomic_store(&o->stopped, true);
  gio.g_cancellable_cancel(o->cancellable);
  gio.g_main_context_wakeup(o->context);
  /* A callback may release its own observer. Unsubscribe only after the current
   * GSettings dispatch has unwound and its thread-default context is popped. */
  if (pthread_equal(o->thread, pthread_self())) {
    o->dispose_on_exit = 1;
    pthread_detach(o->thread);
    return;
  }
  if (pthread_join(o->thread, NULL) == 0) destroy(o);
}
#endif
