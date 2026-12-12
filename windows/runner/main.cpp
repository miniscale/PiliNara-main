#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "app_links/app_links_plugin_c_api.h"
#include "flutter_window.h"
#include "utils.h"

namespace {
class ScopedComApartment {
 public:
  ScopedComApartment() : result_(::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)) {}
  ~ScopedComApartment() { if (SUCCEEDED(result_)) ::CoUninitialize(); }
  bool initialized() const { return SUCCEEDED(result_); }
 private:
  HRESULT result_;
};
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Explicit cleanup exits before app_links, Flutter or any top-level window.
  const bool unregister_notifications =
      lottery_notifications::LotteryNotifications::IsUnregisterLaunch(command_line);
  if (unregister_notifications) {
    ScopedComApartment apartment;
    if (!apartment.initialized()) return EXIT_FAILURE;
    const HRESULT cleanup = lottery_notifications::LotteryNotifications::
        UnregisterPersistentIdentity();
    if (FAILED(cleanup)) {
      ::OutputDebugStringW(L"PiliNara notification registration cleanup failed.\n");
      return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
  }

  // A COM activation process must register its class factory even if another
  // instance exists. Notification activation only opens the application.
  if (!lottery_notifications::LotteryNotifications::IsActivationLaunch(command_line) &&
      SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // The apartment outlives the window, engine and notification callbacks.
  ScopedComApartment apartment;
  if (!apartment.initialized()) {
    ::OutputDebugStringW(L"PiliNara COM apartment initialization failed.\n");
    return EXIT_FAILURE;
  }

  // Set the toast/taskbar identity before creating any application HWND.
  if (FAILED(lottery_notifications::LotteryNotifications::InitializeProcessIdentity())) {
    ::OutputDebugStringW(L"PiliNara notification process identity unavailable.\n");
  }

  flutter::DartProject project(L"data");

  // https://github.com/flutter/flutter/issues/188635
  // https://github.com/flutter/flutter/issues/191050
  // https://github.com/flutter/flutter/issues/191069
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"pilinara", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg{};
  int message_status = 0;
  while ((message_status = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  return message_status == -1 ? EXIT_FAILURE : EXIT_SUCCESS;
}
