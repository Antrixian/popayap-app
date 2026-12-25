import 'dart:io';

import 'package:path/path.dart' as p;

import 'updater.dart';

/// Up to 1.4.5 the Windows installer installed PopaYap for one account,
/// into %LOCALAPPDATA%\Programs\PopaYap. Now it installs for all accounts,
/// into Program Files. The first time an account runs the new copy, this
/// removes that account's old copy. Chats and settings are in %APPDATA% and
/// are not touched.
class OldInstall {
  static String? get _oldDir {
    final local = Platform.environment['LOCALAPPDATA'];
    return local == null || local.isEmpty ? null : p.join(local, 'Programs', 'PopaYap');
  }

  static Future<void> removeIfReplaced() async {
    try {
      if (!Updater.installedWithSetup) return; // also false on macOS
      final old = _oldDir;
      final exe = Platform.resolvedExecutable;
      if (old == null || p.equals(old, p.dirname(exe)) || !await Directory(old).exists()) return;
      final work = await Directory.systemTemp.createTemp('popayap_old_');
      try {
        final script = File(p.join(work.path, 'remove_old.ps1'));
        await script.writeAsString(windowsScript);
        await Process.run('powershell.exe', [
          '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path, //
          '-Old', old, '-Exe', exe,
        ]);
      } finally {
        await work.delete(recursive: true);
      }
    } catch (_) {
      // The next start tries again.
    }
  }

  /// Shortcuts the user made or pinned are pointed at the new copy. The old
  /// Start menu entry goes, because the new install has one for everyone.
  /// The folder goes last, so a failure before it is tried again.
  static const windowsScript = r'''
param([string]$Old, [string]$Exe)
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:TEMP 'popayap_old_install.log'
function Log($m) { "$(Get-Date -Format o) $m" | Out-File $log -Append -Encoding utf8 }
try {
  Log "removing $Old"
  $sh = New-Object -ComObject WScript.Shell
  $pins = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
  foreach ($dir in [Environment]::GetFolderPath('Desktop'), $pins) {
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
    foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.lnk) {
      $l = $sh.CreateShortcut($f.FullName)
      if ($l.TargetPath -ne (Join-Path $Old 'popayap.exe')) { continue }
      $l.TargetPath = $Exe
      $l.WorkingDirectory = Split-Path $Exe
      $l.Save()
      Log "shortcut updated: $($f.FullName)"
    }
  }
  $start = Join-Path ([Environment]::GetFolderPath('Programs')) 'PopaYap.lnk'
  if (Test-Path -LiteralPath $start) { Remove-Item -LiteralPath $start -Force }
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{8C1E2B47-3D5A-4F7B-9E61-2A0C5B9D4E13}_is1'
  if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -Recurse -Force }
  Remove-Item -LiteralPath $Old -Recurse -Force
  Log 'ok'
} catch {
  Log "failed: $_"
}
''';
}
