#if defined(_WIN32)
#include "include/display_observer.h"
#include <windows.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  HANDLE stopped;
  HANDLE thread;
  uintptr_t token;
  SerenaDisplayChanged changed;
  int report_initial;
  int dispose_on_exit; /* accessed only by the listener thread */
  SerenaDisplayOptions previous;
  BOOL displayOff;
} Observer;

static DWORD dword(const wchar_t *key, const wchar_t *name, DWORD fallback) {
  DWORD value, bytes = sizeof(value);
  LONG status = RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, NULL,
                             &value, &bytes);
  return status == ERROR_SUCCESS ? value : fallback;
}

static SerenaDisplayOptions snapshot(void) {
  HIGHCONTRASTW contrast = {sizeof(HIGHCONTRASTW), 0, NULL};
  BOOL animation = TRUE, reader = FALSE;
  SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
  SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animation, 0);
  SystemParametersInfoW(SPI_GETSCREENREADER, 0, &reader, 0);
  int high = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  DWORD transparent = dword(
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"EnableTransparency", 1);
  DWORD accent = dword(L"Software\\Microsoft\\Windows\\DWM", L"AccentColor",
                        GetSysColor(COLOR_HIGHLIGHT));
  return (SerenaDisplayOptions){
    !animation, high || !transparent, high, reader != FALSE,
    0xff000000u | (GetRValue(accent) << 16) | (GetGValue(accent) << 8) | GetBValue(accent),
    SERENA_DISPLAY_OPTIONS_CHANGED
  };
}

static void destroy(Observer *o) {
  CloseHandle(o->thread);
  CloseHandle(o->stopped);
  free(o);
}

/* A callback may release the final owner while the native message queue is draining. */
static void emit(Observer *o, SerenaDisplayOptions value) {
  if (WaitForSingleObject(o->stopped, 0) == WAIT_TIMEOUT) o->changed(o->token, value);
}

/* A message-only window receives explicitly registered power events on the observer
 * thread, independent of the SDL window procedure and its foreground status. */
static LRESULT CALLBACK power_message(HWND window, UINT message, WPARAM event, LPARAM data) {
  if (message == WM_NCCREATE) {
    CREATESTRUCTW *creation = (CREATESTRUCTW *)data;
    SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)creation->lpCreateParams);
  }
  Observer *o = (Observer *)GetWindowLongPtrW(window, GWLP_USERDATA);
  if (message != WM_POWERBROADCAST || !o) {
    return DefWindowProcW(window, message, event, data);
  }
  if (event == PBT_APMRESUMEAUTOMATIC) {
    emit(o, (SerenaDisplayOptions){.event = SERENA_SYSTEM_WAKE});
  } else if (event == PBT_POWERSETTINGCHANGE && data) {
    POWERBROADCAST_SETTING *setting = (POWERBROADCAST_SETTING *)data;
    if (setting->DataLength == sizeof(DWORD) &&
        IsEqualGUID(&setting->PowerSetting, &GUID_SESSION_DISPLAY_STATUS)) {
      DWORD state;
      memcpy(&state, setting->Data, sizeof(state));
      /* Registration delivers an initial snapshot. Only a transition out of off counts. */
      if (state == PowerMonitorOff) {
        o->displayOff = TRUE;
      } else if (o->displayOff && (state == PowerMonitorOn || state == PowerMonitorDim)) {
        o->displayOff = FALSE;
        emit(o, (SerenaDisplayOptions){.event = SERENA_DISPLAYS_DID_WAKE});
      }
    }
  }
  return TRUE;
}

static HWND create_power_window(Observer *o) {
  WNDCLASSW cls = {0};
  cls.hInstance = GetModuleHandleW(NULL);
  cls.lpfnWndProc = power_message;
  cls.lpszClassName = L"Serena.Host.PowerObserver";
  if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
  return CreateWindowExW(0, cls.lpszClassName, NULL, 0, 0, 0, 0, 0, HWND_MESSAGE, NULL,
                         cls.hInstance, o);
}

static DWORD WINAPI dispatch(LPVOID user) {
  Observer *o = user;
  const wchar_t *paths[] = {
    L"Control Panel", L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes",
    L"Software\\Microsoft\\Windows\\DWM"
  };
  HANDLE events[4] = {o->stopped};
  HKEY keys[4] = {0};
  DWORD count = 1;
  for (size_t i = 0; i < 3; ++i) {
    if (RegOpenKeyExW(HKEY_CURRENT_USER, paths[i], 0, KEY_NOTIFY, &keys[count])) continue;
    events[count] = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!events[count] ||
        RegNotifyChangeKeyValue(keys[count], TRUE, REG_NOTIFY_CHANGE_LAST_SET,
                                events[count], TRUE)) {
      RegCloseKey(keys[count]);
      if (events[count]) CloseHandle(events[count]);
      continue;
    }
    count++;
  }
  if (o->report_initial) emit(o, o->previous);
  HWND window = WaitForSingleObject(o->stopped, 0) == WAIT_TIMEOUT ? create_power_window(o) : NULL;
  HPOWERNOTIFY resume = NULL, display = NULL;
  if (window) {
    resume = RegisterSuspendResumeNotification(window, DEVICE_NOTIFY_WINDOW_HANDLE);
    display = RegisterPowerSettingNotification(window, &GUID_SESSION_DISPLAY_STATUS,
                                                DEVICE_NOTIFY_WINDOW_HANDLE);
  }
  while (WaitForSingleObject(o->stopped, 0) == WAIT_TIMEOUT) {
    SerenaDisplayOptions next = snapshot();
    if (memcmp(&o->previous, &next, sizeof(next)) != 0) {
      o->previous = next;
      emit(o, next);
    }
    DWORD event = MsgWaitForMultipleObjectsEx(count, events, INFINITE, QS_ALLINPUT,
                                               MWMO_INPUTAVAILABLE);
    if (event == WAIT_OBJECT_0 + count) {
      MSG message;
      if (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
        DispatchMessageW(&message);
      }
      continue;
    }
    if (event == WAIT_OBJECT_0 || event >= WAIT_OBJECT_0 + count) break;
    DWORD index = event - WAIT_OBJECT_0;
    if (RegNotifyChangeKeyValue(keys[index], TRUE, REG_NOTIFY_CHANGE_LAST_SET,
                                events[index], TRUE)) break;
  }
  if (resume) UnregisterSuspendResumeNotification(resume);
  if (display) UnregisterPowerSettingNotification(display);
  if (window) DestroyWindow(window);
  for (DWORD i = 1; i < count; ++i) {
    RegCloseKey(keys[i]);
    CloseHandle(events[i]);
  }
  if (o->dispose_on_exit) destroy(o);
  return 0;
}

SerenaDisplayConnection serena_display_observe(uintptr_t token, int report_initial,
                                                SerenaDisplayChanged callback) {
  SerenaDisplayConnection connection = {0, snapshot()};
  Observer *o = calloc(1, sizeof(*o));
  if (!o) return connection;
  o->previous = connection.initial;
  o->token = token;
  o->changed = callback;
  o->report_initial = report_initial;
  o->stopped = CreateEventW(NULL, TRUE, FALSE, NULL);
  if (o->stopped) o->thread = CreateThread(NULL, 0, dispatch, o, 0, NULL);
  if (!o->thread) {
    if (o->stopped) CloseHandle(o->stopped);
    free(o);
    return connection;
  }
  connection.handle = (uintptr_t)o;
  return connection;
}

void serena_display_stop(uintptr_t handle) {
  Observer *o = (Observer *)handle;
  if (!o) return;
  SetEvent(o->stopped);
  /* A callback may release its own observer. Finish closing the registry
   * watches and the stop event after the callback returns. */
  if (GetCurrentThreadId() == GetThreadId(o->thread)) {
    o->dispose_on_exit = 1;
    return;
  }
  if (WaitForSingleObject(o->thread, INFINITE) == WAIT_OBJECT_0) destroy(o);
}
#endif
