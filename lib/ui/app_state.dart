import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import '../core/models.dart';
import '../core/updater.dart';
import 'sounds.dart';

/// Connects the core [Node] to the widgets.
class AppState extends ChangeNotifier {
  AppState(this.node, this.navigatorKey, this.sounds) {
    sounds.enabled = node.store.getSetting('sounds') != 'off';
    node.onEvent = (e, _) {
      final ev = SoundEvent.values.where((x) => x.name == e).firstOrNull;
      if (ev != null) sounds.play(ev);
    };
    _sub = node.changes.listen((_) => notifyListeners());
    node.onIncomingMessage = (peerId) {
      if (peerId != selectedPeerId) {
        unread[peerId] = (unread[peerId] ?? 0) + 1;
      }
      notifyListeners();
    };
    // Online status changes with time, so refresh now and then.
    _tick = Timer.periodic(const Duration(seconds: 15), (_) => notifyListeners());
    // Look for a new version soon after start, then twice a day.
    if (Updater.supported) {
      _firstUpdateCheck = Timer(const Duration(seconds: 20), () => checkForUpdates());
      _updateTimer = Timer.periodic(const Duration(hours: 12), (_) => checkForUpdates());
    }
  }

  // ---- Updates ----

  final updater = Updater();
  Timer? _firstUpdateCheck;
  Timer? _updateTimer;

  /// A newer release, when one was found.
  ReleaseInfo? update;

  /// The user selected "Later" for this version (until the app restarts).
  bool updateDismissed = false;

  /// Quits the app (set by main). Used to restart after an update.
  Future<void> Function()? quitApp;

  bool get autoUpdateCheck => node.store.getSetting('autoUpdateCheck') != 'off';

  void setAutoUpdateCheck(bool on) {
    node.setSetting('autoUpdateCheck', on ? 'on' : 'off');
    notifyListeners();
  }

  /// Checks for a new version. Automatic checks respect the setting and stay
  /// silent on errors. A manual check returns a message for the user.
  Future<String> checkForUpdates({bool manual = false}) async {
    if (!manual && !autoUpdateCheck) return '';
    try {
      final r = await updater.newer();
      if (r != null && r.version != update?.version) updateDismissed = false;
      update = r;
      notifyListeners();
      return r == null ? 'You have the latest version ($appVersion).' : 'PopaYap ${r.version} is available.';
    } catch (e) {
      return 'Could not check for updates. Check the internet connection. ($e)';
    }
  }

  void dismissUpdate() {
    updateDismissed = true;
    notifyListeners();
  }

  final EngineClient node;
  final SoundPlayer sounds;

  void setSounds(bool on) {
    sounds.enabled = on;
    node.setSetting('sounds', on ? 'on' : 'off');
    notifyListeners();
  }

  final GlobalKey<NavigatorState> navigatorKey;
  late final StreamSubscription<void> _sub;
  late final Timer _tick;

  String? selectedPeerId;
  final Map<String, int> unread = {};
  bool scanning = false;

  void select(String? peerId) {
    selectedPeerId = peerId;
    if (peerId != null) unread.remove(peerId);
    notifyListeners();
  }

  PairedPeer? get selectedPeer => selectedPeerId == null ? null : node.peer(selectedPeerId!);

  Future<void> scan() async {
    scanning = true;
    notifyListeners();
    try {
      await node.scanSubnet();
    } finally {
      scanning = false;
      notifyListeners();
    }
  }

  Future<void> sendFiles(BuildContext context, List<String> paths) async {
    final peerId = selectedPeerId;
    if (peerId == null || paths.isEmpty) return;
    final files = <String>[];
    var skipped = 0;
    for (final p in paths) {
      if (await FileSystemEntity.isFile(p)) {
        files.add(p);
      } else {
        skipped++;
      }
    }
    if (skipped > 0 && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Skipped $skipped folder(s). Send the files inside, or zip the folder.')));
    }
    if (files.isNotEmpty) await node.sendFiles(peerId, files);
  }

  @override
  void dispose() {
    _sub.cancel();
    _tick.cancel();
    _firstUpdateCheck?.cancel();
    _updateTimer?.cancel();
    super.dispose();
  }
}
