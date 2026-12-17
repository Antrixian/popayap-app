import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../core/engine.dart';
import '../core/models.dart';
import '../core/updater.dart';
import 'calls.dart';
import 'notifier.dart';
import 'sounds.dart';

/// Connects the core [Node] to the widgets.
class AppState extends ChangeNotifier {
  AppState(this.node, this.navigatorKey, this.sounds, this.notifier) {
    sounds.enabled = node.store.getSetting('sounds') != 'off';
    calls = CallController(
      node: node,
      navigatorKey: navigatorKey,
      sounds: sounds,
      notifier: notifier,
      windowActive: () => isWindowActive?.call() ?? Future.value(false),
      bringToFront: () => showWindow?.call() ?? Future.value(),
    );
    node.onEvent = (e, peerId) {
      final ev = SoundEvent.values.where((x) => x.name == e).firstOrNull;
      if (ev != null) sounds.play(ev);
      _popup(e, peerId);
    };
    notifier.onOpen = (peerId) async {
      await showWindow?.call();
      if (node.peer(peerId) != null) select(peerId);
    };
    _sub = node.changes.listen((_) => notifyListeners());
    node.onIncomingMessage = (peerId) async {
      // Read only when this chat is open and the window is in front.
      if (peerId == selectedPeerId && await _windowActive()) {
        node.markRead(peerId);
      } else {
        unread[peerId] = (unread[peerId] ?? 0) + 1;
        _unreadChanged();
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

  /// Audio and video calls.
  late final CallController calls;

  // ---- Notification popups ----

  final Notifier notifier;

  /// True when the window is visible and in front (set by main).
  Future<bool> Function()? isWindowActive;

  /// Shows and focuses the window (set by main).
  Future<void> Function()? showWindow;

  bool get popups => node.store.getSetting('popups') != 'off';
  bool get popupText => node.store.getSetting('popupText') != 'off';

  void setPopups(bool on) {
    node.setSetting('popups', on ? 'on' : 'off');
    notifyListeners();
  }

  void setPopupText(bool on) {
    node.setSetting('popupText', on ? 'on' : 'off');
    notifyListeners();
  }

  /// Shows a popup after 5 seconds, even when the window is in front.
  void testPopup() {
    Timer(const Duration(seconds: 5), () {
      notifier.show(title: 'PopaYap', body: 'Test popup. Popups work on this computer.', peerId: selectedPeerId ?? '');
    });
  }

  Future<void> _popup(String event, String peerId) async {
    if (!popups || !const {'message', 'attention', 'received'}.contains(event)) return;
    if (await (isWindowActive?.call() ?? Future.value(false))) return;
    final peer = node.peer(peerId);
    if (peer == null) return; // pairing requests open the window instead
    final name = peer.info.name;
    final incoming = node.messages(peerId).where((m) => !m.outgoing).toList();
    String? body;
    switch (event) {
      case 'message':
        final m = incoming.lastWhere((m) => m.kind == MessageKind.text, orElse: () => _none);
        if (m == _none) return;
        body = popupText ? (m.text ?? '') : 'New message';
      case 'attention':
        final last = incoming.lastWhere((m) => m.status == MessageStatus.offerPending, orElse: () => _none);
        if (last == _none) return;
        final batch = incoming.where((m) => m.offerId == last.offerId).toList();
        final size = batch.fold<int>(0, (a, m) => a + (m.fileSize ?? 0));
        body = batch.length == 1 && popupText
            ? 'Wants to send ${batch.first.fileName} (${formatBytes(size)})'
            : 'Wants to send ${batch.length} file(s) (${formatBytes(size)})';
      case 'received':
        final last = incoming.lastWhere((m) => m.status == MessageStatus.received, orElse: () => _none);
        if (last == _none) return;
        final n = incoming.where((m) => m.offerId == last.offerId && m.status == MessageStatus.received).length;
        body = n == 1 && popupText ? 'Received ${last.fileName}' : 'Received $n file(s)';
    }
    await notifier.show(title: name, body: body!, peerId: peerId);
  }

  static final _none = ChatMessage(
    id: '',
    peerId: '',
    outgoing: false,
    kind: MessageKind.text,
    createdAt: DateTime(2000),
    status: MessageStatus.sent,
  );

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
    if (peerId != null) {
      unread.remove(peerId);
      node.markRead(peerId);
      _unreadChanged();
    }
    notifyListeners();
  }

  /// The window came to the front: the open chat is now read.
  void windowFocused() {
    final peerId = selectedPeerId;
    if (peerId == null) return;
    node.markRead(peerId);
    if (unread.remove(peerId) != null) {
      _unreadChanged();
      notifyListeners();
    }
  }

  /// Shows unread messages on the tray icon (set by main).
  void Function(int total)? onUnreadChanged;

  int get totalUnread => unread.values.fold(0, (a, b) => a + b);

  void _unreadChanged() => onUnreadChanged?.call(totalUnread);

  Future<bool> _windowActive() => isWindowActive?.call() ?? Future.value(true);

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

  /// Sends files and folders in the order given. A folder sends all files
  /// inside it (hidden files left out), and the receiver gets the same
  /// folder structure.
  Future<void> sendFiles(BuildContext context, List<String> paths) async {
    final peerId = selectedPeerId;
    if (peerId == null || paths.isEmpty) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    void tell(String text) =>
        messenger?.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 8)));
    final files = <String>[];
    final names = <String>[];
    final skipped = <String>[];
    var emptyFolders = 0;
    for (final path in paths) {
      try {
        if (await FileSystemEntity.isFile(path)) {
          await File(path).length(); // Fails now, not later, if it cannot be read.
          files.add(path);
          names.add(p.basename(path));
        } else if (await FileSystemEntity.isDirectory(path)) {
          final inside = await filesInFolder(path);
          if (inside.isEmpty) emptyFolders++;
          for (final (file, name) in inside) {
            files.add(file);
            names.add(name);
          }
        } else {
          skipped.add(p.basename(path).isEmpty ? path : p.basename(path));
        }
      } catch (e) {
        skipped.add('${p.basename(path)} ($e)');
      }
    }
    if (emptyFolders > 0) tell('Skipped $emptyFolders empty folder(s).');
    if (skipped.isNotEmpty) {
      tell(
        'Could not send ${skipped.join(', ')}. It is not a readable file on this computer. '
        'Save it to a folder first (for example Downloads), then send it from there.',
      );
    }
    if (files.isEmpty) return;
    try {
      await node.sendFiles(peerId, files, names: names);
    } catch (e) {
      tell('Could not send: $e');
    }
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

/// All files in a folder and its subfolders, sorted by path, as
/// (full path, name for the receiver). The name starts with the folder's
/// own name, for example "Photos/2024/a.jpg". Hidden files and folders
/// (names starting with ".") and links are left out.
Future<List<(String, String)>> filesInFolder(String folder) async {
  final root = p.dirname(folder);
  final out = <(String, String)>[];
  await for (final e in Directory(folder).list(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final rel = p.relative(e.path, from: folder);
    if (p.split(rel).any((part) => part.startsWith('.'))) continue;
    out.add((e.path, p.split(p.relative(e.path, from: root)).join('/')));
  }
  out.sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
  return out;
}
