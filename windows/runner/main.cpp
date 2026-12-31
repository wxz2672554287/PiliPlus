#include <cctype>
#include <cstdlib>
#include <string>

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "app_links/app_links_plugin_c_api.h"
#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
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
  if (const char* impeller = std::getenv("PILIPLUS_IMPELLER")) {
    std::string value(impeller);
    for (auto& c : value) {
      c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    if (value == "1" || value == "true" || value == "on") {
      project.set_impeller_switch(flutter::ImpellerSwitch::Enabled);
    }
  }

  // Optional GPU preference override for hybrid-graphics machines:
  //   PILIPLUS_GPU_PREFERENCE=high|low
  // Kept opt-in (default: no preference). media_kit creates its own ANGLE
  // D3D11 device on the default adapter, so forcing the Flutter engine onto a
  // different adapter may break shared-texture video rendering.
  if (const char* gpu_pref = std::getenv("PILIPLUS_GPU_PREFERENCE")) {
    std::string value(gpu_pref);
    for (auto& c : value) {
      c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    if (value == "high") {
      project.set_gpu_preference(
          flutter::GpuPreference::HighPerformancePreference);
    } else if (value == "low") {
      project.set_gpu_preference(flutter::GpuPreference::LowPowerPreference);
    }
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
