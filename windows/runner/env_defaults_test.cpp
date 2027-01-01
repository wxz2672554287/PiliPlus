// Lightweight standalone check for runner::EnsureDefaultMpvHrtNever().
//
// No C++ test framework is configured in this repository. Run manually, e.g.:
//   g++ -std=c++17 windows/runner/env_defaults_test.cpp -o env_defaults_test.exe
//   ./env_defaults_test.exe
// or compile the same file with MSVC (it needs _CRT_SECURE_NO_WARNINGS only
// because the test itself calls getenv to verify the CRT environment).
#ifdef _MSC_VER
#define _CRT_SECURE_NO_WARNINGS
#endif

#include "env_defaults.h"

#include <cstdio>
#include <cstdlib>
#include <string>

namespace {

int failures = 0;

void Expect(bool condition, const char* message) {
  if (!condition) {
    ++failures;
    std::printf("FAIL: %s\n", message);
  }
}

std::string Win32Value() {
  const DWORD required = ::GetEnvironmentVariableW(L"MPV_HRT", nullptr, 0);
  if (required == 0) {
    return std::string();
  }
  std::wstring value(required, L'\0');
  const DWORD written = ::GetEnvironmentVariableW(
      L"MPV_HRT", &value[0], static_cast<DWORD>(value.size()));
  value.resize(written);
  // Test values are ASCII.
  std::string result;
  for (wchar_t c : value) {
    result.push_back(static_cast<char>(c));
  }
  return result;
}

std::string CrtValue() {
  const char* value = std::getenv("MPV_HRT");
  return value == nullptr ? std::string() : std::string(value);
}

void SetBoth(const char* value) {
  if (value == nullptr) {
    ::SetEnvironmentVariableW(L"MPV_HRT", nullptr);
    ::_putenv_s("MPV_HRT", "");
    return;
  }
  const std::wstring wide(value, value + std::char_traits<char>::length(value));
  ::SetEnvironmentVariableW(L"MPV_HRT", wide.c_str());
  ::_putenv_s("MPV_HRT", value);
}

void CheckApplied(const char* label, bool expected_applied) {
  const bool applied = runner::EnsureDefaultMpvHrtNever();
  Expect(applied == expected_applied, label);
  Expect(Win32Value() == "never", "Win32 environment must be MPV_HRT=never");
  Expect(CrtValue() == "never", "CRT getenv must see MPV_HRT=never");
}

void CheckPreserved(const char* value) {
  SetBoth(value);
  const bool applied = runner::EnsureDefaultMpvHrtNever();
  Expect(!applied, "explicit override must not be reported as applied");
  Expect(Win32Value() == value, "explicit override must be preserved in Win32 env");
  Expect(CrtValue() == value, "explicit override must be preserved in CRT env");
}

}  // namespace

int main() {
  // Unset.
  SetBoth(nullptr);
  Expect(::GetEnvironmentVariableW(L"MPV_HRT", nullptr, 0) == 0,
         "test setup: unset Win32 MPV_HRT");
  CheckApplied("unset MPV_HRT defaults to never", true);
  // Calling again must keep "never" and treat it as already explicit.
  Expect(!runner::EnsureDefaultMpvHrtNever(),
         "second call must not overwrite/claim applied");
  Expect(Win32Value() == "never" && CrtValue() == "never",
         "default never must remain set");

  // Present but empty.
  ::SetEnvironmentVariableW(L"MPV_HRT", L"");
  ::_putenv_s("MPV_HRT", "");
  CheckApplied("empty MPV_HRT defaults to never", true);

  // Explicit values of any non-empty form must survive unchanged.
  CheckPreserved("auto");
  CheckPreserved("perwait");
  CheckPreserved("always");
  CheckPreserved("never");
  CheckPreserved("perwait+playback");
  CheckPreserved("custom-value");
  CheckPreserved(" ");

  if (failures == 0) {
    std::printf("PASS: env_defaults_test\n");
    return 0;
  }
  std::printf("FAILED: %d check(s)\n", failures);
  return 1;
}
