#include "tray_icon.h"

#include <strsafe.h>

#include "resource.h"

TrayIcon::TrayIcon(HWND window, UINT message) {
  data_.cbSize = sizeof(data_);
  data_.hWnd = window;
  data_.uID = 1;
  data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data_.uCallbackMessage = message;
  data_.hIcon = static_cast<HICON>(::LoadImage(
      ::GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR));
  ::StringCchCopyW(data_.szTip, ARRAYSIZE(data_.szTip), L"Musync");
  Add();
}

TrayIcon::~TrayIcon() {
  ::Shell_NotifyIconW(NIM_DELETE, &data_);
  if (data_.hIcon) {
    ::DestroyIcon(data_.hIcon);
  }
}

void TrayIcon::Add() { ::Shell_NotifyIconW(NIM_ADD, &data_); }

void TrayIcon::SetTooltip(const std::wstring& tooltip) {
  // Cut to what the icon can hold.
  ::StringCchCopyW(data_.szTip, ARRAYSIZE(data_.szTip), tooltip.c_str());
  // Explorer may have been too busy to take the icon when it was offered.
  if (!::Shell_NotifyIconW(NIM_MODIFY, &data_)) {
    Add();
  }
}

void TrayIcon::Notify(const std::wstring& title, const std::wstring& text) {
  NOTIFYICONDATAW notice = data_;
  notice.uFlags = NIF_INFO;
  notice.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON | NIIF_NOSOUND;
  ::StringCchCopyW(notice.szInfoTitle, ARRAYSIZE(notice.szInfoTitle),
                   title.c_str());
  ::StringCchCopyW(notice.szInfo, ARRAYSIZE(notice.szInfo), text.c_str());
  ::Shell_NotifyIconW(NIM_MODIFY, &notice);
}

TrayCommand TrayIcon::ShowMenu(bool playing, bool lyrics_shown) {
  const HMENU menu = ::CreatePopupMenu();
  if (!menu) {
    return TrayCommand::kNone;
  }
  const auto add = [menu](TrayCommand command, const wchar_t* label,
                          UINT flags = 0) {
    ::AppendMenuW(menu, MF_STRING | flags, static_cast<UINT_PTR>(command),
                  label);
  };
  add(TrayCommand::kOpen, L"Ouvrir Musync");
  ::SetMenuDefaultItem(menu, static_cast<UINT>(TrayCommand::kOpen), FALSE);
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  add(TrayCommand::kPlayPause, playing ? L"Pause" : L"Lecture");
  add(TrayCommand::kNext, L"Morceau suivant");
  add(TrayCommand::kPrevious, L"Morceau pr\u00e9c\u00e9dent");
  add(TrayCommand::kLyrics, L"Paroles flottantes",
      lyrics_shown ? static_cast<UINT>(MF_CHECKED) : 0u);
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  add(TrayCommand::kQuit, L"Quitter");

  POINT mouse{};
  ::GetCursorPos(&mouse);
  // Without this pair of calls the menu stays open when the user clicks
  // elsewhere (see TrackPopupMenu's documentation).
  ::SetForegroundWindow(data_.hWnd);
  const BOOL chosen = ::TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN,
      mouse.x, mouse.y, 0, data_.hWnd, nullptr);
  ::PostMessage(data_.hWnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  return static_cast<TrayCommand>(chosen);
}
