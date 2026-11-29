#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

inline constexpr wchar_t kSingleInstanceMutex[] =
    L"Local\\io.github.seweratian.mimox.single_instance";
inline constexpr wchar_t kReadyEventName[] =
    L"Local\\io.github.seweratian.mimox.ready";
inline constexpr wchar_t kMainWindowTitle[] = L"MimoX";
inline constexpr ULONG_PTR kCopyDataActivate = 0x4D494D01;
inline constexpr ULONG_PTR kCopyDataDeepLink = 0x4D494D02;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void BringToFront(HWND hwnd) noexcept;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Channel used to notify Dart of window activation and incoming deep links.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> app_channel_;
  bool dart_link_ready_ = false;
  std::string pending_link_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
