import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' as fm show DefaultMaterialLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/engine.dart';
import 'core/key_vault.dart';
import 'core/node.dart' show defaultHttpPort;
import 'core/old_install.dart';
import 'ui/app_state.dart';
import 'ui/autostart.dart';
import 'ui/desktop_shell.dart';
import 'ui/emoji.dart';
import 'ui/emoji_selftest.dart';
import 'ui/vault_selftest.dart';
import 'ui/webrtc_selftest.dart';
import 'ui/dialogs.dart';
import 'ui/home.dart';
import 'ui/notifier.dart';
import 'ui/sounds.dart';

/// Held open for the life of the app. (A local variable could be garbage
/// collected, which closes the file and drops the lock.)
RandomAccessFile? _instanceLock;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final selfTest = args.indexOf('--emoji-selftest');
  if (selfTest >= 0 && selfTest + 1 < args.length) return runEmojiSelfTest(args[selfTest + 1]);
  final vaultTest = args.indexOf('--vault-selftest');
  if (vaultTest >= 0 && vaultTest + 1 < args.length) return runVaultSelfTest(args[vaultTest + 1]);
  final rtcTest = args.indexOf('--webrtc-selftest');
  if (rtcTest >= 0 && rtcTest + 1 < args.length) {
    final mb = rtcTest + 2 < args.length ? int.tryParse(args[rtcTest + 2]) : null;
    return runWebrtcSelfTest(args[rtcTest + 1], mb ?? 1024);
  }
  // --hidden: started at login. Stay in the tray / menu bar.
  final shell = await DesktopShell.init(startHidden: args.contains('--hidden'));
  // POPAYAP_DATA_DIR and POPAYAP_HTTP_PORT let developers run two copies
  // on one computer. Normal users do not set them.
  final env = Platform.environment;
  final support = env['POPAYAP_DATA_DIR'] != null
      ? Directory(env['POPAYAP_DATA_DIR']!)
      : await getApplicationSupportDirectory();
  await support.create(recursive: true);
  // Only one PopaYap may use this data folder. (Windows also checks this
  // before Dart starts, and shows the running window.)
  _instanceLock = await File(p.join(support.path, 'popayap.lock')).open(mode: FileMode.write);
  try {
    await _instanceLock!.lock(FileLock.exclusive);
  } on FileSystemException {
    exit(0);
  }
  final downloads = env['POPAYAP_DATA_DIR'] != null
      ? Directory(p.join(support.path, 'Downloads'))
      : await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();

  // Privacy rule P8: chats and the device key are encrypted with a key the
  // OS keeps (Keychain on macOS, DPAPI on Windows). If the OS refuses,
  // PopaYap still runs, unencrypted, as in 1.2.
  String? dataKey;
  try {
    final k = await KeyVault.loadOrCreate(support.path);
    if (!k.existed) await KeyVault.setAsideLocked(support.path);
    dataKey = k.keyHex;
  } catch (e) {
    stderr.writeln('PopaYap: no data key, storing unencrypted: $e');
  }

  final navigatorKey = GlobalKey<NavigatorState>();
  EngineClient engine;
  try {
    engine = await EngineClient.start(
      EngineConfig(
        dataDir: support.path,
        defaultDownloadDir: p.join(downloads.path, 'PopaYap'),
        osName: Platform.operatingSystem,
        httpPort: int.tryParse(env['POPAYAP_HTTP_PORT'] ?? '') ?? defaultHttpPort,
        dataKey: dataKey,
      ),
    );
  } catch (e) {
    await shell.show();
    runApp(
      MaterialApp(
        home: Scaffold(body: Center(child: Text('PopaYap could not start its network service.\n$e'))),
      ),
    );
    return;
  }
  final notifier = Notifier();
  await notifier.init();
  final state = AppState(engine, navigatorKey, await SoundPlayer.load(), notifier);
  state.isWindowActive = shell.isActive;
  state.showWindow = shell.show;
  shell.onQuit = engine.shutdown;
  state.quitApp = shell.quit;
  shell.beforeHide = () => _closeHintOnce(state);
  shell.onFocus = state.windowFocused;
  state.onUnreadChanged = shell.setUnread;

  // Start at login is on by default, so contacts can reach this computer.
  // The user can turn it off in Settings.
  if (Autostart.supported) {
    if (engine.store.getSetting('autostartDefault') == null) {
      await engine.setSetting('autostartDefault', 'done');
      try {
        await Autostart.setEnabled(true);
      } catch (_) {}
    } else {
      await Autostart.refresh();
    }
  }
  // After "start at login" points at this copy.
  unawaited(OldInstall.removeIfReplaced());

  engine.onPairRequest = (r) async {
    // The window may be hidden in the tray. Pairing needs the user.
    await shell.show();
    final ctx = navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    return showIncomingPairDialog(ctx, r);
  };

  runApp(PopaYapApp(state: state, needsName: engine.store.getSetting('name') == null));
}

/// The first time the user closes the window, explain that PopaYap keeps
/// running and how to quit it.
Future<void> _closeHintOnce(AppState state) async {
  if (state.node.store.getSetting('closeHint') != null) return;
  state.node.setSetting('closeHint', 'shown');
  final ctx = state.navigatorKey.currentContext;
  if (ctx == null || !ctx.mounted) return;
  final where = Platform.isMacOS
      ? 'in the menu bar at the top of the screen'
      : 'in the system tray at the bottom right of the screen (you may need to click ^ to see it)';
  await showDialog<void>(
    context: ctx,
    builder: (c) => AlertDialog(
      title: const Text('PopaYap keeps running'),
      content: SizedBox(
        width: 420,
        child: Text(
          'PopaYap stays open $where, so messages and files from your contacts can arrive.\n\n'
          'To open it again, click its icon. To stop it, click the icon and select Quit PopaYap.',
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
    ),
  );
}

class PopaYapApp extends StatelessWidget {
  const PopaYapApp({super.key, required this.state, required this.needsName});
  final AppState state;
  final bool needsName;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D6B), brightness: b),
      fontFamilyFallback: emojiFontFallback,
    );
    return MaterialApp(
      title: 'PopaYap',
      debugShowCheckedModeBanner: false,
      // The emoji picker uses Flutter's own material widgets, which need
      // their localizations next to material_ui's.
      localizationsDelegates: const [
        DefaultMaterialLocalizations.delegate,
        fm.DefaultMaterialLocalizations.delegate,
        DefaultWidgetsLocalizations.delegate,
      ],
      navigatorKey: state.navigatorKey,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: needsName ? _NameScreen(state: state) : HomeScreen(state: state),
    );
  }
}

class _NameScreen extends StatefulWidget {
  const _NameScreen({required this.state});
  final AppState state;
  @override
  State<_NameScreen> createState() => _NameScreenState();
}

class _NameScreenState extends State<_NameScreen> {
  final _c = TextEditingController();

  void _save() {
    final n = _c.text.trim();
    if (n.isEmpty) return;
    widget.state.node.setName(n);
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => HomeScreen(state: widget.state)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Image.asset('assets/logo/logo_256.png', width: 96, height: 96),
            const SizedBox(height: 16),
            Text('Welcome to PopaYap', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 8),
            const Text('Give this computer a name. People you pair with see this name.'),
            const SizedBox(height: 16),
            TextField(
              controller: _c,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'For example: Study Mac', border: OutlineInputBorder()),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _save, child: const Text('Continue')),
          ],
        ),
      ),
    ),
  );
}
