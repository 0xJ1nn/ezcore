// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZCORE_RUNTIME_PATH_H_
#define EZCORE_RUNTIME_PATH_H_

#include <string>
#include <vector>

namespace ezcore {

/// Where to look for the runtime library, in order, for the program at
/// [executable]: beside it, where the bundle installs it, then by bare name
/// for a development run with LD_LIBRARY_PATH set. The program's own search
/// path covers only lib/, and Dart loads the same file by its full path.
inline std::vector<std::string> runtimeLibraryCandidates(
    const std::string& executable) {
  const std::string name = "libezcore_runtime.so";
  const std::string::size_type slash = executable.rfind('/');
  if (slash == std::string::npos) return {name};
  return {executable.substr(0, slash + 1) + name, name};
}

}  // namespace ezcore

#endif  // EZCORE_RUNTIME_PATH_H_
