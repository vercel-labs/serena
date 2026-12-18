#if defined(_WIN32)
#define COBJMACROS
#include "include/desktop_services.h"
#include <windows.h>
#include <commctrl.h>
#include <stdlib.h>
#include <shobjidl.h>

/* Render a small, opaque red disc and centered white text. GDI writes BGR and clears
 * alpha, so fill alpha after flushing the drawing operations on the top-down DIB. */
static HICON make_icon(const WCHAR *text) {
  enum { side = 32 };
  HICON icon = NULL;
  HDC dc = CreateCompatibleDC(NULL);
  if (!dc) return NULL;
  BITMAPINFO info = {0};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = side;
  info.bmiHeader.biHeight = -side;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  uint32_t *pixels = NULL;
  HBITMAP color = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
  uint8_t zeros[side * side / 8] = {0};
  HBITMAP mask = CreateBitmap(side, side, 1, 1, zeros);
  HFONT font = CreateFontW(lstrlenW(text) > 2 ? -15 : -21, 0, 0, 0, FW_BOLD, FALSE, FALSE,
                           FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                           ANTIALIASED_QUALITY, DEFAULT_PITCH, L"Segoe UI");
  if (color && pixels && mask && font) {
    HGDIOBJ oldBitmap = SelectObject(dc, color);
    HGDIOBJ oldFont = SelectObject(dc, font);
    RECT bounds = {0, 0, side, side};
    SetDCBrushColor(dc, RGB(210, 46, 50));
    FillRect(dc, &bounds, (HBRUSH)GetStockObject(DC_BRUSH));
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    DrawTextW(dc, text, -1, &bounds, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    GdiFlush();
    for (int i = 0; i < side * side; ++i) {
      int x = (i % side) * 2 - side + 1, y = (i / side) * 2 - side + 1;
      pixels[i] = (x * x + y * y <= side * side) ? pixels[i] | 0xff000000 : 0;
    }
    SelectObject(dc, oldFont);
    SelectObject(dc, oldBitmap);
    ICONINFO image = {TRUE, 0, 0, mask, color};
    icon = CreateIconIndirect(&image);
  }
  if (color) DeleteObject(color);
  if (mask) DeleteObject(mask);
  if (font) DeleteObject(font);
  DeleteDC(dc);
  return icon;
}

/* One subclass per Serena HWND. A hide, shell restart or destruction invalidates the
 * button. Only TaskbarButtonCreated makes this specific HWND eligible for overlays. */
typedef struct {
  UINT buttonCreated;
  UINT shellCreated;
  uintptr_t token;
  SerenaTaskbarCallback callback;
} TaskbarWatch;

static LRESULT CALLBACK badge_message(HWND window, UINT message, WPARAM w, LPARAM l,
                                      UINT_PTR id, DWORD_PTR data) {
  TaskbarWatch *watch = (TaskbarWatch *)data;
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(window, badge_message, id);
    watch->callback(watch->token, (uintptr_t)window, SERENA_TASKBAR_CLOSED);
    free(watch);
  } else if (message == watch->buttonCreated) {
    watch->callback(watch->token, (uintptr_t)window, SERENA_TASKBAR_READY);
  } else if (message == watch->shellCreated || (message == WM_SHOWWINDOW && !w) ||
             (message == WM_WINDOWPOSCHANGED && l && (((WINDOWPOS *)l)->flags & SWP_HIDEWINDOW))) {
    watch->callback(watch->token, (uintptr_t)window, SERENA_TASKBAR_HIDDEN);
  }
  return DefSubclassProc(window, message, w, l);
}

int serena_badge_watch(uintptr_t handle, uintptr_t token, SerenaTaskbarCallback callback) {
  HWND window = (HWND)handle;
  DWORD_PTR existing;
  if (!window || !callback || GetWindowThreadProcessId(window, NULL) != GetCurrentThreadId() ||
      GetWindowSubclass(window, badge_message, 1, &existing)) return 0;
  TaskbarWatch *watch = calloc(1, sizeof(*watch));
  if (!watch) return 0;
  watch->buttonCreated = RegisterWindowMessageW(L"TaskbarButtonCreated");
  watch->shellCreated = RegisterWindowMessageW(L"TaskbarCreated");
  watch->token = token;
  watch->callback = callback;
  if (!watch->buttonCreated || !watch->shellCreated ||
      !SetWindowSubclass(window, badge_message, 1, (DWORD_PTR)watch)) {
    free(watch);
    return 0;
  }
  return 1;
}

void serena_badge_unwatch(uintptr_t handle) {
  HWND window = (HWND)handle;
  DWORD_PTR data;
  if (GetWindowSubclass(window, badge_message, 1, &data) &&
      RemoveWindowSubclass(window, badge_message, 1)) {
    TaskbarWatch *watch = (TaskbarWatch *)data;
    watch->callback(watch->token, handle, SERENA_TASKBAR_CLOSED);
    free(watch);
  }
}

void serena_badge_update(uintptr_t handle, const uint16_t *text, const uint16_t *label) {
  HWND window = (HWND)handle;
  DWORD_PTR data;
  if (!label || !text || !window ||
      GetWindowThreadProcessId(window, NULL) != GetCurrentThreadId() ||
      !GetWindowSubclass(window, badge_message, 1, &data)) {
    return;
  }
  HRESULT status = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
  if (FAILED(status) && status != RPC_E_CHANGED_MODE) return;
  ITaskbarList3 *bar = NULL;
  if (SUCCEEDED(CoCreateInstance(&CLSID_TaskbarList, NULL, CLSCTX_INPROC_SERVER,
                                 &IID_ITaskbarList3, (void **)&bar))) {
    if (SUCCEEDED(ITaskbarList3_HrInit(bar))) {
      HICON icon = *text ? make_icon(text) : NULL;
      if (!*text || icon) ITaskbarList3_SetOverlayIcon(bar, window, icon, label);
      if (icon) DestroyIcon(icon);
    }
    ITaskbarList3_Release(bar);
  }
  if (SUCCEEDED(status)) CoUninitialize();
}
#endif
