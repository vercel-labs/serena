/* Static ABI assertions for header-only CSDL3 SwiftPM target. */
#include <stdint.h>
#include "include/csdl3.h"

_Static_assert(sizeof(SerenaSDLEvent) == 128, "SDL_Event must be 128 bytes");
_Static_assert(offsetof(SerenaSDLWindowEvent, windowID) == 16, "SDL_WindowEvent.windowID offset");
_Static_assert(offsetof(SerenaSDLWindowEvent, data1) == 20, "SDL_WindowEvent.data1 offset");
_Static_assert(offsetof(SerenaSDLWindowEvent, data2) == 24, "SDL_WindowEvent.data2 offset");
_Static_assert(offsetof(SerenaSDLKeyboardEvent, scancode) == 24, "SDL_KeyboardEvent.scancode offset");
_Static_assert(offsetof(SerenaSDLKeyboardEvent, mod) == 32, "SDL_KeyboardEvent.mod offset");
_Static_assert(offsetof(SerenaSDLKeyboardEvent, down) == 36, "SDL_KeyboardEvent.down offset");
_Static_assert(offsetof(SerenaSDLKeyboardEvent, repeat) == 37, "SDL_KeyboardEvent.repeat offset");
_Static_assert(offsetof(SerenaSDLMouseMotionEvent, x) == 28, "SDL_MouseMotionEvent.x offset");
_Static_assert(offsetof(SerenaSDLMouseMotionEvent, y) == 32, "SDL_MouseMotionEvent.y offset");
_Static_assert(offsetof(SerenaSDLMouseButtonEvent, button) == 24, "SDL_MouseButtonEvent.button offset");
_Static_assert(offsetof(SerenaSDLMouseButtonEvent, down) == 25, "SDL_MouseButtonEvent.down offset");
_Static_assert(offsetof(SerenaSDLMouseButtonEvent, clicks) == 26, "SDL_MouseButtonEvent.clicks offset");
_Static_assert(offsetof(SerenaSDLMouseButtonEvent, x) == 28, "SDL_MouseButtonEvent.x offset");
_Static_assert(offsetof(SerenaSDLMouseWheelEvent, x) == 24, "SDL_MouseWheelEvent.x offset");
_Static_assert(offsetof(SerenaSDLMouseWheelEvent, direction) == 32, "SDL_MouseWheelEvent.direction offset");
_Static_assert(offsetof(SerenaSDLMouseWheelEvent, mouse_x) == 36, "SDL_MouseWheelEvent.mouse_x offset");
_Static_assert(sizeof(SerenaSDLPinchFingerEvent) == 24, "SDL_PinchFingerEvent size");
_Static_assert(offsetof(SerenaSDLPinchFingerEvent, scale) == 16, "pinch scale offset");
_Static_assert(offsetof(SerenaSDLPinchFingerEvent, windowID) == 20, "pinch windowID offset");
_Static_assert(offsetof(SerenaSDLUserEvent, code) == 20, "SDL_UserEvent.code offset");
#if UINTPTR_MAX == UINT64_MAX
_Static_assert(sizeof(SerenaSDLDropEvent) == 48, "SDL_DropEvent must be 48 bytes");
_Static_assert(offsetof(SerenaSDLDropEvent, windowID) == 16, "SDL_DropEvent.windowID offset");
_Static_assert(offsetof(SerenaSDLDropEvent, x) == 20, "SDL_DropEvent.x offset");
_Static_assert(offsetof(SerenaSDLDropEvent, y) == 24, "SDL_DropEvent.y offset");
_Static_assert(offsetof(SerenaSDLDropEvent, source) == 32, "SDL_DropEvent.source offset");
_Static_assert(offsetof(SerenaSDLDropEvent, data) == 40, "SDL_DropEvent.data offset");
#else
_Static_assert(sizeof(SerenaSDLDropEvent) == 40, "SDL_DropEvent must be 40 bytes on 32-bit");
_Static_assert(offsetof(SerenaSDLDropEvent, windowID) == 16, "SDL_DropEvent.windowID offset");
_Static_assert(offsetof(SerenaSDLDropEvent, x) == 20, "SDL_DropEvent.x offset");
_Static_assert(offsetof(SerenaSDLDropEvent, y) == 24, "SDL_DropEvent.y offset");
_Static_assert(offsetof(SerenaSDLDropEvent, source) == 28, "SDL_DropEvent.source offset");
_Static_assert(offsetof(SerenaSDLDropEvent, data) == 32, "SDL_DropEvent.data offset");
#endif
_Static_assert(sizeof(SerenaSDLRect) == 16, "SDL_Rect must be 16 bytes");

int serena_csdl3_header_abi_marker(void) {
    return (int)sizeof(SerenaSDLEvent);
}
