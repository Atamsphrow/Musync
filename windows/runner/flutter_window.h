#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "lyrics_window.h"
#include "media_controls.h"
#include "win32_window.h"

// Musync's main window: a Flutter view, and what it asks of Windows through
// the "musync/window" channel (see lib/core/platform/desktop_window.dart).
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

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

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<>> channel_;
  std::unique_ptr<LyricsWindow> lyrics_window_;
  std::unique_ptr<MediaControls> media_controls_;

  bool full_screen_ = false;
  // Where the window was before it went full screen.
  WINDOWPLACEMENT windowed_{sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
