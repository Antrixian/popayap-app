import 'dart:async';
import 'dart:io';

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

  Future<void> _initTray() async {
    trayManager.addListener(this);
    if (Platform.isMacOS) {
      await trayManager.setIcon('assets/tray/tray_mac.png', isTemplate: true);
    } else if (Platform.isWindows) {
      await trayManager.setIcon('assets/tray/tray.ico');
    } else {
      await trayManager.setIcon('assets/tray/tray.png');
    }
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
  Future<bool> isActive() async {
    try {
      return await windowManager.isVisible() && await windowManager.isFocused();
    } catch (_) {
      return false;
    }
  }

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
