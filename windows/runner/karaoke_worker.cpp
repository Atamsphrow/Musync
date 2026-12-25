#include "karaoke_worker.h"

#include <flutter/dart_project.h>
#include <flutter/flutter_engine.h>
#include <windows.h>

#include <cstdlib>
#include <thread>

namespace {

// Ends this process once Musync is gone, whatever it is doing: a graphics card
// may never answer. The Dart side sees to it otherwise, and has a while to.
void EndWithMusync(HANDLE orders) {
  constexpr DWORD kEvery = 1000;
  constexpr DWORD kGrace = 5000;
  std::thread([orders] {
    while (::PeekNamedPipe(orders, nullptr, 0, nullptr, nullptr, nullptr)) {
      ::Sleep(kEvery);
    }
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
  return arguments.size() == 1 && arguments.front() == "--karaoke-worker";
}

int RunKaraokeWorker() {
  // Its orders come that way: without them it would wait forever.
  const HANDLE orders = ::GetStdHandle(STD_INPUT_HANDLE);
  if (::GetFileType(orders) != FILE_TYPE_PIPE) {
    return EXIT_FAILURE;
  }
  EndWithMusync(orders);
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
