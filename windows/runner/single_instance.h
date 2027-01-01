#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

#include <optional>
#include <string>
#include <vector>

// Makes this process the only Musync, for as long as it lives. When another
// one already runs, hands it |files| (UTF-8 paths, possibly none), brings its
// window forward and returns false: this process has nothing left to do.
bool BecomeOnlyInstance(const std::vector<std::string>& files,
                        const wchar_t* window_title);

// The files another process handed over, if that is what the WM_COPYDATA
// message in |lparam| carries.
std::optional<std::vector<std::string>> FilesHandedOver(LPARAM lparam);

#endif  // RUNNER_SINGLE_INSTANCE_H_
