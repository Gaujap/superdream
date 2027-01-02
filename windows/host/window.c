// SDL side of superdream.exe: window, events, keyboard and gamepads.
#include "HostNative.h"
#define SDL_MAIN_HANDLED
#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>
#include <math.h>
#include <windows.h>

enum { Pads = 8 };
enum { KeyA = 1, KeyB = 2, KeySelect = 4, KeyStart = 8, KeyRight = 16, KeyLeft = 32, KeyUp = 64, KeyDown = 128, KeyR = 256, KeyL = 512 };
static SDL_Window *window;
static SDL_Gamepad *pads[Pads];
static char *dropped;
static void (*resizing)(void);
static bool pressing;

bool hostStart(void) {
  SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
  SDL_SetHint(SDL_HINT_MOUSE_TOUCH_EVENTS, "0");
  SDL_SetHint(SDL_HINT_WINDOWS_CLOSE_ON_ALT_F4, "1");
  // SDL's main wrapper is not used, because Swift owns the entry point.
  SDL_SetMainReady();
  SDL_SetAppMetadata("superdream", "0.1.0", "superdream.windows");
  return SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD);
}

static bool SDLCALL watch(void *user, SDL_Event *e) {
  if (e->type == SDL_EVENT_WINDOW_EXPOSED && e->window.data1 == 1 && resizing && SDL_IsMainThread()) resizing();
  return true;
}

bool hostOpen(const char *title, int width, int height, bool fullscreen, bool hidden) {
  SDL_WindowFlags flags = SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY
    | (fullscreen ? SDL_WINDOW_FULLSCREEN : 0) | (hidden ? SDL_WINDOW_HIDDEN : 0);
  window = SDL_CreateWindow(title, width, height, flags);
  if (!window) return false;
  SDL_SetWindowMinimumSize(window, 480, 320);
  SDL_AddEventWatch(watch, NULL);
  return true;
}

void hostClose(void) {
  SDL_RemoveEventWatch(watch, NULL);
  if (window) SDL_DestroyWindow(window);
  window = NULL;
  SDL_ResetKeyboard();  // The release of a key that is down now goes nowhere.
}

void hostEnd(void) {
  for (int i = 0; i < Pads; i++) if (pads[i]) SDL_CloseGamepad(pads[i]);
  SDL_memset(pads, 0, sizeof pads);
  SDL_Quit();
}

// ExitProcess first kills the other threads and then unloads the graphics driver, which sometimes never returns: a dead
// process stays, and with it the claim on the saves. Nothing is left to do here that needs the unload.
void hostExit(int code) { TerminateProcess(GetCurrentProcess(), (UINT)code); }

void *hostInstance(void) { return GetModuleHandleW(NULL); }
void *hostHandle(void) {
  return window ? SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_WIN32_HWND_POINTER, NULL) : NULL;
}
void hostSize(int *width, int *height) {
  *width = *height = 0;
  if (window) SDL_GetWindowSizeInPixels(window, width, height);
}
void hostPreferredSize(int *width, int *height, float aspect) {
  SDL_Rect screen = {0, 0, 1280, 800};
  SDL_GetDisplayUsableBounds(SDL_GetPrimaryDisplay(), &screen);
  float h = SDL_min(screen.h * 0.75f, screen.w * 0.75f / aspect);
  *height = (int)h & ~1;
  *width = (int)(h * aspect) & ~1;
}
float hostRefresh(void) {
  const SDL_DisplayMode *mode = window ? SDL_GetCurrentDisplayMode(SDL_GetDisplayForWindow(window)) : NULL;
  return mode && mode->refresh_rate > 1 ? mode->refresh_rate : 60;
}
bool hostFullscreen(void) { return window && SDL_GetWindowFlags(window) & SDL_WINDOW_FULLSCREEN; }
void hostSetFullscreen(bool on) {
  if (!window) return;
  SDL_SetWindowFullscreen(window, on);
  SDL_SyncWindow(window);
}
void hostRaise(void) { if (window) SDL_RaiseWindow(window); }
void hostWhileResizing(void (*draw)(void)) { resizing = draw; }
void hostWait(int milliseconds) { SDL_WaitEventTimeout(NULL, milliseconds); }

static bool translate(const SDL_Event *e, HostEvent *out) {
  const float density = window ? SDL_GetWindowPixelDensity(window) : 1;
  switch (e->type) {
    case SDL_EVENT_QUIT: case SDL_EVENT_TERMINATING: out->kind = HostQuit; return true;
    case SDL_EVENT_KEY_DOWN:
      if (e->key.repeat) return false;
      out->kind = HostKey;
      out->code = e->key.key;
      out->modifiers = (e->key.mod & SDL_KMOD_SHIFT ? 1 : 0) | (e->key.mod & SDL_KMOD_CTRL ? 2 : 0) | (e->key.mod & SDL_KMOD_ALT ? 4 : 0);
      return true;
    case SDL_EVENT_MOUSE_BUTTON_DOWN: case SDL_EVENT_MOUSE_BUTTON_UP:
      if (e->button.button != SDL_BUTTON_LEFT) return false;
      pressing = e->button.down;
      SDL_CaptureMouse(pressing);
      *out = (HostEvent){.kind = HostPointer, .code = pressing ? HostDown : HostUp, .x = e->button.x * density, .y = e->button.y * density};
      return true;
    case SDL_EVENT_MOUSE_MOTION:
      if (!pressing) return false;
      *out = (HostEvent){.kind = HostPointer, .code = HostMoved, .x = e->motion.x * density, .y = e->motion.y * density};
      return true;
    case SDL_EVENT_MOUSE_WHEEL: {
      const float line = 60 * density * (e->wheel.direction == SDL_MOUSEWHEEL_FLIPPED ? -1 : 1);
      *out = (HostEvent){.kind = HostWheel, .x = e->wheel.mouse_x * density, .y = e->wheel.mouse_y * density,
        .across = -e->wheel.x * line, .down = e->wheel.y * line};
      out->modifiers = SDL_GetModState() & SDL_KMOD_CTRL ? 2 : 0;
      return true;
    }
    case SDL_EVENT_FINGER_DOWN: case SDL_EVENT_FINGER_UP: case SDL_EVENT_FINGER_MOTION: case SDL_EVENT_FINGER_CANCELED: {
      int w, h;
      hostSize(&w, &h);
      *out = (HostEvent){.kind = HostPointer, .pointer = (int64_t)e->tfinger.fingerID + 1, .x = e->tfinger.x * w, .y = e->tfinger.y * h};
      out->code = e->type == SDL_EVENT_FINGER_DOWN ? HostDown : e->type == SDL_EVENT_FINGER_UP ? HostUp
        : e->type == SDL_EVENT_FINGER_MOTION ? HostMoved : HostCancelled;
      return true;
    }
    case SDL_EVENT_WINDOW_FOCUS_GAINED: case SDL_EVENT_WINDOW_FOCUS_LOST:
      out->kind = HostFocus;
      out->code = e->type == SDL_EVENT_WINDOW_FOCUS_GAINED;
      return true;
    case SDL_EVENT_WINDOW_MINIMIZED: case SDL_EVENT_WINDOW_RESTORED: case SDL_EVENT_WINDOW_MAXIMIZED:
      out->kind = HostShown;
      out->code = e->type != SDL_EVENT_WINDOW_MINIMIZED;
      return true;
    case SDL_EVENT_DROP_FILE:
      SDL_free(dropped);
      dropped = SDL_strdup(e->drop.data);
      out->kind = HostDrop;
      out->path = dropped;
      return true;
    // Living-room use: the stick buttons do what F1 and F3 do, so no keyboard is needed.
    case SDL_EVENT_GAMEPAD_BUTTON_DOWN:
      // The pad's touch surface, or the guide button with Select, opens the pause menu.
      if (e->gbutton.button == SDL_GAMEPAD_BUTTON_TOUCHPAD || (e->gbutton.button == SDL_GAMEPAD_BUTTON_BACK && SDL_GetGamepadButton(SDL_GetGamepadFromID(e->gbutton.which), SDL_GAMEPAD_BUTTON_GUIDE))) {
        out->kind = HostMenu;
        return true;
      }
      if (e->gbutton.button != SDL_GAMEPAD_BUTTON_RIGHT_STICK && e->gbutton.button != SDL_GAMEPAD_BUTTON_LEFT_STICK) return false;
      out->kind = HostKey;
      out->code = e->gbutton.button == SDL_GAMEPAD_BUTTON_RIGHT_STICK ? SDLK_F14 : SDLK_F3;  // F14: the host decides, see camera() in Player.swift
      return true;
    case SDL_EVENT_GAMEPAD_ADDED:
      for (int i = 0; i < Pads; i++) if (!pads[i]) { pads[i] = SDL_OpenGamepad(e->gdevice.which); break; }
      return false;
    case SDL_EVENT_GAMEPAD_REMOVED:
      for (int i = 0; i < Pads; i++) if (pads[i] && SDL_GetGamepadID(pads[i]) == e->gdevice.which) {
        SDL_CloseGamepad(pads[i]);
        pads[i] = NULL;
        out->kind = HostPadGone;
        return true;
      }
      return false;
  }
  return false;
}

// Held for 0.6 s on one pad: the shoulder buttons with Select and Start, or the guide button with Start. Ends the program
// like the close button of its window, which also keeps the exact place.
static bool leaving(void) {
  static Uint64 since;
  bool held = false;
  for (int i = 0; i < Pads; i++) {
    SDL_Gamepad *p = pads[i];
#define ON(button) SDL_GetGamepadButton(p, SDL_GAMEPAD_BUTTON_##button)
    if (p && ON(START) && (ON(GUIDE) || (ON(BACK) && ON(LEFT_SHOULDER) && ON(RIGHT_SHOULDER)))) held = true;
#undef ON
  }
  if (!held) { since = 0; return false; }
  if (!since) since = SDL_GetTicks();
  return SDL_GetTicks() - since > 600;
}

bool hostPoll(HostEvent *out) {
  for (SDL_Event e; SDL_PollEvent(&e);) {
    *out = (HostEvent){0};
    if (translate(&e, out)) return true;
  }
  static bool told;
  if (!told && leaving()) { told = true; *out = (HostEvent){.kind = HostQuit}; return true; }
  return false;
}

int hostKeys(bool letters, bool triggers, float *x, float *y) {
  const bool *down = SDL_GetKeyboardState(NULL);
  int keys = 0;
  *x = *y = 0;
  if (!(SDL_GetModState() & (SDL_KMOD_CTRL | SDL_KMOD_ALT | SDL_KMOD_GUI))) {
#define MAP(code, key) if (down[SDL_SCANCODE_##code]) keys |= key
    MAP(X, KeyA); MAP(K, KeyA); MAP(Z, KeyB); MAP(J, KeyB);
    MAP(Q, KeyL); MAP(E, KeyR); MAP(RETURN, KeyStart); MAP(KP_ENTER, KeyStart); MAP(BACKSPACE, KeySelect); MAP(RSHIFT, KeySelect);
    MAP(UP, KeyUp); MAP(DOWN, KeyDown); MAP(LEFT, KeyLeft); MAP(RIGHT, KeyRight);
    if (letters) { MAP(W, KeyUp); MAP(S, KeyDown); MAP(A, KeyLeft); MAP(D, KeyRight); } else { MAP(A, KeyL); MAP(S, KeyR); }
#undef MAP
  }
  for (int i = 0; i < Pads; i++) {
    SDL_Gamepad *pad = pads[i];
    if (!pad) continue;
    // Same rule as the classic player: follow the printed letters, otherwise the right button is A.
    for (int b = SDL_GAMEPAD_BUTTON_SOUTH; b <= SDL_GAMEPAD_BUTTON_NORTH; b++) {
      if (!SDL_GetGamepadButton(pad, b)) continue;
      switch (SDL_GetGamepadButtonLabel(pad, b)) {
        case SDL_GAMEPAD_BUTTON_LABEL_A: case SDL_GAMEPAD_BUTTON_LABEL_Y: case SDL_GAMEPAD_BUTTON_LABEL_CROSS: case SDL_GAMEPAD_BUTTON_LABEL_TRIANGLE:
          keys |= KeyA; break;
        default: keys |= KeyB;
      }
    }
#define MAP(button, key) if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_##button)) keys |= key
    MAP(START, KeyStart); MAP(BACK, KeySelect);
    MAP(LEFT_SHOULDER, KeyL); MAP(RIGHT_SHOULDER, KeyR);
    MAP(DPAD_UP, KeyUp); MAP(DPAD_DOWN, KeyDown); MAP(DPAD_LEFT, KeyLeft); MAP(DPAD_RIGHT, KeyRight);
#undef MAP
    if (triggers && SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) > 12000) keys |= KeyL;
    if (triggers && SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) > 12000) keys |= KeyR;
    float ax = SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTX) / 32767.f, ay = SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY) / 32767.f;
    float r = hypotf(ax, ay);
    const float dead = 0.24f;
    if (r > dead) {
      float k = SDL_min((r - dead) / (0.92f - dead), 1) / r;
      if (r * k > hypotf(*x, *y)) { *x = ax * k; *y = ay * k; }
    }
  }
  if ((keys & (KeyLeft | KeyRight)) == (KeyLeft | KeyRight)) keys &= ~(KeyLeft | KeyRight);
  if ((keys & (KeyUp | KeyDown)) == (KeyUp | KeyDown)) keys &= ~(KeyUp | KeyDown);
  return keys;
}

// The right half of the pads, for the camera: the stick, right trigger less left trigger, and whether the stick is pressed.
bool hostCamera(float *x, float *y, float *zoom) {
  bool pressed = false;
  *x = *y = *zoom = 0;
  for (int i = 0; i < Pads; i++) {
    SDL_Gamepad *p = pads[i];
    if (!p) continue;
    float ax = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_RIGHTX) / 32767.f, ay = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_RIGHTY) / 32767.f, r = hypotf(ax, ay);
    const float dead = 0.2f;
    if (r > dead) {
      float k = SDL_min((r - dead) / (0.95f - dead), 1) / r;
      *x = ax * k;
      *y = ay * k;
    }
    float z = (SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) - SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_LEFT_TRIGGER)) / 32767.f;
    if (fabsf(z) > 0.12f) *zoom = z;
    pressed |= SDL_GetGamepadButton(p, SDL_GAMEPAD_BUTTON_RIGHT_STICK);
  }
  return pressed;
}

bool hostTurbo(void) {
  return !(SDL_GetModState() & (SDL_KMOD_CTRL | SDL_KMOD_ALT | SDL_KMOD_GUI)) && SDL_GetKeyboardState(NULL)[SDL_SCANCODE_TAB];
}

static BOOL CALLBACK otherWindow(HWND w, LPARAM found) {
  wchar_t title[64], mine[1024], path[1024] = L"";
  DWORD id = 0, n = 1024;
  if (!IsWindowVisible(w) || !GetWindowTextW(w, title, 64) || wcscmp(title, L"superdream")) return TRUE;
  GetWindowThreadProcessId(w, &id);
  HANDLE p = id == GetCurrentProcessId() ? NULL : OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, id);
  if (!p) return TRUE;
  QueryFullProcessImageNameW(p, 0, path, &n);
  CloseHandle(p);
  GetModuleFileNameW(NULL, mine, 1024);
  if (_wcsicmp(path, mine)) return TRUE;
  *(HWND *)found = w;
  return FALSE;
}
bool hostShowOther(void) {
  HWND w = NULL;
  EnumWindows(otherWindow, (LPARAM)&w);
  if (!w) return false;
  if (IsIconic(w)) ShowWindow(w, SW_RESTORE);
  SetForegroundWindow(w);
  return true;
}
static wchar_t crashFile[1024];
static LONG WINAPI crashed(EXCEPTION_POINTERS *e) {
  typedef BOOL(WINAPI * Write)(HANDLE, DWORD, HANDLE, int, void *, void *, void *);
  HMODULE help = LoadLibraryW(L"dbghelp.dll");
  Write write = help ? (Write)(void *)GetProcAddress(help, "MiniDumpWriteDump") : NULL;
  HANDLE f = write ? CreateFileW(crashFile, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL) : INVALID_HANDLE_VALUE;
  if (f != INVALID_HANDLE_VALUE) {
#pragma pack(push, 4)
    struct { DWORD thread; EXCEPTION_POINTERS *e; BOOL client; } info = {GetCurrentThreadId(), e, FALSE};
#pragma pack(pop)
    write(GetCurrentProcess(), GetCurrentProcessId(), f, 0x1000 | 0x20, &info, NULL, NULL);  // thread times, unloaded modules
    CloseHandle(f);
  }
  return EXCEPTION_CONTINUE_SEARCH;
}
void hostWatchCrashes(const wchar_t *folder) {
  swprintf_s(crashFile, 1024, L"%ls\\crash.dmp", folder);
  SetUnhandledExceptionFilter(crashed);
}
// The same command again, in a process of its own that waits for this one to end.
bool hostRelaunch(void) {
  wchar_t path[4096];
  if (!GetModuleFileNameW(NULL, path, 4096)) return false;
  wchar_t *line = _wcsdup(GetCommandLineW());
  STARTUPINFOW s = {.cb = sizeof s};
  PROCESS_INFORMATION i;
  BOOL good = CreateProcessW(path, line, NULL, NULL, FALSE, 0, NULL, NULL, &s, &i);
  if (good) { AllowSetForegroundWindow(i.dwProcessId); CloseHandle(i.hThread); CloseHandle(i.hProcess); }
  free(line);
  return good;
}
void hostSetEnvironment(const char *name, const char *value) { _putenv_s(name, value); }
int hostMenuKeys(void) {
  int now = 0;
  const bool *key = SDL_GetKeyboardState(NULL);
  if (key[SDL_SCANCODE_UP] || key[SDL_SCANCODE_W]) now |= 1;
  if (key[SDL_SCANCODE_DOWN] || key[SDL_SCANCODE_S]) now |= 2;
  if (key[SDL_SCANCODE_LEFT] || key[SDL_SCANCODE_A]) now |= 4;
  if (key[SDL_SCANCODE_RIGHT] || key[SDL_SCANCODE_D]) now |= 8;
  if (key[SDL_SCANCODE_RETURN] || key[SDL_SCANCODE_X]) now |= 16;
  if (key[SDL_SCANCODE_ESCAPE] || key[SDL_SCANCODE_Z]) now |= 32;
  for (int i = 0; i < Pads; i++) {
    SDL_Gamepad *p = pads[i];
    if (!p) continue;
    float x = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_LEFTX) / 32767.f, y = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_LEFTY) / 32767.f;
#define ON(button) SDL_GetGamepadButton(p, SDL_GAMEPAD_BUTTON_##button)
    if (ON(DPAD_UP) || y < -.6f) now |= 1;
    if (ON(DPAD_DOWN) || y > .6f) now |= 2;
    if (ON(DPAD_LEFT) || x < -.6f) now |= 4;
    if (ON(DPAD_RIGHT) || x > .6f) now |= 8;
    if (ON(SOUTH)) now |= 16;
    if (ON(EAST) || ON(TOUCHPAD)) now |= 32;
#undef ON
  }
  return now;
}
// What a pad says to a dialog: 1 next, 2 previous, 3 accept, 4 cancel, once for each press.
int hostPadChoice(bool begin) {
  static int before;
  int now = 0;
  SDL_UpdateGamepads();
  for (int i = 0; i < Pads; i++) {
    SDL_Gamepad *p = pads[i];
    if (!p) continue;
    float x = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_LEFTX) / 32767.f, y = SDL_GetGamepadAxis(p, SDL_GAMEPAD_AXIS_LEFTY) / 32767.f;
#define ON(button) SDL_GetGamepadButton(p, SDL_GAMEPAD_BUTTON_##button)
    if (ON(DPAD_DOWN) || ON(DPAD_RIGHT) || x > .6f || y > .6f) now |= 2;
    if (ON(DPAD_UP) || ON(DPAD_LEFT) || x < -.6f || y < -.6f) now |= 4;
    if (ON(SOUTH)) now |= 8;
    if (ON(EAST)) now |= 16;
#undef ON
  }
  int fresh = begin ? 0 : now & ~before;
  before = now;
  return fresh & 2 ? 1 : fresh & 4 ? 2 : fresh & 8 ? 3 : fresh & 16 ? 4 : 0;
}
double hostTime(void) { return (double)SDL_GetTicksNS() * 1e-9; }
