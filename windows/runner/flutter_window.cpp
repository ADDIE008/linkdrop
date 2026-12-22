#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shobjidl.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// Shows the Windows "Open" dialog and returns the chosen paths.
flutter::EncodableList PickPaths(HWND owner, bool folder) {
  flutter::EncodableList paths;
  IFileOpenDialog* dialog = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&dialog)))) {
    return paths;
  }
  DWORD options = 0;
  dialog->GetOptions(&options);
  options |= FOS_FORCEFILESYSTEM;
  options |= folder ? FOS_PICKFOLDERS : FOS_ALLOWMULTISELECT;
  dialog->SetOptions(options);
  IShellItemArray* items = nullptr;
  if (SUCCEEDED(dialog->Show(owner)) && SUCCEEDED(dialog->GetResults(&items))) {
    DWORD count = 0;
    items->GetCount(&count);
    for (DWORD i = 0; i < count; i++) {
      IShellItem* item = nullptr;
      if (FAILED(items->GetItemAt(i, &item))) continue;
      PWSTR path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
        paths.push_back(flutter::EncodableValue(Utf8FromUtf16(path)));
        ::CoTaskMemFree(path);
      }
      item->Release();
    }
    items->Release();
  }
  dialog->Release();
  return paths;
}

constexpr UINT kTrayMessage = WM_APP + 1;

std::wstring Utf16FromUtf8(const std::string& text) {
  int length = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                     static_cast<int>(text.size()), nullptr, 0);
  std::wstring wide(length, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        wide.data(), length);
  return wide;
}

NOTIFYICONDATAW TrayIcon(HWND window) {
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = 1;
  return data;
}

// Shows a Windows notification, unless the user is already looking at us.
void Notify(HWND window, const std::string& title, const std::string& text) {
  if (::GetForegroundWindow() == window) return;
  NOTIFYICONDATAW data = TrayIcon(window);
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  data.uCallbackMessage = kTrayMessage;
  data.hIcon = reinterpret_cast<HICON>(::GetClassLongPtr(window, GCLP_HICON));
  wcsncpy_s(data.szTip, L"LinkDrop", _TRUNCATE);
  ::Shell_NotifyIconW(NIM_ADD, &data);  // Fails harmlessly if already there.
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO;
  wcsncpy_s(data.szInfoTitle, Utf16FromUtf8(title).c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, Utf16FromUtf8(text).c_str(), _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
  FLASHWINFO flash = {sizeof(flash), window, FLASHW_TRAY | FLASHW_TIMERNOFG, 3,
                      0};
  ::FlashWindowEx(&flash);
}

std::string Argument(const flutter::EncodableValue* arguments,
                     const char* name) {
  if (!arguments) return "";
  const auto* map = std::get_if<flutter::EncodableMap>(arguments);
  if (!map) return "";
  const auto found = map->find(flutter::EncodableValue(name));
  if (found == map->end()) return "";
  const auto* text = std::get_if<std::string>(&found->second);
  return text ? *text : "";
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
  dialogs_ = std::make_unique<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(), "linkdrop/dialogs",
      &flutter::StandardMethodCodec::GetInstance());
  dialogs_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "notify") {
      Notify(GetHandle(), Argument(call.arguments(), "title"),
             Argument(call.arguments(), "text"));
      result->Success();
      return;
    }
    const bool folder = call.method_name() == "pickFolder";
    if (!folder && call.method_name() != "pickFiles") {
      result->NotImplemented();
      return;
    }
    result->Success(flutter::EncodableValue(PickPaths(GetHandle(), folder)));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  ::DragAcceptFiles(GetHandle(), TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  NOTIFYICONDATAW tray = TrayIcon(GetHandle());
  ::Shell_NotifyIconW(NIM_DELETE, &tray);
  dialogs_ = nullptr;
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
    case WM_DROPFILES: {
      const HDROP drop = reinterpret_cast<HDROP>(wparam);
      flutter::EncodableList paths;
      const UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      for (UINT i = 0; i < count; i++) {
        std::wstring path(::DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0');
        ::DragQueryFileW(drop, i, path.data(),
                         static_cast<UINT>(path.size()));
        paths.push_back(flutter::EncodableValue(Utf8FromUtf16(path.c_str())));
      }
      ::DragFinish(drop);
      if (dialogs_) {
        dialogs_->InvokeMethod(
            "dropped", std::make_unique<flutter::EncodableValue>(paths));
      }
      return 0;
    }
    case kTrayMessage:
      if (lparam == NIN_BALLOONUSERCLICK || lparam == WM_LBUTTONUP) {
        ::ShowWindow(hwnd, SW_RESTORE);
        ::SetForegroundWindow(hwnd);
      }
      return 0;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
