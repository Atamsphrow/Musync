#include "window_placement.h"

#include <algorithm>

namespace {

constexpr wchar_t kKey[] = L"Software\\com.atamsphrow\\Musync";
constexpr wchar_t kPlacement[] = L"WindowPlacement";

void Center(HWND window) {
  RECT area{};
  RECT frame{};
  if (!::SystemParametersInfo(SPI_GETWORKAREA, 0, &area, 0) ||
      !::GetWindowRect(window, &frame)) {
    return;
  }
  const LONG width = std::min(frame.right - frame.left, area.right - area.left);
  const LONG height =
      std::min(frame.bottom - frame.top, area.bottom - area.top);
  ::SetWindowPos(window, nullptr,
                 area.left + (area.right - area.left - width) / 2,
                 area.top + (area.bottom - area.top - height) / 2, width,
                 height, SWP_NOZORDER | SWP_NOACTIVATE);
}

}  // namespace

int RestoreWindowPlacement(HWND window) {
  WINDOWPLACEMENT placement{};
  DWORD size = sizeof(placement);
  const LSTATUS read =
      ::RegGetValue(HKEY_CURRENT_USER, kKey, kPlacement, RRF_RT_REG_BINARY,
                    nullptr, &placement, &size);
  if (read != ERROR_SUCCESS || size != sizeof(placement) ||
      placement.length != sizeof(placement) ||
      !::MonitorFromRect(&placement.rcNormalPosition, MONITOR_DEFAULTTONULL)) {
    Center(window);
    return SW_SHOWNORMAL;
  }
  // Closed from the taskbar while minimized, it comes back as it was before.
  const bool maximized = placement.showCmd == SW_SHOWMAXIMIZED ||
                         (placement.showCmd == SW_SHOWMINIMIZED &&
                          (placement.flags & WPF_RESTORETOMAXIMIZED) != 0);
  placement.flags = 0;
  placement.showCmd = SW_HIDE;
  // Twice: on its way to a screen of another scale, Windows resizes it.
  ::SetWindowPlacement(window, &placement);
  ::SetWindowPlacement(window, &placement);
  return maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
}

void SaveWindowPlacement(const WINDOWPLACEMENT& placement) {
  ::RegSetKeyValue(HKEY_CURRENT_USER, kKey, kPlacement, REG_BINARY, &placement,
                   sizeof(placement));
}

bool FirstTime(const wchar_t* name) {
  if (::RegGetValue(HKEY_CURRENT_USER, kKey, name, RRF_RT_REG_DWORD, nullptr,
                    nullptr, nullptr) == ERROR_SUCCESS) {
    return false;
  }
  const DWORD done = 1;
  ::RegSetKeyValue(HKEY_CURRENT_USER, kKey, name, REG_DWORD, &done,
                   sizeof(done));
  return true;
}
