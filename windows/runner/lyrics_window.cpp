#include "lyrics_window.h"

#include <dwmapi.h>
#include <flutter/dart_project.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <algorithm>
#include <utility>

namespace {

// Sizes in logical pixels.
constexpr int kDefaultWidth = 640;
constexpr int kDefaultHeight = 136;
constexpr int kMinWidth = 320;
constexpr int kMinHeight = 96;
constexpr int kBottomMargin = 48;
// PlayerBar.height in Dart, the window's border and a little air.
constexpr int kPlayerBarHeight = 108;

// Windows 11's rounded corners; older versions ignore them.
constexpr DWORD kCornerPreference = 33;  // DWMWA_WINDOW_CORNER_PREFERENCE
constexpr DWORD kRoundCorners = 2;       // DWMWCP_ROUND

LONG Scaled(int logical, HWND window) {
  return static_cast<LONG>(logical * FlutterDesktopGetDpiForHWND(window) /
                           96.0);
}

RECT DefaultFrame(HWND window, HWND musync) {
  RECT area{};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &area, 0);
  const LONG width = Scaled(kDefaultWidth, window);
  const LONG left = area.left + (area.right - area.left - width) / 2;
  const LONG bottom = area.bottom - Scaled(kBottomMargin, window);
  RECT frame{left, bottom - Scaled(kDefaultHeight, window), left + width,
             bottom};
  // Not over the playback buttons.
  RECT bar{};
  RECT covered{};
  ::GetWindowRect(musync, &bar);
  bar.top = bar.bottom - Scaled(kPlayerBarHeight, musync);
  if (::IntersectRect(&covered, &frame, &bar)) {
    ::OffsetRect(&frame, 0, bar.top - frame.bottom);
  }
  return frame;
}

flutter::EncodableValue FrameValue(HWND window) {
  RECT frame{};
  ::GetWindowRect(window, &frame);
  return flutter::EncodableValue(flutter::EncodableList{
      flutter::EncodableValue(static_cast<int32_t>(frame.left)),
      flutter::EncodableValue(static_cast<int32_t>(frame.top)),
      flutter::EncodableValue(static_cast<int32_t>(frame.right)),
      flutter::EncodableValue(static_cast<int32_t>(frame.bottom)),
  });
}

}  // namespace

LyricsWindow::LyricsWindow(EventHandler on_event)
    : on_event_(std::move(on_event)) {}

// Here rather than in ~Win32Window, which no longer reaches OnDestroy below.
LyricsWindow::~LyricsWindow() { Destroy(); }

bool LyricsWindow::Open(const std::optional<RECT>& frame, HWND musync) {
  if (!GetHandle() &&
      !Create(L"Musync - paroles", Point(0, 0),
              Size(kDefaultWidth, kDefaultHeight), WS_POPUP,
              WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) {
    return false;
  }
  RECT place = frame.value_or(DefaultFrame(GetHandle(), musync));
  if (!::MonitorFromRect(&place, MONITOR_DEFAULTTONULL)) {
    place = DefaultFrame(GetHandle(), musync);
  }
  ::SetWindowPos(GetHandle(), HWND_TOPMOST, place.left, place.top,
                 place.right - place.left, place.bottom - place.top,
                 SWP_NOACTIVATE);
  wanted_ = true;
  Reveal();
  return true;
}

void LyricsWindow::Hide() {
  wanted_ = false;
  if (GetHandle()) {
    ::ShowWindow(GetHandle(), SW_HIDE);
  }
}

void LyricsWindow::Reveal() {
  // Not before its first image, or it would show whatever was there.
  if (wanted_ && drawn_ && GetHandle()) {
    ::ShowWindow(GetHandle(), SW_SHOWNOACTIVATE);
  }
}

void LyricsWindow::Send(const flutter::EncodableValue& content) {
  if (channel_) {
    channel_->InvokeMethod("content",
                           std::make_unique<flutter::EncodableValue>(content));
  }
}

bool LyricsWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  ::DwmSetWindowAttribute(GetHandle(), kCornerPreference, &kRoundCorners,
                          sizeof(kRoundCorners));

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint("lyricsWindowMain");
  const RECT area = GetClientArea();
  controller_ = std::make_unique<flutter::FlutterViewController>(
      area.right - area.left, area.bottom - area.top, project);
  if (!controller_->engine() || !controller_->view()) {
    return false;
  }
  channel_ = std::make_unique<flutter::MethodChannel<>>(
      controller_->engine()->messenger(), "musync/lyrics_window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    OnMethodCall(call, std::move(result));
  });
  SetChildContent(controller_->view()->GetNativeWindow(),
                  /*take_focus=*/false);
  controller_->engine()->SetNextFrameCallback([this]() {
    drawn_ = true;
    Reveal();
  });
  controller_->ForceRedraw();
  return true;
}

void LyricsWindow::OnDestroy() {
  channel_ = nullptr;
  controller_ = nullptr;
  drawn_ = false;
  Win32Window::OnDestroy();
}

void LyricsWindow::OnMethodCall(
    const flutter::MethodCall<>& call,
    std::unique_ptr<flutter::MethodResult<>> result) {
  const std::string& name = call.method_name();
  if (name == "dragStart") {
    StartDrag();
  } else if (name == "move") {
    Drag(/*resize=*/false);
  } else if (name == "resize") {
    Drag(/*resize=*/true);
  } else if (name == "dragEnd") {
    on_event_("lyricsFrame", FrameValue(GetHandle()));
  } else {
    // "ready", "close" and the playback buttons are for Musync itself.
    on_event_("lyricsEvent", flutter::EncodableValue(name));
  }
  result->Success();
}

void LyricsWindow::StartDrag() {
  ::GetCursorPos(&drag_mouse_);
  ::GetWindowRect(GetHandle(), &drag_frame_);
}

void LyricsWindow::Drag(bool resize) {
  POINT mouse;
  if (!::GetCursorPos(&mouse)) {
    return;
  }
  const LONG dx = mouse.x - drag_mouse_.x;
  const LONG dy = mouse.y - drag_mouse_.y;
  const LONG width = drag_frame_.right - drag_frame_.left;
  const LONG height = drag_frame_.bottom - drag_frame_.top;
  if (resize) {
    ::SetWindowPos(GetHandle(), nullptr, 0, 0,
                   std::max(width + dx, Scaled(kMinWidth, GetHandle())),
                   std::max(height + dy, Scaled(kMinHeight, GetHandle())),
                   SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
  } else {
    ::SetWindowPos(GetHandle(), nullptr, drag_frame_.left + dx,
                   drag_frame_.top + dy, 0, 0,
                   SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

LRESULT LyricsWindow::MessageHandler(HWND hwnd, UINT const message,
                                     WPARAM const wparam,
                                     LPARAM const lparam) noexcept {
  if (message == WM_CLOSE) {
    // Musync closes it, so that its button and the window agree.
    on_event_("lyricsEvent", flutter::EncodableValue("close"));
    return 0;
  }
  if (message == WM_MOUSEACTIVATE) {
    // A click works without taking the keyboard from the window being used.
    return MA_NOACTIVATE;
  }
  if (controller_) {
    const std::optional<LRESULT> result =
        controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
    if (result) {
      return *result;
    }
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
