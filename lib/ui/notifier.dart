import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;

/// Desktop notification popups (Windows toasts, macOS Notification Center).
///
/// PopaYap plays its own sounds, so the popups are silent.
class Notifier {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  int _nextId = 1;

  /// The user clicked a popup. The value is the contact's peer id.
  void Function(String peerId)? onOpen;

  /// Must match the AppUserModelID on the Start Menu shortcut that the
  /// Windows installer makes (installer/popayap.iss).
  static const windowsAppId = 'PopaYap.PopaYap.Desktop';

  Future<void> init() async {
    try {
      final icon = p.join(p.dirname(Platform.resolvedExecutable), 'data', 'flutter_assets', 'assets', 'logo',
          'logo_256.png');
      final settings = InitializationSettings(
        macOS: const DarwinInitializationSettings(
          requestAlertPermission: true,
          requestSoundPermission: false,
          requestBadgePermission: false,
        ),
        windows: WindowsInitializationSettings(
          appName: 'PopaYap',
          appUserModelId: windowsAppId,
          guid: '6f0b6a52-8c3e-4d4b-9a8e-2f6f1d6c7b10',
          iconPath: File(icon).existsSync() ? icon : null,
        ),
        linux: const LinuxInitializationSettings(defaultActionName: 'Open'),
      );
      _ready = await _plugin.initialize(
            settings: settings,
            onDidReceiveNotificationResponse: (r) {
              final peer = r.payload;
              if (peer != null && peer.isNotEmpty) onOpen?.call(peer);
            },
          ) ??
          false;
    } catch (_) {
      // No notification service (for example Linux without a desktop
      // session). PopaYap works without popups.
      _ready = false;
    }
  }

  Future<void> show({required String title, required String body, required String peerId}) async {
    if (!_ready) return;
    try {
      await _plugin.show(
        id: _nextId++,
        title: title,
        body: body,
        payload: peerId,
        notificationDetails: NotificationDetails(
          macOS: const DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: false),
          windows: WindowsNotificationDetails(audio: WindowsNotificationAudio.silent()),
          linux: const LinuxNotificationDetails(),
        ),
      );
    } catch (_) {}
  }
}
