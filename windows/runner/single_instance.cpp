#include "single_instance.h"

#include "win32_window.h"

namespace {

constexpr wchar_t kMutexName[] = L"Local\\com.atamsphrow.musync";

// Tells our WM_COPYDATA messages from anybody else's.
constexpr ULONG_PTR kFilesHandedOver = 0x4D555359;  // "MUSY"

// The other process may be opening its window, or on its way out: ask again
// for that long before giving up.
constexpr int kAttempts = 50;
constexpr DWORD kPauseMs = 100;
constexpr UINT kAnswerMs = 3000;

// No file name can contain it.
constexpr char kSeparator = '\n';

bool HandOver(HWND window, const std::string& files) {
  DWORD process = 0;
  ::GetWindowThreadProcessId(window, &process);
  // Only the process being started may bring a window forward; it lets the
  // other one do it.
  ::AllowSetForegroundWindow(process);
  COPYDATASTRUCT data{kFilesHandedOver, static_cast<DWORD>(files.size()),
                      const_cast<char*>(files.data())};
  DWORD_PTR answer = 0;
  return ::SendMessageTimeout(window, WM_COPYDATA, 0,
                              reinterpret_cast<LPARAM>(&data),
                              SMTO_ABORTIFHUNG, kAnswerMs, &answer) != 0;
}

}  // namespace

bool BecomeOnlyInstance(const std::vector<std::string>& files,
                        const wchar_t* window_title) {
  std::string joined;
  for (const auto& file : files) {
    joined += file;
    joined += kSeparator;
  }
  for (int attempt = 0; attempt < kAttempts; attempt++) {
    // Kept open until the process ends, which is what holds the name.
    const HANDLE mutex = ::CreateMutex(nullptr, FALSE, kMutexName);
    if (!mutex || ::GetLastError() != ERROR_ALREADY_EXISTS) {
      return true;
    }
    ::CloseHandle(mutex);
    const HWND other = ::FindWindow(Win32Window::kClassName, window_title);
    if (other && HandOver(other, joined)) {
      return false;
    }
    ::Sleep(kPauseMs);
  }
  ::MessageBox(nullptr,
               L"Musync est d\u00e9j\u00e0 ouvert mais ne r\u00e9pond pas. "
               L"Fermez-le depuis le Gestionnaire des t\u00e2ches, puis "
               L"relancez-le.",
               window_title, MB_OK | MB_ICONWARNING);
  return false;
}

std::optional<std::vector<std::string>> FilesHandedOver(LPARAM lparam) {
  const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
  if (!data || data->dwData != kFilesHandedOver) {
    return std::nullopt;
  }
  std::vector<std::string> files;
  std::string file;
  const char* text = static_cast<const char*>(data->lpData);
  for (DWORD i = 0; i < data->cbData; i++) {
    if (text[i] == kSeparator) {
      files.push_back(file);
      file.clear();
    } else {
      file += text[i];
    }
  }
  return files;
}
