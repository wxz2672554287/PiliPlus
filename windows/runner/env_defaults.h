#ifndef RUNNER_ENV_DEFAULTS_H_
#define RUNNER_ENV_DEFAULTS_H_

#include <windows.h>

#include <cstdlib>

namespace runner {

// mpv's older Windows per-wait timer-resolution handling calls
// NtSetTimerResolution(1 ms, FALSE) when a wait ends. A process only keeps one
// timer-resolution request, so that call can also clear Flutter's
// timeBeginPeriod(1) request and slow down frame scheduling after video playback.
// Setting MPV_HRT=never keeps libmpv from touching timer resolution at all.
//
// Respect explicit user/test overrides: only an unset or empty MPV_HRT is
// replaced. Both the Win32 environment block and this executable's CRT
// environment are updated; libmpv is loaded later and reads the variable via
// getenv during mpv initialization.
inline bool EnsureDefaultMpvHrtNever() {
  // GetEnvironmentVariableW returns the required size including the terminating
  // null when the buffer is null/zero. A value of 0 (unset) or 1 (empty value)
  // means there is no explicit setting to preserve.
  const DWORD required =
      ::GetEnvironmentVariableW(L"MPV_HRT", nullptr, 0);
  if (required > 1) {
    return false;
  }

  ::SetEnvironmentVariableW(L"MPV_HRT", L"never");
  ::_putenv_s("MPV_HRT", "never");
  return true;
}

}  // namespace runner

#endif  // RUNNER_ENV_DEFAULTS_H_
