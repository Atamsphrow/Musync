#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

#include "file_drop.h"
#include "lyrics_window.h"
#include "media_controls.h"
#include "tray_icon.h"
#include "win32_window.h"

// Musync's main window: a Flutter view, and what it asks of Windows through
// the "musync/window" channel (see lib/core/platform/desktop_window.dart).
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Passes |files| on to Musync, once it is ready for them.
  void OpenFiles(const std::vector<std::string>& files);

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;
  // Below this the player bar has no room left for its controls.
  Size MinimumSize() const override { return Size(760, 560); }

 private:
  void OnMethodCall(const flutter::MethodCall<>& call,
                    std::unique_ptr<flutter::MethodResult<>> result);

  // Covers the whole screen and keeps it on, or puts the window back.
  void SetFullScreen(bool full_screen);

  // Brings the window back in front, from the taskbar or the notification
  // area.
  void Reveal();

  // The window goes, the music stays: only the icon near the clock is left.
  void HideToTray();

  void SavePlacement();
  void OnTrayClick();

  // Says something to the Dart side.
  void Tell(const std::string& event,
            const flutter::EncodableValue& value = flutter::EncodableValue());

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<>> channel_;
  std::unique_ptr<LyricsWindow> lyrics_window_;
  std::unique_ptr<MediaControls> media_controls_;
  std::unique_ptr<FileDrop> file_drop_;

  // Present when closing the window must not stop the music.
  std::unique_ptr<TrayIcon> tray_icon_;
  bool playing_ = false;
  bool lyrics_shown_ = false;
  bool quitting_ = false;

  // Files opened before the Dart side asked for them.
  std::vector<std::string> waiting_files_;
  bool takes_files_ = false;

  // How to show the window the first time: maximized or not.
  int show_command_ = SW_SHOWNORMAL;

  bool full_screen_ = false;
  // Where the window was before it went full screen.
  WINDOWPLACEMENT windowed_{sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
