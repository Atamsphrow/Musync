#ifndef RUNNER_MEDIA_CONTROLS_H_
#define RUNNER_MEDIA_CONTROLS_H_

#include <windows.h>
#include <windows.media.h>
#include <wrl/client.h>

#include <cstdint>
#include <string>
#include <vector>

// The track in Windows' own media flyout, and the multimedia keys, which
// Windows hands to it whichever window is in front.
class MediaControls {
 public:
  MediaControls() = default;
  ~MediaControls();

  MediaControls(const MediaControls&) = delete;
  MediaControls& operator=(const MediaControls&) = delete;

  // Declares |window| as a player. A pressed button is posted to it as
  // |message|, with the SystemMediaTransportControlsButton in WPARAM: Windows
  // announces it on a thread of its own. Returns false when the system has no
  // such controls.
  bool Start(HWND window, UINT message);

  void SetTrack(const std::string& title, const std::string& artist);
  void SetPlaying(bool playing);

  // An encoded picture (JPEG, PNG...); empty for none.
  void SetCover(const std::vector<uint8_t>& image);

  // Name of a posted button for the Dart side, or nullptr for one Musync does
  // not offer.
  static const char* ButtonName(WPARAM button);

 private:
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls>
      controls_;
  Microsoft::WRL::ComPtr<
      ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater>
      updater_;
  EventRegistrationToken button_token_{};
};

#endif  // RUNNER_MEDIA_CONTROLS_H_
