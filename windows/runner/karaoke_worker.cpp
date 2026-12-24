#include "karaoke_worker.h"

#include <flutter/dart_project.h>
#include <flutter/flutter_engine.h>
#include <windows.h>

#include <cstdlib>

bool IsKaraokeWorker(const std::vector<std::string>& arguments) {
  return arguments.size() == 1 && arguments.front() == "--karaoke-worker";
}

int RunKaraokeWorker() {
  // Its orders come that way: without them it would wait forever.
  if (::GetFileType(::GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE) {
    return EXIT_FAILURE;
  }
  // The music and the rest of the PC come first, but at full speed otherwise:
  // Windows 11 would keep a process without a window on the slow cores.
  ::SetPriorityClass(::GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
  PROCESS_POWER_THROTTLING_STATE speed{};
  speed.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
  speed.ControlMask = PROCESS_POWER_THROTTLING_EXECUTION_SPEED;
  ::SetProcessInformation(::GetCurrentProcess(), ProcessPowerThrottling,
                          &speed, sizeof(speed));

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
