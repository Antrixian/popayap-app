import 'dart:io';

import 'package:path/path.dart' as p;

/// "Start at login": PopaYap starts hidden in the tray / menu bar when the
/// user signs in, so contacts can reach this computer.
///
/// Windows: a value in HKCU\...\Run. macOS: a LaunchAgent plist.
/// No admin rights are needed for either.
class Autostart {
  static const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _label = 'app.popayap.popayap.login';

  static bool get supported => Platform.isWindows || Platform.isMacOS;

  static String get _plistPath =>
      p.join(Platform.environment['HOME'] ?? '', 'Library', 'LaunchAgents', '$_label.plist');

  /// /Applications/PopaYap.app (from .../PopaYap.app/Contents/MacOS/PopaYap).
  static String get _macBundle => p.dirname(p.dirname(p.dirname(Platform.resolvedExecutable)));

  static Future<bool> isEnabled() async {
    if (Platform.isWindows) {
      final r = await Process.run('reg', ['query', _runKey, '/v', 'PopaYap']);
      return r.exitCode == 0;
    }
    if (Platform.isMacOS) return File(_plistPath).exists();
    return false;
  }

  static Future<void> setEnabled(bool on) async {
    if (Platform.isWindows) {
      final args = on
          ? ['add', _runKey, '/v', 'PopaYap', '/t', 'REG_SZ', '/d', '"${Platform.resolvedExecutable}" --hidden', '/f']
          : ['delete', _runKey, '/v', 'PopaYap', '/f'];
      final r = await Process.run('reg', args);
      if (r.exitCode != 0 && on) throw Exception('Could not set start at login: ${r.stderr}');
    } else if (Platform.isMacOS) {
      final f = File(_plistPath);
      if (!on) {
        if (await f.exists()) await f.delete();
        return;
      }
      await f.parent.create(recursive: true);
      await f.writeAsString('''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$_label</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-g</string>
    <string>-a</string>
    <string>${_xml(_macBundle)}</string>
    <string>--args</string>
    <string>--hidden</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
''');
    }
  }

  /// If start at login is on, point it at this copy of the app. This keeps
  /// it working after the user moves or replaces the app.
  static Future<void> refresh() async {
    try {
      if (supported && await isEnabled()) await setEnabled(true);
    } catch (_) {}
  }

  static String _xml(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
}
