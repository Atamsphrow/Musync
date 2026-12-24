#ifndef RUNNER_LYRICS_WINDOW_H_
#define RUNNER_LYRICS_WINDOW_H_

#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <functional>
#include <memory>
#include <optional>
#include <string>

#include "win32_window.h"

// The floating lyrics: a small borderless window that stays above the others
// and never takes the keyboard from them. It runs |lyricsWindowMain| in a
// Flutter engine of its own.
class LyricsWindow : public Win32Window {
 public:
  // What the window has to say to Musync: a method name and its argument.
  using EventHandler =
      std::function<void(const std::string&, const flutter::EncodableValue&)>;

  explicit LyricsWindow(EventHandler on_event);
  ~LyricsWindow() override;

  // Shows the window at |frame|, in physical pixels, or at the bottom of the
  // main screen, clear of |musync|'s player bar, when it is not given or no
  // longer on any screen. Creates it the first time; returns false if that
  // fails.
  bool Open(const std::optional<RECT>& frame, HWND musync);

  // Out of sight, ready to come back at once.
  void Hide();

  // Passes what to draw on to the window.
  void Send(const flutter::EncodableValue& content);

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void OnMethodCall(const flutter::MethodCall<>& call,
                    std::unique_ptr<flutter::MethodResult<>> result);

  // Remembers where a drag starts, then follows the mouse from there. Done
  // here because the window moves under the mouse: its own coordinates are no
  // reference.
  void StartDrag();
  void Drag(bool resize);

  void Reveal();

  EventHandler on_event_;
  std::unique_ptr<flutter::FlutterViewController> controller_;
  std::unique_ptr<flutter::MethodChannel<>> channel_;
  bool wanted_ = false;
  bool drawn_ = false;
  POINT drag_mouse_{};
  RECT drag_frame_{};
};

#endif  // RUNNER_LYRICS_WINDOW_H_
