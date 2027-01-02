// Win32 side of superdream.exe: task dialogs, file dialogs, console and the classic player.
#include "HostNative.h"
#include <windows.h>
#include <commctrl.h>
#include <commdlg.h>
#include <io.h>
#include <stdio.h>
#include <stdlib.h>

static wchar_t *wide(const char *text) {
  if (!text) return NULL;
  int n = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
  wchar_t *out = malloc((n + 1) * sizeof *out);
  MultiByteToWideChar(CP_UTF8, 0, text, -1, out, n);
  return out;
}

// Arrow keys, Enter and Escape from the pad while the dialog is in front.
static HRESULT CALLBACK asking(HWND h, UINT message, WPARAM w, LPARAM l, LONG_PTR data) {
  if (message == TDN_CREATED) hostPadChoice(true);
  if (message != TDN_TIMER) return S_OK;
  static const WORD keys[] = {0, VK_TAB, VK_TAB, VK_RETURN, VK_ESCAPE};
  int choice = hostPadChoice(false);
  if (!choice || GetForegroundWindow() != h) return S_OK;
  INPUT in[4] = {0};
  int n = 0;
  if (choice == 2) { in[n].type = INPUT_KEYBOARD; in[n++].ki.wVk = VK_SHIFT; }
  in[n].type = INPUT_KEYBOARD; in[n++].ki.wVk = keys[choice];
  in[n].type = INPUT_KEYBOARD; in[n].ki.dwFlags = KEYEVENTF_KEYUP; in[n++].ki.wVk = keys[choice];
  if (choice == 2) { in[n].type = INPUT_KEYBOARD; in[n].ki.dwFlags = KEYEVENTF_KEYUP; in[n++].ki.wVk = VK_SHIFT; }
  SendInput(n, in, sizeof *in);
  return S_OK;
}

int hostAsk(const char *heading, const char *text, int icon, const char *const *buttons, int count) {
  TASKDIALOG_BUTTON list[8];
  count = count < 8 ? count : 8;
  bool links = false;
  for (int i = 0; i < count; i++) {
    list[i] = (TASKDIALOG_BUTTON){100 + i, wide(buttons[i])};
    links |= wcschr(list[i].pszButtonText, L'\n') != NULL;
  }
  wchar_t *h = wide(heading), *t = wide(text);
  TASKDIALOGCONFIG c = {
    .cbSize = sizeof c, .hwndParent = hostHandle(), .hInstance = hostInstance(), .pszWindowTitle = L"superdream",
    .dwFlags = TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW | TDF_CALLBACK_TIMER | (links ? TDF_USE_COMMAND_LINKS : 0), .pfCallback = asking,
    .pszMainInstruction = h, .pszContent = t, .cButtons = count, .pButtons = list,
    .pszMainIcon = icon == HostError ? TD_ERROR_ICON : icon == HostWarning ? TD_WARNING_ICON : icon == HostShield ? TD_SHIELD_ICON : NULL};
  int pressed = 0;
  HRESULT r = TaskDialogIndirect(&c, &pressed, NULL, NULL);
  if (FAILED(r)) MessageBoxW(c.hwndParent, t, h, MB_OK);
  for (int i = 0; i < count; i++) free((void *)list[i].pszButtonText);
  free(h); free(t);
  return pressed >= 100 ? pressed - 100 : -1;
}

typedef struct { HostPoll poll; void *context; bool marquee, done; } Progress;

static HRESULT CALLBACK progressing(HWND h, UINT message, WPARAM w, LPARAM l, LONG_PTR data) {
  Progress *p = (Progress *)data;
  if (message == TDN_CREATED) {
    SendMessageW(h, TDM_SET_MARQUEE_PROGRESS_BAR, TRUE, 0);
    SendMessageW(h, TDM_SET_PROGRESS_BAR_MARQUEE, TRUE, 0);
    SendMessageW(h, TDM_SET_PROGRESS_BAR_RANGE, 0, MAKELPARAM(0, 1000));
    p->marquee = true;
  } else if (message == TDN_TIMER) {
    int permille = -1;
    char text[256] = "";
    p->done = p->poll(p->context, &permille, text, sizeof text);
    if ((permille < 0) != p->marquee) {
      p->marquee = permille < 0;
      SendMessageW(h, TDM_SET_MARQUEE_PROGRESS_BAR, p->marquee, 0);
      if (p->marquee) SendMessageW(h, TDM_SET_PROGRESS_BAR_MARQUEE, TRUE, 0);
    }
    if (permille >= 0) SendMessageW(h, TDM_SET_PROGRESS_BAR_POS, permille, 0);
    wchar_t *t = wide(text);
    SendMessageW(h, TDM_SET_ELEMENT_TEXT, TDE_CONTENT, (LPARAM)t);
    free(t);
    if (p->done) SendMessageW(h, TDM_CLICK_BUTTON, IDCANCEL, 0);
  }
  return S_OK;
}

bool hostProgress(const char *heading, HostPoll poll, void *context) {
  Progress p = {poll, context};
  wchar_t *h = wide(heading);
  TASKDIALOGCONFIG c = {
    .cbSize = sizeof c, .hwndParent = hostHandle(), .hInstance = hostInstance(), .pszWindowTitle = L"superdream",
    .dwFlags = TDF_SHOW_PROGRESS_BAR | TDF_CALLBACK_TIMER | TDF_ALLOW_DIALOG_CANCELLATION | TDF_CAN_BE_MINIMIZED, .dwCommonButtons = TDCBF_CANCEL_BUTTON,
    .pszMainInstruction = h, .pszContent = L" \n ", .pfCallback = progressing, .lpCallbackData = (LONG_PTR)&p};
  HRESULT r = TaskDialogIndirect(&c, NULL, NULL, NULL);
  if (FAILED(r)) {  // Never leave the work unobserved.
    int permille;
    char text[256];
    while (!(p.done = poll(context, &permille, text, sizeof text))) Sleep(100);
  }
  free(h);
  return p.done;
}

char *hostPick(int kind, const char *folder) {
  wchar_t path[4096] = L"", *start = wide(folder);
  OPENFILENAMEW o = {
    .lStructSize = sizeof o, .hwndOwner = hostHandle(), .lpstrFile = path, .nMaxFile = 4096, .lpstrInitialDir = start,
    .lpstrFilter = kind ? L"Graphics packs\0*.prismpack;*.dreampack\0All files\0*.*\0" : L"Game Boy games\0*.gba;*.gbc;*.gb\0All files\0*.*\0",
    .lpstrTitle = kind ? L"Choose a graphics pack" : L"Choose your game",
    .Flags = OFN_FILEMUSTEXIST | OFN_HIDEREADONLY | OFN_NOCHANGEDIR | OFN_EXPLORER};
  BOOL good = GetOpenFileNameW(&o);
  free(start);
  if (!good) return NULL;
  char *out = malloc(4096 * 3);
  WideCharToMultiByte(CP_UTF8, 0, path, -1, out, 4096 * 3, NULL, NULL);
  return out;
}

void hostAttachConsole(void) {
  // A program for the window subsystem has no console of its own. Redirected output already works.
  HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
  if ((out && out != INVALID_HANDLE_VALUE) || !AttachConsole(ATTACH_PARENT_PROCESS)) return;
  freopen("CONOUT$", "w", stdout);
  freopen("CONOUT$", "w", stderr);
}

static HANDLE claims[4];
// The graphics driver can hold a closing process back for good. The saves must be free by then.
void hostUnclaim(void) {
  for (int i = 0; i < 4; i++) if (claims[i]) { ReleaseMutex(claims[i]); CloseHandle(claims[i]); claims[i] = NULL; }
}
bool hostClaim(const char *name) {
  wchar_t *n = wide(name);
  HANDLE h = CreateMutexW(NULL, TRUE, n);  // released when the program ends
  DWORD error = GetLastError();
  free(n);
  if (h && error == ERROR_ALREADY_EXISTS) { CloseHandle(h); return false; }
  for (int i = 0; i < 4; i++) if (!claims[i]) { claims[i] = h; break; }
  return true;
}

bool hostLaunch(const char *program, const char *argument) {
  wchar_t *p = wide(program), *a = wide(argument);
  size_t n = wcslen(p) + (a ? wcslen(a) : 0) + 8;
  wchar_t *line = malloc(n * sizeof *line);
  // Windows paths cannot contain quotes.
  swprintf(line, n, a ? L"\"%ls\" \"%ls\"" : L"\"%ls\"", p, a);
  STARTUPINFOW s = {.cb = sizeof s};
  PROCESS_INFORMATION i;
  BOOL good = CreateProcessW(p, line, NULL, NULL, FALSE, 0, NULL, NULL, &s, &i);
  if (good) {
    AllowSetForegroundWindow(i.dwProcessId);
    CloseHandle(i.hThread);
    CloseHandle(i.hProcess);
  }
  free(p); free(a); free(line);
  return good;
}
