#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <cctype>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

bool StartsWithCaseInsensitive(const std::string& text,
                               const std::string& prefix) {
  if (text.size() < prefix.size()) {
    return false;
  }
  for (size_t i = 0; i < prefix.size(); ++i) {
    const unsigned char a = static_cast<unsigned char>(text[i]);
    const unsigned char b = static_cast<unsigned char>(prefix[i]);
    if (std::tolower(a) != std::tolower(b)) {
      return false;
    }
  }
  return true;
}

std::string FindDeepLinkArg(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (StartsWithCaseInsensitive(arg, "clash://") ||
        StartsWithCaseInsensitive(arg, "mimox://")) {
      return arg;
    }
  }
  return {};
}

bool ForwardToRunningInstance(const std::string& deep_link) {
  HWND existing = nullptr;
  for (int attempt = 0; attempt < 20; ++attempt) {
    existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kMainWindowTitle);
    if (existing != nullptr) {
      break;
    }
    ::Sleep(100);
  }
  if (existing == nullptr) {
    return false;
  }

  DWORD pid = 0;
  ::GetWindowThreadProcessId(existing, &pid);
  if (pid != 0) {
    ::AllowSetForegroundWindow(pid);
  }

  COPYDATASTRUCT cds{};
  if (!deep_link.empty()) {
    cds.dwData = kCopyDataDeepLink;
    cds.cbData = static_cast<DWORD>(deep_link.size());
    cds.lpData = const_cast<char*>(deep_link.data());
  } else {
    cds.dwData = kCopyDataActivate;
    cds.cbData = 0;
    cds.lpData = nullptr;
  }

  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                        reinterpret_cast<LPARAM>(&cds), SMTO_ABORTIFHUNG, 5000,
                        &result);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  const bool is_demo = std::find(command_line_arguments.begin(),
                                 command_line_arguments.end(),
                                 "--demo") != command_line_arguments.end();
  HANDLE instance_mutex = nullptr;
  if (!is_demo) {
    instance_mutex = ::CreateMutexW(nullptr, FALSE, kSingleInstanceMutex);
    if (instance_mutex != nullptr &&
        ::GetLastError() == ERROR_ALREADY_EXISTS) {
      ForwardToRunningInstance(FindDeepLinkArg(command_line_arguments));
      ::CloseHandle(instance_mutex);
      return EXIT_SUCCESS;
    }
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1320, 860);
  const wchar_t* title = is_demo ? L"MimoX (Demo)" : kMainWindowTitle;
  if (!window.Create(title, origin, size)) {
    ::CoUninitialize();
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  return EXIT_SUCCESS;
}
