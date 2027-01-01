#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <shellapi.h>

#include <string>

// What the menu of the icon offers.
enum class TrayCommand {
  kNone,
  kOpen,
  kPlayPause,
  kNext,
  kPrevious,
  kLyrics,
  kQuit,
};

// Musync's icon near the clock. Clicks are sent to |window| as |message|,
// with the mouse message in LPARAM.
class TrayIcon {
 public:
  TrayIcon(HWND window, UINT message);
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  // Puts the icon there; again after Explorer has restarted.
  void Add();

  void SetTooltip(const std::wstring& tooltip);

  // Shows a message next to the icon.
  void Notify(const std::wstring& title, const std::wstring& text);

  // Opens the menu at the mouse and waits for the choice.
  TrayCommand ShowMenu(bool playing, bool lyrics_shown);

 private:
  NOTIFYICONDATAW data_{};
};

#endif  // RUNNER_TRAY_ICON_H_
