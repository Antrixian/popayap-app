import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Window and tray (Windows) / menu bar (macOS) behaviour.
///
/// Closing the window hides it. PopaYap keeps running, so messages and
/// files can still arrive. "Quit PopaYap" in the tray menu
/// stops it.
class DesktopShell with TrayListener, WindowListener {
  DesktopShell._();

  /// Called before the app quits, to stop the network service cleanly.
  Future<void> Function()? onQuit;

  /// Runs before the window hides (for example a one-time hint).
  Future<void> Function()? beforeHide;

  static Future<DesktopShell> init({required bool startHidden}) async {
    await windowManager.ensureInitialized();
    final shell = DesktopShell._();
    shell._lifecycleListener; // start listening
    windowManager.addListener(shell);
    await windowManager.setPreventClose(true);
    try {
      await shell._initTray();
    } catch (e) {
      // Without a tray icon, a hidden window cannot come back. Then closing
      // the window quits the app, as before.
      debugPrint('Tray not available: $e');
      await windowManager.setPreventClose(false);
      startHidden = false;
    }
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(title: 'PopaYap', minimumSize: Size(640, 420)),
      () async {
        if (!startHidden) await shell.show();
      },
    );
    return shell;
  }

  /// Runs when the window comes to the front (to mark the open chat read).
  void Function()? onFocus;

  bool _hasTray = false;
  bool _unreadIcon = false;

  Future<void> _setTrayIcon(bool unread) async {
    final dot = unread ? '_unread' : '';
    if (Platform.isMacOS) {
      await trayManager.setIcon('assets/tray/tray_mac$dot.png', isTemplate: true);
    } else if (Platform.isWindows) {
      await trayManager.setIcon('assets/tray/tray$dot.ico');
    } else {
      await trayManager.setIcon('assets/tray/tray$dot.png');
    }
  }

  /// Shows a dot on the tray / menu-bar icon while messages are unread.
  Future<void> setUnread(int count) async {
    if (!_hasTray) return;
    final on = count > 0;
    try {
      if (on != _unreadIcon) {
        _unreadIcon = on;
        await _setTrayIcon(on);
      }
      if (!Platform.isLinux) {
        await trayManager.setToolTip(on ? 'PopaYap: $count unread' : 'PopaYap');
      }
    } catch (_) {}
  }

  Future<void> _initTray() async {
    trayManager.addListener(this);
    await _setTrayIcon(false);
    _hasTray = true;
    if (!Platform.isLinux) await trayManager.setToolTip('PopaYap');
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'open', label: 'Open PopaYap'),
          MenuItem.separator(),
          MenuItem(key: 'quit', label: 'Quit PopaYap'),
        ],
      ),
    );
  }

  /// True when the window is visible and has focus.
  ///
  /// Three signals must all say "in front": the OS app state (Flutter
  /// lifecycle "resumed"), the window's own focus events, and a direct
  /// question to the window. If any one says otherwise (another window is
  /// in front, the window is minimized or hidden), the answer is false,
  /// so a popup shows. A popup too many is better than a missed message.
  Future<bool> isActive() async {
    if (_lifecycle != AppLifecycleState.resumed || !_focused) return false;
    try {
      return await windowManager.isVisible() && !await windowManager.isMinimized() && await windowManager.isFocused();
    } catch (_) {
      return false;
    }
  }

  AppLifecycleState? _lifecycle = SchedulerBinding.instance.lifecycleState;
  bool _focused = true;
  late final AppLifecycleListener _lifecycleListener = AppLifecycleListener(onStateChange: (s) => _lifecycle = s);

  @override
  void onWindowFocus() {
    _focused = true;
    onFocus?.call();
  }

  @override
  void onWindowBlur() => _focused = false;

  @override
  void onWindowMinimize() => _focused = false;

  Future<void> show() async {
    await windowManager.show();
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.focus();
  }

  Future<void> quit() async {
    try {
      await onQuit?.call().timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      await trayManager.destroy();
    } catch (_) {}
    if (Platform.isWindows) {
      // Plain exit() can hang on Windows while plugins shut down, which
      // keeps the program files locked and blocks an update. The database
      // is already closed, so end the process at once.
      _terminateProcess(_getCurrentProcess(), 0);
    }
    exit(0);
  }

  @override
  void onWindowClose() async {
    if (!await windowManager.isPreventClose()) return;
    try {
      await beforeHide?.call();
    } catch (_) {}
    await windowManager.hide();
  }

  // Windows: left click opens the window, right click shows the menu.
  // macOS: any click shows the menu (menu bar convention).
  @override
  void onTrayIconMouseDown() {
    if (Platform.isWindows) {
      show();
    } else {
      trayManager.popUpContextMenu();
    }
  }

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        show();
      case 'quit':
        quit();
    }
  }
}

final _kernel32 = Platform.isWindows ? ffi.DynamicLibrary.open('kernel32.dll') : null;
final _getCurrentProcess = _kernel32!.lookupFunction<ffi.IntPtr Function(), int Function()>('GetCurrentProcess');
final _terminateProcess = _kernel32!.lookupFunction<ffi.Int32 Function(ffi.IntPtr, ffi.Uint32), int Function(int, int)>(
  'TerminateProcess',
);
