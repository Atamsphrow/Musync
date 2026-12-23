#ifndef RUNNER_FILE_DROP_H_
#define RUNNER_FILE_DROP_H_

#include <windows.h>

#include <functional>
#include <string>
#include <vector>

// Lets files be dropped on a window from Explorer. The thread must have
// called OleInitialize.
class FileDrop {
 public:
  // Called with true while files are held over the window, then false.
  using HoverHandler = std::function<void(bool)>;
  // Called with the UTF-8 paths dropped.
  using DropHandler = std::function<void(const std::vector<std::string>&)>;

  FileDrop(HWND window, HoverHandler on_hover, DropHandler on_drop);
  ~FileDrop();

  FileDrop(const FileDrop&) = delete;
  FileDrop& operator=(const FileDrop&) = delete;

 private:
  HWND window_;
};

#endif  // RUNNER_FILE_DROP_H_
