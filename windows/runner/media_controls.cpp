#include "media_controls.h"

#include <roapi.h>
#include <shcore.h>
#include <shlwapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <windows.storage.streams.h>
#include <winstring.h>
#include <wrl/event.h>
#include <wrl/ftm.h>
#include <wrl/implements.h>

namespace {

namespace media = ABI::Windows::Media;
namespace streams = ABI::Windows::Storage::Streams;
using Microsoft::WRL::ComPtr;

using ButtonHandler = ABI::Windows::Foundation::ITypedEventHandler<
    media::SystemMediaTransportControls*,
    media::SystemMediaTransportControlsButtonPressedEventArgs*>;

// A Windows Runtime string made from UTF-8.
class RuntimeString {
 public:
  explicit RuntimeString(const std::string& utf8) {
    const int size = static_cast<int>(utf8.size());
    const int length =
        ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), size, nullptr, 0);
    std::wstring wide(static_cast<size_t>(length), L'\0');
    ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), size, wide.data(), length);
    ::WindowsCreateString(wide.data(), static_cast<UINT32>(wide.size()),
                          &value_);
  }
  explicit RuntimeString(const wchar_t* text) {
    ::WindowsCreateString(text, static_cast<UINT32>(::wcslen(text)), &value_);
  }
  ~RuntimeString() { ::WindowsDeleteString(value_); }

  RuntimeString(const RuntimeString&) = delete;
  RuntimeString& operator=(const RuntimeString&) = delete;

  HSTRING get() const { return value_; }

 private:
  HSTRING value_ = nullptr;
};

ComPtr<streams::IRandomAccessStreamReference> StreamOf(
    const std::vector<uint8_t>& image) {
  ComPtr<streams::IRandomAccessStreamReference> reference;
  ComPtr<IStream> memory;
  memory.Attach(
      ::SHCreateMemStream(image.data(), static_cast<UINT>(image.size())));
  if (!memory) {
    return reference;
  }
  ComPtr<streams::IRandomAccessStream> stream;
  if (FAILED(::CreateRandomAccessStreamOverStream(memory.Get(), BSOS_DEFAULT,
                                                  IID_PPV_ARGS(&stream)))) {
    return reference;
  }
  ComPtr<streams::IRandomAccessStreamReferenceStatics> factory;
  const RuntimeString name(
      RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference);
  if (SUCCEEDED(
          ::RoGetActivationFactory(name.get(), IID_PPV_ARGS(&factory)))) {
    factory->CreateFromStream(stream.Get(), &reference);
  }
  return reference;
}

}  // namespace

MediaControls::~MediaControls() {
  if (controls_) {
    controls_->remove_ButtonPressed(button_token_);
    controls_->put_IsEnabled(false);
  }
}

bool MediaControls::Start(HWND window, UINT message) {
  if (controls_) {
    return true;
  }
  ComPtr<ISystemMediaTransportControlsInterop> interop;
  const RuntimeString name(
      RuntimeClass_Windows_Media_SystemMediaTransportControls);
  if (FAILED(::RoGetActivationFactory(name.get(), IID_PPV_ARGS(&interop)))) {
    return false;
  }
  ComPtr<media::ISystemMediaTransportControls> controls;
  if (FAILED(interop->GetForWindow(window, IID_PPV_ARGS(&controls))) ||
      FAILED(controls->get_DisplayUpdater(&updater_))) {
    return false;
  }

  // Callable from any thread, hence FtmBase.
  auto handler = Microsoft::WRL::Callback<Microsoft::WRL::Implements<
      Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
      ButtonHandler, Microsoft::WRL::FtmBase>>(
      [window, message](
          media::ISystemMediaTransportControls*,
          media::ISystemMediaTransportControlsButtonPressedEventArgs* args)
          -> HRESULT {
        media::SystemMediaTransportControlsButton button;
        const HRESULT result = args->get_Button(&button);
        if (SUCCEEDED(result)) {
          ::PostMessage(window, message, static_cast<WPARAM>(button), 0);
        }
        return result;
      });
  if (!handler ||
      FAILED(controls->add_ButtonPressed(handler.Get(), &button_token_))) {
    updater_.Reset();
    return false;
  }

  controls->put_IsPlayEnabled(true);
  controls->put_IsPauseEnabled(true);
  controls->put_IsNextEnabled(true);
  controls->put_IsPreviousEnabled(true);
  controls->put_IsEnabled(true);
  controls_ = controls;
  return true;
}

void MediaControls::SetTrack(const std::string& title,
                             const std::string& artist) {
  if (!controls_) {
    return;
  }
  updater_->put_Type(media::MediaPlaybackType_Music);
  ComPtr<media::IMusicDisplayProperties> music;
  if (FAILED(updater_->get_MusicProperties(&music))) {
    return;
  }
  music->put_Title(RuntimeString(title).get());
  music->put_Artist(RuntimeString(artist).get());
  updater_->Update();
}

void MediaControls::SetPlaying(bool playing) {
  if (controls_) {
    controls_->put_PlaybackStatus(playing ? media::MediaPlaybackStatus_Playing
                                          : media::MediaPlaybackStatus_Paused);
  }
}

void MediaControls::SetCover(const std::vector<uint8_t>& image) {
  if (!controls_) {
    return;
  }
  const auto cover = image.empty()
                         ? ComPtr<streams::IRandomAccessStreamReference>()
                         : StreamOf(image);
  updater_->put_Thumbnail(cover.Get());
  updater_->Update();
}

// static
const char* MediaControls::ButtonName(WPARAM button) {
  switch (static_cast<media::SystemMediaTransportControlsButton>(button)) {
    case media::SystemMediaTransportControlsButton_Play:
      return "play";
    case media::SystemMediaTransportControlsButton_Pause:
      return "pause";
    case media::SystemMediaTransportControlsButton_Next:
      return "next";
    case media::SystemMediaTransportControlsButton_Previous:
      return "previous";
    default:
      return nullptr;
  }
}
