#include "karaoke_worker.h"

#include <flutter/dart_project.h>
#include <flutter/flutter_engine.h>
#include <windows.h>

#include <cstdlib>
#include <thread>

namespace {

constexpr char kOption[] = "--karaoke-worker";

// How long, in milliseconds, the Dart side has to end this process by itself.
// Here rather than in the function: Visual C++ does not let a lambda use a
// local constant it does not capture.
constexpr DWORD kGrace = 5000;

// Ends this process once Musync, which is |musync_id|, is gone, whatever it is
// doing: a graphics card may never answer. The Dart side sees to it otherwise,
// and has a while to.
void EndWithMusync(DWORD musync_id) {
  const HANDLE musync = ::OpenProcess(SYNCHRONIZE, FALSE, musync_id);
  if (!musync) {
    return;
  }
  std::thread([musync] {
    ::WaitForSingleObject(musync, INFINITE);
    ::Sleep(kGrace);
    ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
  }).detach();
}

// Lets the screen be drawn first: the calculations may be made by the same
// graphics card. Nothing Windows documents for programs, hence looked for.
void YieldGraphicsCard() {
  constexpr int kBelowNormal = 1;
  using SetPriority = LONG(WINAPI*)(HANDLE, int);
  const HMODULE gdi = ::GetModuleHandle(L"gdi32.dll");
  const auto set_priority =
      gdi ? reinterpret_cast<SetPriority>(::GetProcAddress(
                gdi, "D3DKMTSetProcessSchedulingPriorityClass"))
          : nullptr;
  if (set_priority) {
    set_priority(::GetCurrentProcess(), kBelowNormal);
  }
}

}  // namespace

bool IsKaraokeWorker(const std::vector<std::string>& arguments) {
  return arguments.size() == 2 && arguments.front() == kOption;
}

int RunKaraokeWorker(const std::vector<std::string>& arguments) {
  // Its orders come that way: without them it would wait forever.
  if (::GetFileType(::GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE) {
    return EXIT_FAILURE;
  }
  EndWithMusync(std::strtoul(arguments.back().c_str(), nullptr, 10));
  // The music and the rest of the PC come first, but at full speed otherwise:
  // Windows 11 would keep a process without a window on the slow cores.
  ::SetPriorityClass(::GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
  PROCESS_POWER_THROTTLING_STATE speed{};
  speed.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
  speed.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
  ::SetProcessInformation(::GetCurrentProcess(), ProcessPowerThrottling,
                          &speed, sizeof(speed));
  YieldGraphicsCard();

  flutter::DartProject project(L"data");
  flutter::FlutterEngine engine(project);
  if (!engine.Run("karaokeWorkerMain")) {
    return EXIT_FAILURE;
  }
  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }
  return EXIT_SUCCESS;
}
