#include <cctype>
#include <cstdlib>
#include <string>

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "app_links/app_links_plugin_c_api.h"
#include "env_defaults.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

// Reads an environment variable without the deprecated CRT getenv
// (MSVC /WX reports C4996 for getenv). Returns an empty string when unset,
// empty, or longer than the Win32 API can report.
std::string ReadEnvironmentVariable(const char* name) {
  const DWORD size = ::GetEnvironmentVariableA(name, nullptr, 0);
  if (size == 0) {
    return std::string();
  }
  std::string value(size, '\0');
  const DWORD written =
      ::GetEnvironmentVariableA(name, &value[0], size);
  if (written == 0 || written >= size) {
    return std::string();
  }
  value.resize(written);
  return value;
}

std::string ToLowerAscii(std::string value) {
  for (auto& c : value) {
    c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  }
  return value;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Do this before creating the Flutter engine or loading any plugins/libmpv.
  // libmpv reads MPV_HRT through getenv() during player initialization; keeping
  // its old per-wait timer-resolution requests away from Flutter's 1 ms timer
  // prevents the post-video frame-pacing slowdown (mpv issue #18776).
  runner::EnsureDefaultMpvHrtNever();

  if (SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  // https://github.com/flutter/flutter/issues/188635
  // https://github.com/flutter/flutter/issues/191050
  // https://github.com/flutter/flutter/issues/191069
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  // Opt-in Impeller for UI raster A/B experiments:
  //   PILIPLUS_IMPELLER=1|true|on
  // Default stays Disabled (Skia + ANGLE/D3D11) to keep the current behavior.
  const std::string impeller =
      ToLowerAscii(ReadEnvironmentVariable("PILIPLUS_IMPELLER"));
  if (impeller == "1" || impeller == "true" || impeller == "on") {
    project.set_impeller_switch(flutter::ImpellerSwitch::Enabled);
  }

  // Optional GPU preference override for hybrid-graphics machines:
  //   PILIPLUS_GPU_PREFERENCE=high|low
  // Kept opt-in (default: no preference). media_kit creates its own ANGLE
  // D3D11 device on the default adapter, so forcing the Flutter engine onto a
  // different adapter may break shared-texture video rendering.
  const std::string gpu_pref =
      ToLowerAscii(ReadEnvironmentVariable("PILIPLUS_GPU_PREFERENCE"));
  if (gpu_pref == "high") {
    project.set_gpu_preference(
        flutter::GpuPreference::HighPerformancePreference);
  } else if (gpu_pref == "low") {
    project.set_gpu_preference(flutter::GpuPreference::LowPowerPreference);
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"piliplus", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
