#ifndef RUNNER_KARAOKE_WORKER_H_
#define RUNNER_KARAOKE_WORKER_H_

#include <string>
#include <vector>

// Whether Musync started this process to take the voice out of a song: with
// « --karaoke-worker », then the number of its own process.
bool IsKaraokeWorker(const std::vector<std::string>& arguments);

// Runs the Dart side of it, without a window, until it ends the process.
int RunKaraokeWorker(const std::vector<std::string>& arguments);

#endif  // RUNNER_KARAOKE_WORKER_H_
