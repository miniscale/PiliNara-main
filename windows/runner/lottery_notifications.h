#ifndef RUNNER_LOTTERY_NOTIFICATIONS_H_
#define RUNNER_LOTTERY_NOTIFICATIONS_H_

#include <windows.h>
#include <flutter/binary_messenger.h>
#include <memory>

namespace lottery_notifications {

// UI STA only. Initialize after HWND/messenger creation; Shutdown before engine
// destruction and CoUninitialize. Keep this object after Initialize failure so
// channel calls can report the original HRESULT. No registration at startup.
// Frozen identity: PiliNara.Desktop.Lottery
// Frozen CLSID: {B08B19A7-73B9-4ACB-923D-A9D9B5D625EA}
// LocalServer32 command: "<absolute exe>" --lottery-toast-activation
// main MUST bypass app_links early-exit for IsActivationLaunch and run its normal
// window/message loop: COM activation only opens the app, never account actions.
// Source implementation is pending native SDK compile/runtime validation; keep
// Dart Windows unsupported until the complete platform acceptance is recorded.
class LotteryNotifications {
 public:
  LotteryNotifications(HWND window, flutter::BinaryMessenger* messenger);
  ~LotteryNotifications();
  LotteryNotifications(const LotteryNotifications&) = delete;
  LotteryNotifications& operator=(const LotteryNotifications&) = delete;
  // Call once on the UI thread BEFORE creating the first top-level HWND.
  // Process identity only: never writes shortcut/registry or sends a toast.
  static HRESULT InitializeProcessIdentity();
  HRESULT Initialize();
  void Shutdown();
  bool HandleWindowMessage(UINT message, WPARAM wparam, LPARAM lparam,
                           LRESULT* result);
  static bool IsActivationLaunch(const wchar_t* command_line);
  // Explicit uninstall/CLI only; caller must initialize COM on a UI STA.
  // Does not require an instance/Initialize(), and never runs from Shutdown().
  // Deletes only an exactly owned dedicated shortcut and LocalServer32 default
  // value; absent entries succeed. Foreign/unreadable entries fail closed.
  // Not transactional: failures can follow partial removal; concurrent writers
  // must be quiesced by the caller (ownership check/delete has a TOCTOU window).
  static HRESULT UnregisterPersistentIdentity();
  // Exact token --lottery-toast-unregister, for main before app_links/windows.
  static bool IsUnregisterLaunch(const wchar_t* command_line);

 private:
  struct Impl;
  std::shared_ptr<Impl> impl_;
};

}  // namespace lottery_notifications
#endif  // RUNNER_LOTTERY_NOTIFICATIONS_H_
