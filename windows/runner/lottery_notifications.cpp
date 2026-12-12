#include "lottery_notifications.h"
#include "lottery_notification_text.h"

#include <appmodel.h>
#include <notificationactivationcallback.h>
#include <propkey.h>
#include <propvarutil.h>
#include <roapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <VersionHelpers.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <wrl.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <cstdio>
#include <utility>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

namespace lottery_notifications {
namespace {
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Callback;
using Microsoft::WRL::Make;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;
using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::Wrappers::HString;
namespace N = ABI::Windows::UI::Notifications;
namespace X = ABI::Windows::Data::Xml::Dom;
using Value = flutter::EncodableValue;
using Result = flutter::MethodResult<Value>;
// Shutdown completes this receipt while the engine still exists. Any resumed
// stack after a nested COM message pump then sees done and cannot reply twice.
struct Receipt {
  std::unique_ptr<Result> result;
  bool done = false;
  explicit Receipt(std::unique_ptr<Result> value) : result(std::move(value)) {}
  void Success(const Value& value) {
    if (done) return;
    done = true; result->Success(value);
  }
  void Error(const std::string& code, const std::string& message) {
    if (done) return;
    done = true; result->Error(code, message);
  }
  void NotImplemented() {
    if (done) return;
    done = true; result->NotImplemented();
  }
};
constexpr wchar_t kAumid[] = L"PiliNara.Desktop.Lottery";
constexpr wchar_t kClsidText[] = L"{B08B19A7-73B9-4ACB-923D-A9D9B5D625EA}";
constexpr wchar_t kLaunch[] = L"--lottery-toast-activation";
const CLSID kClsid = {0xb08b19a7, 0x73b9, 0x4acb,
                     {0x92, 0x3d, 0xa9, 0xd9, 0xb5, 0xd6, 0x25, 0xea}};
constexpr UINT kEventMessage = WM_APP + 0x379;
constexpr size_t kMaxToasts = 32;
constexpr size_t kMaxEvents = 128;
constexpr ULONGLONG kLifetimeMs = 10 * 60 * 1000;
// No external pointers in posted messages, so failed posts and HWND reuse cannot
// leak payloads. The owner drains its shared, bounded queue on the UI thread.
struct Event { unsigned long long id; int kind; HRESULT hr; };
struct Mailbox {
  std::mutex mutex;
  HWND window = nullptr;
  bool stopped = false;
  std::deque<Event> events;
  HRESULT Push(Event event) {
    std::lock_guard<std::mutex> lock(mutex);
    if (stopped || !window) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
    if (events.size() >= kMaxEvents) {
      OutputDebugStringW(L"Lottery toast event queue full; event rejected\n");
      return HRESULT_FROM_WIN32(ERROR_NOT_ENOUGH_QUOTA);
    }
    events.push_back(event);
    if (!PostMessageW(window, kEventMessage, 0, 0)) {
      const HRESULT hr = HRESULT_FROM_WIN32(GetLastError());
      events.pop_back();
      return hr;
    }
    return S_OK;
  }
};
void Diagnose(const char* operation, HRESULT hr) {
  char text[240] = {};
  sprintf_s(text, "Lottery toast: %s HRESULT=0x%08lX\n", operation,
            static_cast<unsigned long>(hr));
  OutputDebugStringA(text);
}
HRESULT LastErrorHr() {
  const DWORD error = GetLastError();
  return HRESULT_FROM_WIN32(error ? error : ERROR_GEN_FAILURE);
}
std::wstring RegistryPath() {
  return std::wstring(L"Software\\Classes\\CLSID\\") + kClsidText + L"\\LocalServer32";
}
HRESULT ExePath(std::wstring* out) {
  wchar_t buffer[32768] = {};
  DWORD count = GetModuleFileNameW(nullptr, buffer, ARRAYSIZE(buffer));
  if (!count) return LastErrorHr();
  if (count >= ARRAYSIZE(buffer)) return HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
  *out = std::wstring(buffer, count);
  return S_OK;
}
std::wstring ServerCommand(const std::wstring& exe) {
  return L"\"" + exe + L"\" " + kLaunch;
}
HRESULT ShortcutPath(std::wstring* out) {
  PWSTR programs = nullptr;
  HRESULT hr = SHGetKnownFolderPath(FOLDERID_Programs, KF_FLAG_DONT_VERIFY,
                                    nullptr, &programs);
  if (SUCCEEDED(hr)) {
    if (!programs) hr = E_UNEXPECTED;
    else *out = std::wstring(programs) + L"\\PiliNara Lottery Notifications.lnk";
  }
  CoTaskMemFree(programs);
  return hr;
}
struct Variant {
  PROPVARIANT value;
  Variant() { PropVariantInit(&value); }
  ~Variant() { PropVariantClear(&value); }
};
// Explicit cleanup requires strict ownership: a matching AUMID alone
// cannot authorize removal of a relocated executable or modified launch args.
// Return S_OK + absent for missing artifacts, failures for unknown ownership.
bool MissingRegistration(LSTATUS error) {
  return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
}
HRESULT OwnShortcutForRemoval(const std::wstring& path,
                              const std::wstring& exe, bool* present) {
  *present = false;
  DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) {
    DWORD error = GetLastError();
    return MissingRegistration(error) ? S_OK : HRESULT_FROM_WIN32(error);
  }
  if (attrs & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
    return E_ACCESSDENIED;
  ComPtr<IShellLinkW> link;
  HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&link));
  if (FAILED(hr)) return hr;
  ComPtr<IPersistFile> file;
  if (FAILED(hr = link.As(&file))) return hr;
  if (FAILED(hr = file->Load(path.c_str(), STGM_READ))) return hr;
  wchar_t target[32768] = {};
  hr = link->GetPath(target, ARRAYSIZE(target), nullptr, SLGP_RAWPATH);
  if (FAILED(hr)) return hr;
  if (hr != S_OK) return E_ACCESSDENIED;
  // Byte-for-byte UTF-16 comparison is intentionally conservative. Equivalent
  // but differently cased/normalized paths require explicit ownership repair.
  if (wcscmp(target, exe.c_str()) != 0)
    return E_ACCESSDENIED;
  ComPtr<IPropertyStore> store;
  if (FAILED(hr = link.As(&store))) return hr;
  Variant appid, clsid, arguments;
  if (FAILED(hr = store->GetValue(PKEY_AppUserModel_ID, &appid.value))) return hr;
  if (FAILED(hr = store->GetValue(PKEY_AppUserModel_ToastActivatorCLSID, &clsid.value))) return hr;
  // GetArguments may silently truncate: retrieve the allocated full property.
  // VT_EMPTY is the persisted representation of a link with no arguments too.
  if (FAILED(hr = store->GetValue(PKEY_Link_Arguments, &arguments.value))) return hr;
  const bool empty_arguments = arguments.value.vt == VT_EMPTY ||
      (arguments.value.vt == VT_LPWSTR && arguments.value.pwszVal &&
       arguments.value.pwszVal[0] == L'\0');
  if (!empty_arguments || appid.value.vt != VT_LPWSTR || !appid.value.pwszVal ||
      wcscmp(appid.value.pwszVal, kAumid) != 0 || clsid.value.vt != VT_CLSID ||
      !clsid.value.puuid || !IsEqualCLSID(*clsid.value.puuid, kClsid))
    return E_ACCESSDENIED;
  *present = true;
  return S_OK;
}
struct RegistryKey {
  HKEY value = nullptr;
  ~RegistryKey() { if (value) RegCloseKey(value); }
  RegistryKey() = default;
  RegistryKey(const RegistryKey&) = delete;
  RegistryKey& operator=(const RegistryKey&) = delete;
};
// Called read-only by status/show. Missing or stale registration is denied;
// unexpected I/O/COM failures remain errors, never disguised as permission denial.
HRESULT CheckRegistration(const std::wstring& exe, bool* valid) {
  *valid = false;
  std::wstring path;
  HRESULT hr = ShortcutPath(&path);
  if (FAILED(hr)) return hr;
  DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) {
    DWORD error = GetLastError();
    return (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND)
        ? S_OK : HRESULT_FROM_WIN32(error);
  }
  if (attrs & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))
    return S_OK;
  ComPtr<IShellLinkW> link;
  hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                        IID_PPV_ARGS(&link));
  if (FAILED(hr)) return hr;
  ComPtr<IPersistFile> persist;
  if (FAILED(hr = link.As(&persist))) return hr;
  if (FAILED(hr = persist->Load(path.c_str(), STGM_READ))) return hr;
  wchar_t target[32768] = {};
  hr = link->GetPath(target, ARRAYSIZE(target), nullptr, SLGP_RAWPATH);
  if (FAILED(hr)) return hr;
  if (hr != S_OK || wcscmp(target, exe.c_str()) != 0) return S_OK;
  ComPtr<IPropertyStore> store;
  if (FAILED(hr = link.As(&store))) return hr;
  Variant appid, clsid, arguments;
  if (FAILED(hr = store->GetValue(PKEY_AppUserModel_ID, &appid.value))) return hr;
  if (FAILED(hr = store->GetValue(PKEY_AppUserModel_ToastActivatorCLSID, &clsid.value))) return hr;
  // Read the complete property: fixed-buffer GetArguments can truncate.
  if (FAILED(hr = store->GetValue(PKEY_Link_Arguments, &arguments.value))) return hr;
  const bool empty_arguments = arguments.value.vt == VT_EMPTY ||
      (arguments.value.vt == VT_LPWSTR && arguments.value.pwszVal &&
       arguments.value.pwszVal[0] == L'\0');
  if (!empty_arguments || appid.value.vt != VT_LPWSTR || !appid.value.pwszVal ||
      wcscmp(appid.value.pwszVal, kAumid) != 0 || clsid.value.vt != VT_CLSID ||
      !clsid.value.puuid || !IsEqualCLSID(*clsid.value.puuid, kClsid)) return S_OK;
  RegistryKey key;
  LSTATUS status = RegOpenKeyExW(HKEY_CURRENT_USER, RegistryPath().c_str(), 0,
      KEY_QUERY_VALUE, &key.value);
  if (MissingRegistration(status)) return S_OK;
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  const std::wstring expected = ServerCommand(exe);
  // Require the exact raw REG_SZ bytes written by registration, including NUL.
  std::vector<wchar_t> actual(expected.size() + 1, L'\0');
  DWORD bytes = static_cast<DWORD>(actual.size() * sizeof(wchar_t)), type = 0;
  status = RegQueryValueExW(key.value, nullptr, nullptr, &type,
      reinterpret_cast<BYTE*>(actual.data()), &bytes);
  if (MissingRegistration(status) || status == ERROR_MORE_DATA) return S_OK;
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  *valid = type == REG_SZ && bytes == actual.size() * sizeof(wchar_t) &&
      actual.back() == L'\0' &&
      std::wstring(actual.data(), actual.size() - 1) == expected;
  return S_OK;
}
HRESULT OwnServerForRemoval(HKEY key, const std::wstring& exe, bool* present) {
  *present = false;
  const std::wstring expected = ServerCommand(exe);
  // Require exactly the format written by RegisterIdentity, including trailing
  // NUL, type and byte length; embedded NUL/trailing data cannot pass wcscmp.
  std::vector<wchar_t> actual(expected.size() + 1, L'\0');
  DWORD bytes = static_cast<DWORD>(actual.size() * sizeof(wchar_t));
  DWORD type = 0;
  LSTATUS status = RegQueryValueExW(key, nullptr, nullptr, &type,
      reinterpret_cast<BYTE*>(actual.data()), &bytes);
  if (MissingRegistration(status)) return S_OK;
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  if (type != REG_SZ || bytes != actual.size() * sizeof(wchar_t) ||
      actual.back() != L'\0' ||
      std::wstring(actual.data(), actual.size() - 1) != expected)
    return E_ACCESSDENIED;
  *present = true;
  return S_OK;
}
// Check both artifacts before making any deletion. Recheck each immediately
// before its destructive operation. This reduces stale checks, but these APIs
// do NOT provide compare-and-delete transactions against other processes.
HRESULT RemovePersistentIdentity() {
  std::wstring exe, shortcut;
  HRESULT hr = ExePath(&exe);
  if (FAILED(hr)) return hr;
  if (FAILED(hr = ShortcutPath(&shortcut))) return hr;
  bool has_shortcut = false, has_server = false;
  if (FAILED(hr = OwnShortcutForRemoval(shortcut, exe, &has_shortcut))) {
    Diagnose("Unregister shortcut ownership (nothing removed)", hr); return hr;
  }
  RegistryKey key;
  LSTATUS status = RegOpenKeyExW(HKEY_CURRENT_USER, RegistryPath().c_str(), 0,
      KEY_QUERY_VALUE, &key.value);
  if (!MissingRegistration(status) && status != ERROR_SUCCESS) {
    hr = HRESULT_FROM_WIN32(status);
    Diagnose("Unregister open LocalServer32 (nothing removed)", hr); return hr;
  }
  if (key.value && FAILED(hr = OwnServerForRemoval(key.value, exe, &has_server))) {
    Diagnose("Unregister server ownership (nothing removed)", hr); return hr;
  }
  // Do not demand write access for an already absent default value. If it is
  // present, acquire deletion access and revalidate before deleting anything.
  RegistryKey delete_key;
  if (has_server) {
    status = RegOpenKeyExW(HKEY_CURRENT_USER, RegistryPath().c_str(), 0,
        KEY_QUERY_VALUE | KEY_SET_VALUE, &delete_key.value);
    if (MissingRegistration(status)) has_server = false;
    else if (status != ERROR_SUCCESS) {
      hr = HRESULT_FROM_WIN32(status);
      Diagnose("Unregister deletion access (nothing removed)", hr); return hr;
    } else if (FAILED(hr = OwnServerForRemoval(delete_key.value, exe, &has_server))) {
      Diagnose("Unregister deletion ownership (nothing removed)", hr); return hr;
    }
  }
  if (has_shortcut) {
    if (FAILED(hr = OwnShortcutForRemoval(shortcut, exe, &has_shortcut))) {
      Diagnose("Unregister shortcut recheck (nothing removed)", hr); return hr;
    }
    if (has_shortcut && !DeleteFileW(shortcut.c_str())) {
      DWORD error = GetLastError();
      if (!MissingRegistration(error)) {
        hr = HRESULT_FROM_WIN32(error);
        Diagnose("Unregister DeleteFileW (nothing removed)", hr); return hr;
      }
    }
  }
  // The dedicated .lnk may now be gone. Report later errors as partial cleanup;
  // never recreate it as a rollback that might overwrite a concurrent writer.
  if (has_server) {
    if (FAILED(hr = OwnServerForRemoval(delete_key.value, exe, &has_server))) {
      Diagnose("Unregister server recheck (shortcut may already be removed)", hr); return hr;
    }
    if (has_server) {
      status = RegDeleteValueW(delete_key.value, nullptr);  // Default value ONLY.
      if (status != ERROR_SUCCESS && !MissingRegistration(status)) {
        hr = HRESULT_FROM_WIN32(status);
        Diagnose("Unregister default value (shortcut may already be removed)", hr); return hr;
      }
    }
  }
  // Never delete a registry key/tree: foreign named values/subkeys survive.
  return S_OK;
}

// Registration must prove the same ownership as removal before replacing any
// existing artifact. Unknown/foreign resources require manual reconciliation;
// moving the executable does not authorize taking over the old registration.
HRESULT CheckIdentityForRegistration(const std::wstring& path,
                                     const std::wstring& exe) {
  bool present = false;
  HRESULT hr = OwnShortcutForRemoval(path, exe, &present);
  if (FAILED(hr)) return hr;
  RegistryKey key;
  LSTATUS status = RegOpenKeyExW(HKEY_CURRENT_USER, RegistryPath().c_str(), 0,
      KEY_QUERY_VALUE, &key.value);
  if (MissingRegistration(status)) return S_OK;
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  return OwnServerForRemoval(key.value, exe, &present);
}
// Explicit registration path. A partial success is deliberately left diagnosable;
// status never silently repairs it. Check/delete or check/write is NOT atomic.
HRESULT RegisterIdentity(const std::wstring& exe, const bool* stopped) {
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  std::wstring path;
  HRESULT hr = ShortcutPath(&path);
  if (FAILED(hr)) return hr;
  if (FAILED(hr = CheckIdentityForRegistration(path, exe))) return hr;
  ComPtr<IShellLinkW> link;
  if (FAILED(hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&link)))) return hr;
  if (FAILED(hr = link->SetPath(exe.c_str()))) return hr;
  if (FAILED(hr = link->SetArguments(L""))) return hr;
  std::wstring directory = exe.substr(0, exe.find_last_of(L"\\/"));
  if (FAILED(hr = link->SetWorkingDirectory(directory.c_str()))) return hr;
  ComPtr<IPropertyStore> store;
  if (FAILED(hr = link.As(&store))) return hr;
  Variant appid, clsid;
  if (FAILED(hr = InitPropVariantFromString(kAumid, &appid.value))) return hr;
  if (FAILED(hr = InitPropVariantFromCLSID(kClsid, &clsid.value))) return hr;
  if (FAILED(hr = store->SetValue(PKEY_AppUserModel_ID, appid.value))) return hr;
  if (FAILED(hr = store->SetValue(PKEY_AppUserModel_ToastActivatorCLSID, clsid.value))) return hr;
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  if (FAILED(hr = store->Commit())) return hr;
  ComPtr<IPersistFile> persist;
  if (FAILED(hr = link.As(&persist))) return hr;
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  if (FAILED(hr = CheckIdentityForRegistration(path, exe))) return hr;
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  if (FAILED(hr = persist->Save(path.c_str(), TRUE))) return hr;
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  RegistryKey key;
  LSTATUS status = RegCreateKeyExW(HKEY_CURRENT_USER, RegistryPath().c_str(), 0,
      nullptr, REG_OPTION_NON_VOLATILE, KEY_QUERY_VALUE | KEY_SET_VALUE,
      nullptr, &key.value, nullptr);
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  bool present = false;
  if (FAILED(hr = OwnServerForRemoval(key.value, exe, &present))) return hr;
  if (*stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
  const std::wstring command = ServerCommand(exe);
  status = RegSetValueExW(key.value, nullptr, 0, REG_SZ,
      reinterpret_cast<const BYTE*>(command.c_str()),
      static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
  return HRESULT_FROM_WIN32(status);
}
class Activation : public RuntimeClass<RuntimeClassFlags<ClassicCom>,
                                       INotificationActivationCallback> {
 public:
  explicit Activation(std::weak_ptr<Mailbox> mailbox) : mailbox_(std::move(mailbox)) {}
  IFACEMETHODIMP Activate(LPCWSTR appid, LPCWSTR args,
                         const NOTIFICATION_USER_INPUT_DATA*, ULONG count) override {
    // Copy/interpret only the fixed allowlist; never forward account/user data.
    if (!appid || wcscmp(appid, kAumid) != 0 || !args ||
        wcscmp(args, L"open") != 0 || count != 0) return E_INVALIDARG;
    auto mailbox = mailbox_.lock();
    return mailbox ? mailbox->Push({0, 1, S_OK}) : RO_E_CLOSED;
  }
 private:
  std::weak_ptr<Mailbox> mailbox_;
};
class Factory : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IClassFactory> {
 public:
  explicit Factory(std::weak_ptr<Mailbox> mailbox) : mailbox_(std::move(mailbox)) {}
  IFACEMETHODIMP CreateInstance(IUnknown* outer, REFIID iid, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (outer) return CLASS_E_NOAGGREGATION;
    auto callback = Make<Activation>(mailbox_);
    return callback ? callback->QueryInterface(iid, object) : E_OUTOFMEMORY;
  }
  IFACEMETHODIMP LockServer(BOOL) override { return S_OK; }
 private:
  std::weak_ptr<Mailbox> mailbox_;
};
bool Utf16(const std::string& utf8, std::u16string* text) {
  if (utf8.empty()) { text->clear(); return true; }
  if (utf8.size() > 16000) return false;
  int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                                 static_cast<int>(utf8.size()), nullptr, 0);
  if (!count) return false;
  std::wstring wide(static_cast<size_t>(count), L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), &wide[0], count)) return false;
  text->assign(wide.begin(), wide.end());
  return true;
}
bool Field(const flutter::EncodableMap& map, const char* key, std::u16string* out) {
  auto entry = map.find(Value(key));
  if (entry == map.end()) return false;
  const auto* value = std::get_if<std::string>(&entry->second);
  return value && Utf16(*value, out);
}
void Error(Receipt* result, const char* operation, HRESULT hr) {
  Diagnose(operation, hr);
  char message[240] = {};
  sprintf_s(message, "%s HRESULT=0x%08lX", operation, static_cast<unsigned long>(hr));
  result->Error("NOTIFICATION_UNAVAILABLE", message);
}
}  // namespace

struct LotteryNotifications::Impl {
  HWND window;
  DWORD thread = GetCurrentThreadId();
  std::shared_ptr<Mailbox> mailbox = std::make_shared<Mailbox>();
  std::unique_ptr<flutter::MethodChannel<Value>> channel;
  HRESULT initialized = E_PENDING;
  bool ro_initialized = false;
  bool stopped = false;
  bool in_call = false;
  bool submitting = false;
  bool active_show = false;
  bool active_permission = false;
  unsigned operations = 0;
  std::shared_ptr<Receipt> active_receipt;
  // Outermost UI entry owns WinRT initialization across COM message pumping.
  void FinishShutdown() {
    if (stopped && operations == 0 && ro_initialized) {
      RoUninitialize(); ro_initialized = false;
    }
  }
  struct Operation {
    Impl& owner;
    explicit Operation(Impl& value) : owner(value) { ++owner.operations; }
    ~Operation() { --owner.operations; owner.FinishShutdown(); }
  };
  DWORD cookie = 0;
  ComPtr<Factory> factory;
  ComPtr<N::IToastNotifier> notifier;
  std::wstring exe;
  struct Pending {
    unsigned long long id;
    ULONGLONG expires;
    ComPtr<N::IToastNotification> toast;
    EventRegistrationToken activated = {}, dismissed = {}, failed = {};
    bool has_activated = false, has_dismissed = false, has_failed = false;
  };
  std::vector<Pending> pending;
  unsigned long long sequence = 0;
  UINT_PTR timer = 0;
  Impl(HWND hwnd, flutter::BinaryMessenger* messenger) : window(hwnd) {
    mailbox->window = hwnd;
    channel = std::make_unique<flutter::MethodChannel<Value>>(messenger,
        "com.example.pilinara/lottery_notifications", &flutter::StandardMethodCodec::GetInstance());
  }
  void Bind(const std::weak_ptr<Impl>& weak) {
    channel->SetMethodCallHandler([weak](const auto& call, auto result) {
      auto owner = weak.lock();
      auto receipt = std::make_shared<Receipt>(std::move(result));
      if (!owner) { Error(receipt.get(), "Owner destroyed", RO_E_CLOSED); return; }
      if (owner->in_call) { Error(receipt.get(), "Reentrant call", RPC_E_CALL_REJECTED); return; }
      Operation operation(*owner);
      owner->in_call = true;
      owner->active_receipt = receipt;
      owner->Call(call, receipt);
      owner->active_receipt.reset();
      owner->in_call = false;

    });
  }
  bool Foreground() const {
    return !stopped && IsWindow(window) && IsWindowVisible(window) &&
        !IsIconic(window) && GetAncestor(GetForegroundWindow(), GA_ROOT) == window;
  }
  void Unbind(Pending& item) {
    if (item.has_activated) Diagnose("remove_Activated", item.toast->remove_Activated(item.activated));
    if (item.has_dismissed) Diagnose("remove_Dismissed", item.toast->remove_Dismissed(item.dismissed));
    if (item.has_failed) Diagnose("remove_Failed", item.toast->remove_Failed(item.failed));
  }
  void Reap(unsigned long long id = 0) {
    const auto now = GetTickCount64();
    std::vector<Pending> detached;
    for (auto it = pending.begin(); it != pending.end();) {
      if ((id && it->id == id) || it->expires <= now) {
        detached.push_back(std::move(*it)); it = pending.erase(it);
      } else { ++it; }
    }
    // COM remove_* may pump messages: no iterator into owner state survives it.
    for (auto& item : detached) Unbind(item);
  }
  HRESULT Ready(bool* ready) {
    *ready = false;
    bool valid = false;
    HRESULT hr = CheckRegistration(exe, &valid);
    if (stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
    if (FAILED(hr) || !valid) return hr;
    if (!notifier) {
      HString name, appid;
      hr = name.Set(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager);
      ComPtr<N::IToastNotificationManagerStatics> manager;
      if (SUCCEEDED(hr)) hr = RoGetActivationFactory(name.Get(), IID_PPV_ARGS(&manager));
      if (SUCCEEDED(hr)) hr = appid.Set(kAumid);
      ComPtr<N::IToastNotifier> created;
      if (SUCCEEDED(hr)) hr = manager->CreateToastNotifierWithId(appid.Get(), &created);
      if (FAILED(hr)) return hr;
      if (stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
      notifier = std::move(created);
    }
    // Local reference protects against a nested window shutdown during COM calls.
    auto current = notifier;
    N::NotificationSetting setting;
    hr = current->get_Setting(&setting);
    if (FAILED(hr)) return hr;
    // All known disabled values AND unknown future values are denied.
    if (stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
    *ready = setting == N::NotificationSetting_Enabled;
    return S_OK;
  }
  HRESULT Show(const std::u16string& xml, const char** outcome) {
    *outcome = "accepted";
    Reap();
    if (stopped) { *outcome = "cancelled"; return S_OK; }
    if (pending.size() >= kMaxToasts) return HRESULT_FROM_WIN32(ERROR_NOT_ENOUGH_QUOTA);
    HString class_name;
    HRESULT hr = class_name.Set(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument);
    if (FAILED(hr)) return hr;
    ComPtr<IInspectable> instance;
    if (FAILED(hr = RoActivateInstance(class_name.Get(), &instance))) return hr;
    ComPtr<X::IXmlDocument> document;
    ComPtr<X::IXmlDocumentIO> io;
    if (FAILED(hr = instance.As(&document))) return hr;
    if (FAILED(hr = document.As(&io))) return hr;
    HString content;
    const std::wstring wide(xml.begin(), xml.end());
    if (FAILED(hr = content.Set(wide.c_str(), static_cast<UINT32>(wide.size())))) return hr;
    if (FAILED(hr = io->LoadXml(content.Get()))) return hr;
    HString toast_class;
    if (FAILED(hr = toast_class.Set(RuntimeClass_Windows_UI_Notifications_ToastNotification))) return hr;
    ComPtr<N::IToastNotificationFactory> toast_factory;
    if (FAILED(hr = RoGetActivationFactory(toast_class.Get(), IID_PPV_ARGS(&toast_factory)))) return hr;
    Pending item = {};
    item.id = ++sequence;
    item.expires = GetTickCount64() + kLifetimeMs;
    if (FAILED(hr = toast_factory->CreateToastNotification(document.Get(), &item.toast))) return hr;
    const auto id = item.id;
    const std::weak_ptr<Mailbox> weak = mailbox;
    auto activated = Callback<ABI::Windows::Foundation::ITypedEventHandler<N::ToastNotification*, IInspectable*>>(
        [weak, id](N::IToastNotification*, IInspectable*) -> HRESULT {
          auto box = weak.lock();
          return box ? box->Push({id, 1, S_OK}) : S_OK;
        });
    auto dismissed = Callback<ABI::Windows::Foundation::ITypedEventHandler<N::ToastNotification*, N::ToastDismissedEventArgs*>>(
        [weak, id](N::IToastNotification*, N::IToastDismissedEventArgs*) -> HRESULT {
          auto box = weak.lock(); return box ? box->Push({id, 2, S_OK}) : S_OK;
        });
    auto failed = Callback<ABI::Windows::Foundation::ITypedEventHandler<N::ToastNotification*, N::ToastFailedEventArgs*>>(
        [weak, id](N::IToastNotification*, N::IToastFailedEventArgs* args) -> HRESULT {
          HRESULT failure = E_FAIL;
          HRESULT read = args ? args->get_ErrorCode(&failure) : E_POINTER;
          if (FAILED(read)) failure = read;
          // Log immediately too: shutdown/queue overflow must not hide late failure.
          Diagnose("late Failed (submission receipt unchanged)", failure);
          auto box = weak.lock(); return box ? box->Push({id, 3, failure}) : S_OK;
        });
    if (!activated || !dismissed || !failed) return E_OUTOFMEMORY;
    if (stopped) return HRESULT_FROM_WIN32(ERROR_CANCELLED);
    hr = item.toast->add_Activated(activated.Get(), &item.activated);
    item.has_activated = SUCCEEDED(hr);
    if (SUCCEEDED(hr)) {
      hr = item.toast->add_Dismissed(dismissed.Get(), &item.dismissed);
      item.has_dismissed = SUCCEEDED(hr);
    }
    if (SUCCEEDED(hr)) {
      hr = item.toast->add_Failed(failed.Get(), &item.failed);
      item.has_failed = SUCCEEDED(hr);
    }
    if (FAILED(hr)) { Unbind(item); return hr; }
    bool ready = false;
    hr = Ready(&ready);
    if (stopped || !Foreground() || FAILED(hr) || !ready) {
      if (stopped || !Foreground()) { *outcome = "cancelled"; hr = S_OK; }
      else if (SUCCEEDED(hr) && !ready) *outcome = "denied";
      Unbind(item);
      return hr;
    }
    // Strong retention starts before Show: synchronous reentrant events are queued.
    auto submitted_toast = item.toast;
    auto current_notifier = notifier;
    pending.push_back(std::move(item));
    submitting = true;
    hr = current_notifier->Show(submitted_toast.Get());
    submitting = false;
    if (FAILED(hr)) Reap(id);
    return hr;
  }
  void Call(const flutter::MethodCall<Value>& call, const std::shared_ptr<Receipt>& result) {
    const auto& method = call.method_name();
    if (method != "lotteryNotificationStatus" &&
        method != "lotteryNotificationRequestPermission" &&
        method != "lotteryNotificationShow") { result->NotImplemented(); return; }
    if (stopped || FAILED(initialized) || thread != GetCurrentThreadId()) {
      Error(result.get(), "Initialize/UI thread", stopped ? RO_E_CLOSED :
          (FAILED(initialized) ? initialized : RPC_E_WRONG_THREAD)); return;
    }
    const bool show = method == "lotteryNotificationShow";
    active_show = show;
    active_permission = method == "lotteryNotificationRequestPermission";
    std::u16string xml;
    if (show) {
      const auto* args = call.arguments();
      const auto* map = args ? std::get_if<flutter::EncodableMap>(args) : nullptr;
      std::u16string key, title, body;
      if (!map || !Field(*map, "key", &key) || !Field(*map, "title", &title) ||
          !Field(*map, "body", &body) || !BuildToastXml(key, title, body, &xml)) {
        result->Error("INVALID_ARGUMENTS", "Expected valid key/title/body within UTF-16/XML limits"); return;
      }
    }
    if (method != "lotteryNotificationStatus" && !Foreground()) {
      if (show) result->Success(Value("cancelled")); else result->Success(Value(false));
      return;
    }
    HRESULT hr = S_OK;
    if (method == "lotteryNotificationRequestPermission") {
      hr = RegisterIdentity(exe, &stopped);
      if (stopped) return;
      if (FAILED(hr)) { Error(result.get(), "RegisterIdentity (may be partial; explicitly retry to repair)", hr); return; }
    }
    bool ready = false;
    hr = Ready(&ready);
    if (stopped) return;
    if (FAILED(hr)) { Error(result.get(), "Registration/Setting", hr); return; }
    if (method == "lotteryNotificationStatus") { result->Success(Value(ready ? "ready" : "denied")); return; }
    if (!show) { result->Success(Value(ready && Foreground())); return; }
    if (!Foreground()) { result->Success(Value("cancelled")); return; }
    if (!ready) { result->Success(Value("denied")); return; }
    const char* outcome = "accepted";
    hr = Show(xml, &outcome);
    if (FAILED(hr)) Error(result.get(), "Build/bind/Show", hr);
    else result->Success(Value(outcome));  // Synchronous submission only; exactly once.
  }
};

LotteryNotifications::LotteryNotifications(HWND window, flutter::BinaryMessenger* messenger)
    : impl_(std::make_shared<Impl>(window, messenger)) {
  impl_->Bind(std::weak_ptr<Impl>(impl_));
}
LotteryNotifications::~LotteryNotifications() { Shutdown(); }
HRESULT LotteryNotifications::InitializeProcessIdentity() {
  return SetCurrentProcessExplicitAppUserModelID(kAumid);
}
HRESULT LotteryNotifications::Initialize() {
  auto owner = impl_;
  auto& p = *owner;
  Impl::Operation operation(p);
  if (p.initialized != E_PENDING) return p.initialized;
  if (p.stopped) return RO_E_CLOSED;
  if (GetCurrentThreadId() != p.thread) return RPC_E_WRONG_THREAD;
  HRESULT hr = S_OK;
  if (!IsWindows10OrGreater()) hr = HRESULT_FROM_WIN32(ERROR_OLD_WIN_VERSION);
  UINT32 length = 0;
  if (SUCCEEDED(hr)) {
    LONG identity = GetCurrentPackageFullName(&length, nullptr);
    if (identity != APPMODEL_ERROR_NO_PACKAGE)
      hr = (identity == ERROR_INSUFFICIENT_BUFFER || identity == ERROR_SUCCESS)
          ? E_NOTIMPL : HRESULT_FROM_WIN32(identity);
  }
  if (SUCCEEDED(hr)) {
    hr = RoInitialize(RO_INIT_SINGLETHREADED);
    p.ro_initialized = SUCCEEDED(hr);  // Includes S_FALSE; balance exactly once.
  }
  if (SUCCEEDED(hr)) hr = SetCurrentProcessExplicitAppUserModelID(kAumid);
  if (SUCCEEDED(hr)) hr = ExePath(&p.exe);
  if (SUCCEEDED(hr)) {
    auto factory = Make<Factory>(std::weak_ptr<Mailbox>(p.mailbox));
    p.factory = factory;
    hr = factory ? CoRegisterClassObject(kClsid, factory.Get(), CLSCTX_LOCAL_SERVER,
        REGCLS_MULTIPLEUSE, &p.cookie) : E_OUTOFMEMORY;
  }
  if (p.stopped) {
    if (p.cookie) { CoRevokeClassObject(p.cookie); p.cookie = 0; }
    p.factory.Reset();
    hr = HRESULT_FROM_WIN32(ERROR_CANCELLED);
  }
  if (SUCCEEDED(hr)) {
    p.timer = SetTimer(p.window, 0, 30000, nullptr);
    if (!p.timer) hr = LastErrorHr();
  }
  p.initialized = hr;
  if (FAILED(hr)) Diagnose("Initialize", hr);
  return hr;
}
void LotteryNotifications::Shutdown() {
  auto owner = impl_;
  if (!owner || owner->stopped) return;
  auto& p = *owner;
  Impl::Operation operation(p);
  p.stopped = true;
  if (p.active_receipt && !p.active_receipt->done) {
    // A nested shutdown during Show cannot truthfully report never submitted.
    if (p.submitting) p.active_receipt->Error("NOTIFICATION_UNAVAILABLE", "Window closed during submission; outcome unknown");
    else if (p.active_show) p.active_receipt->Success(Value("cancelled"));
    else if (p.active_permission) p.active_receipt->Success(Value(false));
    else p.active_receipt->Error("NOTIFICATION_UNAVAILABLE", "Window closed");
  }
  p.channel->SetMethodCallHandler(nullptr);
  {
    std::lock_guard<std::mutex> lock(p.mailbox->mutex);
    p.mailbox->stopped = true;
    p.mailbox->window = nullptr;
    p.mailbox->events.clear();
  }
  if (p.timer) { KillTimer(p.window, p.timer); p.timer = 0; }
  std::vector<Impl::Pending> detached;
  detached.swap(p.pending);
  for (auto& item : detached) p.Unbind(item);
  if (p.cookie) { Diagnose("CoRevokeClassObject", CoRevokeClassObject(p.cookie)); p.cookie = 0; }
  p.factory.Reset();
  p.notifier.Reset();
  // Operation defers RoUninitialize until every outer COM stack has returned.
}
bool LotteryNotifications::HandleWindowMessage(UINT message, WPARAM wparam,
                                                LPARAM, LRESULT* result) {
  auto owner = impl_;
  auto& p = *owner;
  Impl::Operation operation(p);
  if (message == WM_TIMER && p.timer && wparam == p.timer) {
    p.Reap(); if (result) *result = 0; return true;
  }
  if (message != kEventMessage) return false;
  std::deque<Event> events;
  {
    std::lock_guard<std::mutex> lock(p.mailbox->mutex);
    events.swap(p.mailbox->events);
  }
  if (!p.stopped) for (const auto& event : events) {
    if (event.kind == 3) Diagnose("Failed/UI", event.hr);
    if (event.id) p.Reap(event.id);
    if (event.kind == 1 && !p.stopped) {
      // Windows may decline foreground transfer; no business operation follows.
      if (IsIconic(p.window)) ShowWindow(p.window, SW_RESTORE);
      else ShowWindow(p.window, SW_SHOW);
      if (!p.stopped && !SetForegroundWindow(p.window)) Diagnose("SetForegroundWindow", S_FALSE);
    }
  }
  if (result) *result = 0;
  return true;
}
HRESULT LotteryNotifications::UnregisterPersistentIdentity() {
  // Caller owns COM STA initialization; no channel, HWND or WinRT required.
  return RemovePersistentIdentity();
}
namespace {
bool HasLaunchToken(const wchar_t* command_line, const wchar_t* token) {
  if (!command_line) return false;
  // Parse tokens, not substrings: ordinary deep links cannot spoof the switch.
  const std::wstring full = std::wstring(L"pilinara.exe ") + command_line;
  int count = 0;
  LPWSTR* args = CommandLineToArgvW(full.c_str(), &count);
  if (!args) return false;
  bool activation = false;
  for (int i = 1; i < count; ++i) if (wcscmp(args[i], token) == 0) activation = true;
  LocalFree(args);
  return activation;
}
}  // namespace
bool LotteryNotifications::IsActivationLaunch(const wchar_t* command_line) {
  return HasLaunchToken(command_line, kLaunch);
}
bool LotteryNotifications::IsUnregisterLaunch(const wchar_t* command_line) {
  if (!command_line) return false;
  const std::wstring args(command_line);
  const auto first = args.find_first_not_of(L" \t");
  if (first == std::wstring::npos) return false;
  const auto last = args.find_last_not_of(L" \t");
  return args.substr(first, last - first + 1) == L"--lottery-toast-unregister";
}
}  // namespace lottery_notifications
