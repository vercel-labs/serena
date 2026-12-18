#ifndef SERENA_DESKTOP_SERVICES_H
#define SERENA_DESKTOP_SERVICES_H

#include <stdint.h>

#if defined(__linux__)
uintptr_t serena_badge_update(uintptr_t bus, const char *uri, int64_t count, int visible);
void serena_badge_close(uintptr_t bus);
#elif defined(_WIN32)
typedef enum {
  SERENA_TASKBAR_READY,
  SERENA_TASKBAR_HIDDEN,
  SERENA_TASKBAR_CLOSED
} SerenaTaskbarEvent;

typedef void (*SerenaTaskbarCallback)(uintptr_t token, uintptr_t window, SerenaTaskbarEvent event);
int serena_badge_watch(uintptr_t window, uintptr_t token, SerenaTaskbarCallback callback);
void serena_badge_unwatch(uintptr_t window);
void serena_badge_update(uintptr_t window, const uint16_t *text, const uint16_t *label);
uint32_t serena_credential_limit(void);
uint32_t serena_credential_read(const uint16_t *target, uint8_t *bytes, uint32_t *size);
uint32_t serena_credential_write(const uint16_t *target, const uint8_t *bytes, uint32_t size);
uint32_t serena_credential_delete(const uint16_t *target);
#endif
#endif
