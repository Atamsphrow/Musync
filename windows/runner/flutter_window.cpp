#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>
#include <variant>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"
#include "utils.h"
#include "window_placement.h"

namespace {

// A button of the media flyout, posted by MediaControls.
constexpr UINT kMediaButtonMessage = WM_APP + 1;
// A click on the icon near the clock.
constexpr UINT kTrayMessage = WM_APP + 2;

// Broadcast when Explorer restarts, its icons gone.
UINT TaskbarCreatedMessage() {
  static const UINT message = ::RegisterWindowMessage(L"TaskbarCreated");
  return message;
}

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

EncodableValue PathList(const std::vector<std::string>& paths) {
  EncodableList list;
  for (const auto& path : paths) {
    list.push_back(EncodableValue(path));
  }
  return EncodableValue(list);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  show_command_ = RestoreWindowPlacement(GetHandle());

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
  file_drop_ = std::make_unique<FileDrop>(
      flutter_controller_->view()->GetNativeWindow(),
      [this](bool hovering) { Tell("filesHover", EncodableValue(hovering)); },
      [this](const std::vector<std::string>& files) {
        ::SetForegroundWindow(GetHandle());
        OpenFiles(files);
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    ::ShowWindow(GetHandle(), show_command_);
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
  } else if (name == "minimize") {
    // Hidden near the clock, it is already out of the way.
    if (::IsWindowVisible(GetHandle())) {
      ::ShowWindow(GetHandle(), SW_MINIMIZE);
    }
  } else if (name == "reveal") {
    Reveal();
  } else if (name == "openLyrics") {
    if (!lyrics_window_) {
      lyrics_window_ = std::make_unique<LyricsWindow>(
          [this](const std::string& event, const EncodableValue& value) {
            Tell(event, value);
          });
    }
    result->Success(EncodableValue(
        lyrics_window_->Open(FrameArgument(call), GetHandle())));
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
  } else if (name == "takeFiles") {
    // From now on they are sent as they come.
    takes_files_ = true;
    result->Success(PathList(std::exchange(waiting_files_, {})));
    return;
  } else if (name == "tray") {
    const bool* enabled = Argument<bool>(call, 0);
    const auto* tooltip = Argument<std::string>(call, 1);
    const bool* playing = Argument<bool>(call, 2);
    const bool* lyrics = Argument<bool>(call, 3);
    playing_ = playing && *playing;
    lyrics_shown_ = lyrics && *lyrics;
    if (!enabled || !*enabled) {
      tray_icon_ = nullptr;
      // Without its icon a hidden window could not be reached any more.
      if (!::IsWindowVisible(GetHandle())) {
        Reveal();
      }
    } else {
      if (!tray_icon_) {
        tray_icon_ = std::make_unique<TrayIcon>(GetHandle(), kTrayMessage);
      }
      if (tooltip) {
        tray_icon_->SetTooltip(Utf16FromUtf8(*tooltip));
      }
    }
  } else if (name == "quit") {
    quitting_ = true;
    ::PostMessage(GetHandle(), WM_CLOSE, 0, 0);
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

void FlutterWindow::Tell(const std::string& event,
                         const EncodableValue& value) {
  if (channel_) {
    channel_->InvokeMethod(event, std::make_unique<EncodableValue>(value));
  }
}

void FlutterWindow::OpenFiles(const std::vector<std::string>& files) {
  if (files.empty()) {
    return;
  }
  if (takes_files_) {
    Tell("openFiles", PathList(files));
  } else {
    waiting_files_.insert(waiting_files_.end(), files.begin(), files.end());
  }
}

void FlutterWindow::Reveal() {
  const HWND window = GetHandle();
  if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  ::SetForegroundWindow(window);
}

void FlutterWindow::HideToTray() {
  Tell("hidden");
  ::ShowWindow(GetHandle(), SW_HIDE);
  if (FirstTime(L"TrayNoticeShown")) {
    tray_icon_->Notify(
        L"Musync est toujours l\u00e0",
        L"La musique continue. Cliquez sur cette ic\u00f4ne pour revenir, ou "
        L"faites un clic droit pour quitter.");
  }
}

void FlutterWindow::SavePlacement() {
  // Hidden, it was saved on the way out.
  if (!::IsWindowVisible(GetHandle())) {
    return;
  }
  WINDOWPLACEMENT placement{sizeof(WINDOWPLACEMENT)};
  if (::GetWindowPlacement(GetHandle(), &placement)) {
    SaveWindowPlacement(placement);
  }
}

void FlutterWindow::OnTrayClick() {
  switch (tray_icon_->ShowMenu(playing_, lyrics_shown_)) {
    case TrayCommand::kNone:
      break;
    case TrayCommand::kOpen:
      Reveal();
      break;
    case TrayCommand::kPlayPause:
      Tell("trayAction", EncodableValue("playPause"));
      break;
    case TrayCommand::kNext:
      Tell("trayAction", EncodableValue("next"));
      break;
    case TrayCommand::kPrevious:
      Tell("trayAction", EncodableValue("previous"));
      break;
    case TrayCommand::kLyrics:
      Tell("trayAction", EncodableValue("lyrics"));
      break;
    case TrayCommand::kQuit:
      quitting_ = true;
      ::PostMessage(GetHandle(), WM_CLOSE, 0, 0);
      break;
  }
}

void FlutterWindow::OnDestroy() {
  file_drop_ = nullptr;
  tray_icon_ = nullptr;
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
  // Before Flutter, which would take the closing for the end of the app.
  switch (message) {
    case WM_CLOSE:
      SetFullScreen(false);
      SavePlacement();
      if (tray_icon_ && !quitting_) {
        HideToTray();
        return 0;
      }
      break;
    case WM_ENDSESSION:
      // Windows is shutting down, or Musync's installer asks for the place.
      if (wparam) {
        SetFullScreen(false);
        SavePlacement();
        ::DestroyWindow(hwnd);
      }
      return 0;
  }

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
      if (const char* button = MediaControls::ButtonName(wparam)) {
        Tell("mediaButton", EncodableValue(button));
      }
      return 0;
    case kTrayMessage:
      if (lparam == WM_LBUTTONUP) {
        Reveal();
      } else if (lparam == WM_RBUTTONUP && tray_icon_) {
        OnTrayClick();
      }
      return 0;
    case WM_COPYDATA:
      // Musync was started again: with files to play, or just to see it.
      if (const auto files = FilesHandedOver(lparam)) {
        Reveal();
        OpenFiles(*files);
        return TRUE;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  if (message == TaskbarCreatedMessage() && tray_icon_) {
    tray_icon_->Add();
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
