#include "flutter_window.h"
#include "fullscreen_utils.h"
#include "external_player_utils.h"
#include "shortcut_utils.h"

#include <optional>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/plugin_registrar_windows.h>
#include <windows.h>
#include <commctrl.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

// The engine turns on semantics the first time any UIA/MSAA client sends
// WM_GETOBJECT to the Flutter view, and never turns them off again. Answering
// with the system default keeps the accessibility bridge from ever being
// created, which avoids the engine's AXTree crashes
// (flutter/flutter#175041).
LRESULT CALLBACK FlutterViewSubclassProc(HWND hwnd, UINT message,
                                         WPARAM wparam, LPARAM lparam,
                                         UINT_PTR subclass_id, DWORD_PTR) {
  switch (message) {
    case WM_GETOBJECT:
      return DefWindowProc(hwnd, message, wparam, lparam);
    case WM_NCDESTROY:
      RemoveWindowSubclass(hwnd, FlutterViewSubclassProc, subclass_id);
      break;
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  HWND flutter_view = flutter_controller_->view()->GetNativeWindow();
  SetWindowSubclass(flutter_view, FlutterViewSubclassProc, 0, 0);
  SetChildContent(flutter_view);

  // Removed automatic window show to let window_manager plugin control visibility
  // This prevents window flashing during startup
  // flutter_controller_->engine()->SetNextFrameCallback([&]() {
  //   this->Show();
  // });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  // Register Intent MethodChannel
  RegisterIntentChannel();

  // Register Storage MethodChannel
  RegisterStorageChannel();

  // Register Shortcut MethodChannel
  RegisterShortcutChannel();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

// Intent MethodChannel setup
void FlutterWindow::RegisterIntentChannel() {
  auto window_channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.predidit.kazumi/intent",
          &flutter::StandardMethodCodec::GetInstance());

  window_channel->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name().compare("enterFullscreen") == 0) {
      FullscreenUtils::EnterNativeFullscreen(GetHandle());
      result->Success();
    } else if (call.method_name().compare("exitFullscreen") == 0) {
      FullscreenUtils::ExitNativeFullscreen(GetHandle());
      result->Success();
    } else if (call.method_name().compare("openWithMime") == 0) {
      const auto* arguments = call.arguments()
          ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
      const std::string* url = nullptr;
      if (arguments) {
        const auto entry = arguments->find(flutter::EncodableValue("url"));
        if (entry != arguments->end()) url = std::get_if<std::string>(&entry->second);
      }
      if (!url || url->empty() || url->find('\0') != std::string::npos ||
          url->find_first_of("\r\n") != std::string::npos) {
        result->Error("InvalidArguments", "Expected a non-empty single-line URL");
        return;
      }
      const auto opened = ExternalPlayerUtils::OpenWithPlayer(*url);
      if (opened.error_code) {
        result->Error(opened.error_code, "Unable to open external player",
                      flutter::EncodableValue(static_cast<int64_t>(opened.system_error)));
        return;
      }
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}

// Storage MethodChannel setup
void FlutterWindow::RegisterStorageChannel() {
  auto storage_channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "com.predidit.kazumi/storage",
          &flutter::StandardMethodCodec::GetInstance());

  storage_channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name().compare("getAvailableStorage") == 0) {
      const auto* arguments = std::get_if<flutter::EncodableMap>(call.arguments());
      const std::string* path_str = nullptr;
      if (arguments) {
        const auto path_it = arguments->find(flutter::EncodableValue("path"));
        if (path_it != arguments->end()) {
          path_str = std::get_if<std::string>(&path_it->second);
        }
      }
      if (!path_str || path_str->empty() ||
          path_str->find('\0') != std::string::npos) {
        result->Success(flutter::EncodableValue(static_cast<int64_t>(-1)));
        return;
      }

      const int length = MultiByteToWideChar(
          CP_UTF8, MB_ERR_INVALID_CHARS, path_str->c_str(), -1, nullptr, 0);
      if (length == 0) {
        result->Success(flutter::EncodableValue(static_cast<int64_t>(-1)));
        return;
      }
      std::wstring path(length, L'\0');
      if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path_str->c_str(),
                              -1, path.data(), length) != length) {
        result->Success(flutter::EncodableValue(static_cast<int64_t>(-1)));
        return;
      }
      path.resize(length - 1);
      for (auto& character : path) {
        if (character == L'/') character = L'\\';
      }
      // Keep the full directory, including mount points; UNC queries need a separator.
      if (path.back() != L'\\') path += L'\\';

      ULARGE_INTEGER free_bytes_available{};
      if (GetDiskFreeSpaceExW(path.c_str(), &free_bytes_available, nullptr, nullptr)) {
        result->Success(flutter::EncodableValue(static_cast<int64_t>(free_bytes_available.QuadPart)));
      } else {
        result->Success(flutter::EncodableValue(static_cast<int64_t>(-1)));
      }
    } else {
      result->NotImplemented();
    }
  });
}

// Shortcut MethodChannel setup
void FlutterWindow::RegisterShortcutChannel() {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "com.predidit.kazumi/shortcut",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "createDesktopShortcut") {
      result->NotImplemented();
      return;
    }

    bool success = ShortcutUtils::CreateDesktopShortcut(L"Kazumi", L"Kazumi - Anime Player");
    if (success) {
      result->Success(flutter::EncodableValue(true));
    } else {
      result->Error("Failed", "Failed to create desktop shortcut");
    }
  });
}
