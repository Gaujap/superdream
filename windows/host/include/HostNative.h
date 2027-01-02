// Window, input and dialogs for superdream.exe, over SDL3 and Win32. Swift cannot import most of SDL's macros, and the
// launcher needs only this much. Main thread only. Text is UTF-8.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// MARK: Window

enum { HostQuit = 1, HostKey, HostPointer, HostFocus, HostShown, HostDrop, HostPadGone, HostWheel, HostMenu };
enum { HostDown = 0, HostMoved = 1, HostUp = 2, HostCancelled = 3 };
typedef struct {
  int kind;
  int code;     // HostKey: SDL key code. HostPointer: HostDown ... HostCancelled. HostFocus, HostShown: 0 or 1.
  int modifiers;  // 1 Shift, 2 Control, 4 Alt
  int64_t pointer;  // 0 is the mouse, others are fingers
  float x, y;   // pixels
  float across, down;  // HostWheel: pixels of movement, positive shows what is left or above
  const char *_Nullable path;  // HostDrop, valid until the next poll
} HostEvent;

bool hostStart(void);
// Size in pixels of the client area. Hidden windows serve the automated mode.
bool hostOpen(const char *_Nonnull title, int width, int height, bool fullscreen, bool hidden);
void hostClose(void);
void hostEnd(void);
/// Ends the process without unloading its DLLs.
void hostExit(int code);
void hostUnclaim(void);
void *_Nonnull hostInstance(void);
void *_Nullable hostHandle(void);
void hostSize(int *_Nonnull width, int *_Nonnull height);
// Three quarters of the main screen in the given shape.
void hostPreferredSize(int *_Nonnull width, int *_Nonnull height, float aspect);
float hostRefresh(void);
bool hostFullscreen(void);
void hostSetFullscreen(bool on);
void hostRaise(void);
bool hostPoll(HostEvent *_Nonnull out);
// Blocks up to this long for the next event, without taking it.
void hostWait(int milliseconds);
// Called while Windows runs its own loop, because the user drags or resizes the window.
void hostWhileResizing(void (*_Nullable draw)(void));
// Game Boy Advance keys from keyboard and gamepads. Directions of analog sticks also go to x and y, at most unit length.
int hostKeys(bool letters, bool triggers, float *_Nonnull x, float *_Nonnull y);
bool hostCamera(float *x, float *y, float *zoom);
bool hostTurbo(void);
double hostTime(void);
int hostPadChoice(bool begin);
/// What is held for a menu of the host: 1 up, 2 down, 4 left, 8 right, 16 accept, 32 cancel. Pads and keyboard.
int hostMenuKeys(void);
bool hostRelaunch(void);
/// Brings the window of a copy that already runs to the front.
bool hostShowOther(void);
/// Writes crash.dmp into this folder when the program fails.
void hostWatchCrashes(const wchar_t *folder);
void hostSetEnvironment(const char *_Nonnull name, const char *_Nonnull value);

// MARK: Dialogs

enum { HostPlain = 0, HostWarning = 1, HostError = 2, HostShield = 3 };
// Returns the button's index, or -1 if the dialog was closed. Two-line labels: "Title\nExplanation".
int hostAsk(const char *_Nonnull heading, const char *_Nonnull text, int icon, const char *_Nonnull const *_Nonnull buttons, int count);
// A progress dialog. `poll` runs ten times a second. It returns true when the work has ended. permille < 0 means unknown.
typedef bool (*HostPoll)(void *_Nullable context, int *_Nonnull permille, char *_Nonnull text, size_t capacity);
bool hostProgress(const char *_Nonnull heading, HostPoll _Nonnull poll, void *_Nullable context);  // false: cancelled
// kind 0: games. 1: graphics packs. Release with free.
char *_Nullable hostPick(int kind, const char *_Nullable folder);
void hostAttachConsole(void);
// False if another program already holds this name.
bool hostClaim(const char *_Nonnull name);
bool hostLaunch(const char *_Nonnull program, const char *_Nullable argument);
