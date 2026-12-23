// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZCORE_RUNTIME_PATH_H_
#define EZCORE_RUNTIME_PATH_H_

// Where the desktop runner looks for the ezCORE runtime library.
//
// The bundle installs libezcore_runtime.so beside the executable
// (cmake/ezcore_bundle.cmake), but the executable's RUNPATH is $ORIGIN/lib,
// which holds Flutter's own libraries and not the runtime. A bare-name
// dlopen() therefore only ever succeeded by accident: after Dart had already
// loaded the same library by its full path, the loader found it in memory.
// Depending on that order made the video bridge fail at startup in an
// installed app. The executable's own directory is searched first instead,
// the way lib/services/runtime_loader.dart resolves it for the Dart side, so
// both sides name the same file and the loader maps it once.

#include <string>
#include <vector>

namespace ezcore {

/// The file name the runtime is installed under.
inline const char* runtimeLibraryName() {
#if defined(_WIN32)
  return "libezcore_runtime.dll";
#else
  return "libezcore_runtime.so";
#endif
}

/// The directory part of [path], without its trailing separator; empty when
/// [path] has no directory part.
inline std::string dirName(const std::string& path) {
  const std::string::size_type slash = path.find_last_of("/\\");
  if (slash == std::string::npos) return std::string();
  if (slash == 0) return path.substr(0, 1);
  return path.substr(0, slash);
}

/// The runtime library paths to try, in order, for an executable at
/// [executablePath].
///
/// Beside the executable first (a bundle); the bare name last, which the
/// loader resolves in a development run started from the build tree with
/// LD_LIBRARY_PATH set. An empty [executablePath] leaves only the bare name.
inline std::vector<std::string> runtimeLibraryCandidates(
    const std::string& executablePath) {
  std::vector<std::string> out;
  const std::string dir = dirName(executablePath);
  if (!dir.empty()) out.push_back(dir + "/" + runtimeLibraryName());
  out.push_back(runtimeLibraryName());
  return out;
}

}  // namespace ezcore

#endif  // EZCORE_RUNTIME_PATH_H_
