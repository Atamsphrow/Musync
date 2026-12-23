#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>
#include <variant>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

// A button of the media flyout, posted by MediaControls.
constexpr UINT kMediaButtonMessage = WM_APP + 1;

using flutter::EncodableList;
using flutter::EncodableValue;

// Argument |index| of |call|, a list, or nullptr when it is not a T.
template <typename T>
const T* Argument(const flutter::MethodCall<>& call, size_t index = 0) {
  const auto* list = call.arguments()
                         ? std::get_if<EncodableList>(call.arguments())
                         : nullptr;
  return list && index < list->size() ? std::get_if<T>(&(*list)[index])
                                      : nullptr;
}

// The four sides sent back by the lyrics window, if they are all there.
std::optional<RECT> FrameArgument(const flutter::MethodCall<>& call) {
  LONG sides[4];
  for (size_t i = 0; i < 4; i++) {
    const auto* side = Argument<int32_t>(call, i);
    if (!side) {
      return std::nullopt;
    }
    sides[i] = *side;
  }
  if (sides[2] <= sides[0] || sides[3] <= sides[1]) {
    return std::nullopt;
  }
  return RECT{sides[0], sides[1], sides[2], sides[3]};
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  channel_ = std::make_unique<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(), "musync/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    OnMethodCall(call, std::move(result));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnMethodCall(
    const flutter::MethodCall<>& call,
    std::unique_ptr<flutter::MethodResult<>> result) {
  const std::string& name = call.method_name();
  if (name == "setFullScreen") {
    const bool* full_screen = Argument<bool>(call);
    SetFullScreen(full_screen && *full_screen);
  } else if (name == "openLyrics") {
    if (!lyrics_window_) {
      lyrics_window_ = std::make_unique<LyricsWindow>(
          [this](const std::string& event, const EncodableValue& value) {
            if (channel_) {
              channel_->InvokeMethod(event,
                                     std::make_unique<EncodableValue>(value));
            }
          });
    }
    result->Success(EncodableValue(lyrics_window_->Open(FrameArgument(call))));
    return;
  } else if (name == "closeLyrics") {
    if (lyrics_window_) {
      lyrics_window_->Hide();
    }
  } else if (name == "lyrics") {
    if (lyrics_window_ && call.arguments()) {
      lyrics_window_->Send(*call.arguments());
    }
  } else if (name == "startMedia") {
    if (!media_controls_) {
      media_controls_ = std::make_unique<MediaControls>();
    }
    result->Success(EncodableValue(
        media_controls_->Start(GetHandle(), kMediaButtonMessage)));
    return;
  } else if (name == "mediaTrack") {
    const auto* title = Argument<std::string>(call, 0);
    const auto* artist = Argument<std::string>(call, 1);
    if (media_controls_ && title && artist) {
      media_controls_->SetTrack(*title, *artist);
    }
  } else if (name == "mediaPlaying") {
    const bool* playing = Argument<bool>(call);
    if (media_controls_ && playing) {
      media_controls_->SetPlaying(*playing);
    }
  } else if (name == "mediaCover") {
    const auto* image = Argument<std::vector<uint8_t>>(call);
    if (media_controls_) {
      media_controls_->SetCover(image ? *image : std::vector<uint8_t>());
    }
  } else {
    result->NotImplemented();
    return;
  }
  result->Success();
}

void FlutterWindow::SetFullScreen(bool full_screen) {
  if (full_screen == full_screen_) {
    return;
  }
  const HWND window = GetHandle();
  const LONG_PTR style = ::GetWindowLongPtr(window, GWL_STYLE);
  if (full_screen) {
    MONITORINFO monitor{sizeof(MONITORINFO)};
    if (!::GetWindowPlacement(window, &windowed_) ||
        !::GetMonitorInfo(
            ::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) {
      return;
    }
    const RECT& area = monitor.rcMonitor;
    ::SetWindowLongPtr(window, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
    ::SetWindowPos(window, HWND_TOP, area.left, area.top,
                   area.right - area.left, area.bottom - area.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    // Nobody touches the mouse while singing.
    ::SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED);
  } else {
    ::SetWindowLongPtr(window, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
    ::SetWindowPlacement(window, &windowed_);
    ::SetWindowPos(window, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
    ::SetThreadExecutionState(ES_CONTINUOUS);
  }
  full_screen_ = full_screen;
}

void FlutterWindow::OnDestroy() {
  media_controls_ = nullptr;
  lyrics_window_ = nullptr;
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case kMediaButtonMessage:
      if (const char* button = MediaControls::ButtonName(wparam);
          button && channel_) {
        channel_->InvokeMethod("mediaButton",
                               std::make_unique<EncodableValue>(button));
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
