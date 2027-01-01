#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

// Where the user left the window, kept in the registry.

// Puts the hidden |window| back there or, the first time and when that screen
// is gone, in the middle of the main screen. Returns the ShowWindow command
// that shows it as it was: maximized or not.
int RestoreWindowPlacement(HWND window);

// Remembers |placement| for the next launch.
void SaveWindowPlacement(const WINDOWPLACEMENT& placement);

// Whether this is the first call ever for |name|, on this computer.
bool FirstTime(const wchar_t* name);

#endif  // RUNNER_WINDOW_PLACEMENT_H_
