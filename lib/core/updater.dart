import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:pointycastle/asn1.dart';

import 'release_key.dart';

/// The version of this build. CI sets it with
/// --dart-define=POPAYAP_VERSION=x.y.z. Local builds are "0.0.0-dev".
const appVersion = String.fromEnvironment('POPAYAP_VERSION', defaultValue: '0.0.0-dev');

/// Where releases are published (GitHub Releases of the public repo).
const updateRepo = 'Antrixian/popayap-app';
const releasesPage = 'https://github.com/$updateRepo/releases';
const projectPage = 'https://github.com/$updateRepo';

class ReleaseAsset {
  ReleaseAsset(this.name, this.url, this.size);
  final String name;
  final String url;
  final int size;
}

class ReleaseInfo {
  ReleaseInfo({required this.version, required this.notes, required this.pageUrl, required this.assets});
  final String version;
  final String notes;
  final String pageUrl;
  final Map<String, ReleaseAsset> assets;

  static ReleaseInfo fromGitHub(Map<String, Object?> j) => ReleaseInfo(
    version: _clean(j['tag_name'] as String? ?? ''),
    notes: (j['body'] as String?)?.trim() ?? '',
    pageUrl: j['html_url'] as String? ?? releasesPage,
    assets: {
      for (final a in (j['assets'] as List? ?? const []).cast<Map>())
        a['name'] as String: ReleaseAsset(
          a['name'] as String,
          a['browser_download_url'] as String,
          (a['size'] as num?)?.toInt() ?? 0,
        ),
    },
  );
}

String _clean(String v) => v.trim().replaceFirst(RegExp('^[vV]'), '');

/// Compares two versions like 1.2.3 or 1.2.3-dev.4.
/// A pre-release (with "-") is older than the same version without it.
int compareVersions(String a, String b) {
  List<String> split(String v) => _clean(v).split('-');
  List<int> nums(String core) => [
    for (final x in (core.split('.')..addAll(['0', '0', '0'])).take(3)) int.tryParse(x) ?? 0,
  ];
  final pa = split(a), pb = split(b);
  final na = nums(pa.first), nb = nums(pb.first);
  for (var i = 0; i < 3; i++) {
    if (na[i] != nb[i]) return na[i].compareTo(nb[i]);
  }
  final preA = pa.length > 1, preB = pb.length > 1;
  if (preA != preB) return preA ? -1 : 1;
  if (!preA) return 0;
  return pa.sublist(1).join('-').compareTo(pb.sublist(1).join('-'));
}

/// Reads "SHA256SUMS.txt": lines of `hex  file-name`.
Map<String, String> parseChecksums(String text) => {
  for (final line in const LineSplitter().convert(text))
    if (RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim()) case final m?)
      m.group(2)!.trim(): m.group(1)!.toLowerCase(),
};

/// Checks an ECDSA P-256 / SHA-256 signature in DER form, as made by
/// `openssl dgst -sha256 -sign key.pem`, against [publicKeyPem].
bool verifyReleaseSignature(String publicKeyPem, List<int> data, List<int> derSignature) {
  try {
    final seq = ASN1Parser(Uint8List.fromList(derSignature)).nextObject() as ASN1Sequence;
    final r = (seq.elements![0] as ASN1Integer).integer!;
    final s = (seq.elements![1] as ASN1Integer).integer!;
    return CryptoUtils.ecVerify(CryptoUtils.ecPublicKeyFromPem(publicKeyPem), Uint8List.fromList(data),
        ECSignature(r, s), algorithm: 'SHA-256/ECDSA');
  } catch (_) {
    return false;
  }
}

class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Checks GitHub Releases, downloads the update for this system, checks it,
/// and starts a small script that replaces the app after it quits.
class Updater {
  Updater({
    HttpClient? client,
    String? assetNameOverride,
    this.apiBase = 'https://api.github.com',
    this.signingKeyPem = releaseSigningKeyPem,
  }) : _client = client ?? HttpClient(),
       _assetOverride = assetNameOverride;

  /// Only releases whose SHA256SUMS.txt is signed with this key install
  /// (the private key stays with the owner; CI signs with a repo secret).
  final String signingKeyPem;
  final HttpClient _client;
  final String? _assetOverride;

  /// Tests point this at a local server.
  final String apiBase;

  String? get _asset => _assetOverride ?? assetName;

  static bool get supported => Platform.isWindows || Platform.isMacOS;

  static String? get assetName => Platform.isWindows
      ? (installedWithSetup ? windowsSetupAsset : 'PopaYap-windows-x64.zip')
      : Platform.isMacOS
      ? 'PopaYap-macos.zip'
      : null;

  static const windowsSetupAsset = 'PopaYap-windows-setup.exe';

  /// True when this Windows copy came from the installer (its uninstaller
  /// sits next to popayap.exe). Such copies update by running the new
  /// installer, which needs no script.
  static bool get installedWithSetup =>
      Platform.isWindows && File(p.join(p.dirname(Platform.resolvedExecutable), 'unins000.exe')).existsSync();

  /// The newest release, or null when none is published yet.
  Future<ReleaseInfo?> latest() async {
    final req = await _client
        .getUrl(Uri.parse('$apiBase/repos/$updateRepo/releases/latest'))
        .timeout(const Duration(seconds: 15));
    req.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'PopaYap-updater');
    final res = await req.close().timeout(const Duration(seconds: 15));
    final body = await utf8.decodeStream(res);
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw UpdateException('Update server answered ${res.statusCode}.');
    return ReleaseInfo.fromGitHub((jsonDecode(body) as Map).cast());
  }

  /// A newer release for this system, or null.
  Future<ReleaseInfo?> newer() async {
    final r = await latest();
    if (r == null || _asset == null || !r.assets.containsKey(_asset)) return null;
    return compareVersions(r.version, appVersion) > 0 ? r : null;
  }

  /// Why this copy cannot replace itself, or null when it can.
  static Future<String?> blocker() async {
    if (!supported) return 'Updates in the app work on Windows and macOS only.';
    final exe = Platform.resolvedExecutable;
    if (Platform.isMacOS) {
      final bundle = macBundle;
      if (!bundle.endsWith('.app')) return 'PopaYap is not running from an app bundle.';
      if (bundle.contains('/AppTranslocation/')) {
        return 'Move PopaYap.app to the Applications folder, open it from there, then try again.';
      }
      if (!await _writable(p.dirname(bundle))) return 'PopaYap cannot write to ${p.dirname(bundle)}.';
    } else if (!installedWithSetup && !await _writable(p.dirname(exe))) {
      // (An installed copy is in Program Files. Its installer asks Windows
      // for permission, so the app itself needs no write access.)
      return 'PopaYap cannot write to its folder ${p.dirname(exe)}. Move the PopaYap folder to your user folder.';
    }
    return null;
  }

  static String get macBundle => p.dirname(p.dirname(p.dirname(Platform.resolvedExecutable)));

  static Future<bool> _writable(String dir) async {
    try {
      final f = File(p.join(dir, '.popayap_write_test'));
      await f.writeAsString('x');
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Downloads the update and checks its SHA-256 against SHA256SUMS.txt.
  Future<File> download(ReleaseInfo r, {void Function(int got, int total)? onProgress}) async {
    final asset = r.assets[_asset];
    if (asset == null) throw UpdateException('This release has no download for this computer.');
    final sums = r.assets['SHA256SUMS.txt'];
    if (sums == null) throw UpdateException('This release has no checksum file.');
    final sig = r.assets['SHA256SUMS.txt.sig'];
    if (sig == null) throw UpdateException('This release is not signed, so PopaYap will not install it.');
    final sumsBytes = await _getBytes(sums.url);
    if (!verifyReleaseSignature(signingKeyPem, sumsBytes, await _getBytes(sig.url))) {
      throw UpdateException('This release is not signed with the PopaYap key, so it will not be installed.');
    }
    final expected = parseChecksums(utf8.decode(sumsBytes))[asset.name];
    if (expected == null) throw UpdateException('The checksum file does not list ${asset.name}.');

    final dir = await Directory(p.join(Directory.systemTemp.path, 'popayap_update')).create(recursive: true);
    final file = File(p.join(dir.path, asset.name));
    final req = await _client.getUrl(Uri.parse(asset.url));
    req.headers.set(HttpHeaders.userAgentHeader, 'PopaYap-updater');
    final res = await req.close();
    if (res.statusCode != 200) throw UpdateException('Download failed (${res.statusCode}).');
    final total = res.contentLength > 0 ? res.contentLength : asset.size;
    final sink = file.openWrite();
    var got = 0;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        sink.add(chunk);
        got += chunk.length;
        onProgress?.call(got, total);
      }
    } finally {
      await sink.close();
    }
    final path = file.path;
    final actual = await Isolate.run(() async => (await crypto.sha256.bind(File(path).openRead()).first).toString());
    if (actual != expected) {
      await file.delete();
      throw UpdateException('The download is damaged (checksum does not match). Try again.');
    }
    return file;
  }

  Future<List<int>> _getBytes(String url) async {
    final req = await _client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'PopaYap-updater');
    final res = await req.close();
    if (res.statusCode != 200) throw UpdateException('Download failed (${res.statusCode}).');
    final b = BytesBuilder(copy: false);
    await for (final c in res) {
      b.add(c);
    }
    return b.takeBytes();
  }

  /// Starts the installer (Windows, installed copy) or the install script
  /// (zip copy, macOS). It waits until this app quits, replaces the app
  /// files, and opens PopaYap again. The caller must quit the app right
  /// after this returns. If the user does not allow the installer, this
  /// throws and the app keeps running.
  static Future<void> startInstall(File zip) async {
    final work = await Directory.systemTemp.createTemp('popayap_install_');
    if (Platform.isWindows && p.basename(zip.path) == windowsSetupAsset) {
      // The installer waits until this app quits (or ends it after 20 s),
      // replaces the files and opens PopaYap again. /SILENT shows only a
      // progress window. Its own log goes to %TEMP%\popayap_setup.log.
      await _logWindows('starting installer ${zip.path}');
      final ready = File(p.join(work.path, 'ready'));
      final setup = await Process.start(zip.path, [
        '/SILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/UPDATE=1',
        '/READY=${ready.path}',
        '/LOG=${p.join(Directory.systemTemp.path, 'popayap_setup.log')}',
      ]);
      // PopaYap is installed for all accounts, so Windows asks for an
      // administrator first. Setup writes the ready file after a Yes. After
      // a No it ends, and PopaYap must stay open.
      var ended = false;
      unawaited(setup.exitCode.then((_) => ended = true));
      while (!await ready.exists()) {
        if (ended && !await ready.exists()) {
          await _logWindows('installer ended before it started to install');
          throw UpdateException('The update was not installed, because Windows did not get permission. '
              'Try again and select Yes when Windows asks.');
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } else if (Platform.isWindows) {
      final script = File(p.join(work.path, 'update.ps1'));
      await script.writeAsString(windowsScript);
      await _logWindows('starting install script');
      await Process.start('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        script.path,
        '-ProcId',
        '$pid',
        '-Zip',
        zip.path,
        '-Dest',
        p.dirname(Platform.resolvedExecutable),
        '-Exe',
        Platform.resolvedExecutable,
      ], mode: ProcessStartMode.detached);
    } else if (Platform.isMacOS) {
      // Unpack now, so a damaged zip fails while the app still runs.
      final stage = p.join(work.path, 'stage');
      final r = await Process.run('/usr/bin/ditto', ['-x', '-k', zip.path, stage]);
      final newApp = p.join(stage, 'PopaYap.app');
      if (r.exitCode != 0 || !await Directory(newApp).exists()) {
        throw UpdateException('Could not unpack the update.');
      }
      final script = File(p.join(work.path, 'update.sh'));
      await script.writeAsString(macScript);
      await Process.start('/bin/sh', [
        script.path,
        '$pid',
        newApp,
        macBundle,
        p.join(work.path, 'update.log'),
      ], mode: ProcessStartMode.detached);
    } else {
      throw UpdateException('Updates in the app work on Windows and macOS only.');
    }
  }

  /// Starts %TEMP%\popayap_update.log, so a failed update leaves a trace.
  static Future<void> _logWindows(String what) async {
    try {
      await File(p.join(Directory.systemTemp.path, 'popayap_update.log'))
          .writeAsString('${DateTime.now().toIso8601String()} app $appVersion: $what\n');
    } catch (_) {}
  }

  static const windowsScript = r'''
param([int]$ProcId, [string]$Zip, [string]$Dest, [string]$Exe)
$log = Join-Path $env:TEMP 'popayap_update.log'
function Log($m) { "$(Get-Date -Format o) $m" | Out-File $log -Append -Encoding utf8 }
try {
  Log "script started: pid=$ProcId dest=$Dest"
  # Wait for PopaYap to quit. If it is still running after 20 s, end it,
  # because Windows does not let us replace files that are in use.
  $p = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
  if ($p) {
    if (-not $p.WaitForExit(20000)) {
      Log 'app still running after 20 s: ending it'
      Stop-Process -Id $ProcId -Force -ErrorAction SilentlyContinue
      $p.WaitForExit(10000) | Out-Null
    }
  }
  Log 'app has quit'
  Start-Sleep -Milliseconds 700
  $stage = Join-Path $env:TEMP ('popayap_stage_' + [guid]::NewGuid())
  Expand-Archive -LiteralPath $Zip -DestinationPath $stage -Force -ErrorAction Stop
  if (-not (Test-Path (Join-Path $stage 'popayap.exe'))) { throw 'popayap.exe is missing from the update.' }
  Log 'unpacked'
  robocopy $stage $Dest /E /R:10 /W:1 /NFL /NDL /NJH /NJS | Out-Null
  $code = $LASTEXITCODE
  if ($code -ge 8) { throw "robocopy failed with code $code" }
  Log "copied (robocopy $code)"
  Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item $Zip -Force -ErrorAction SilentlyContinue
  Log 'ok'
} catch {
  Log "failed: $_"
}
Start-Process -FilePath $Exe
Log 'restarted PopaYap'
''';

  static const macScript = r'''#!/bin/sh
PID="$1"; NEW="$2"; BUNDLE="$3"; LOG="$4"
i=0
while kill -0 "$PID" 2>/dev/null && [ $i -lt 120 ]; do sleep 0.5; i=$((i+1)); done
OLD="$BUNDLE.old-update"
rm -rf "$OLD"
if mv "$BUNDLE" "$OLD"; then
  if /usr/bin/ditto "$NEW" "$BUNDLE"; then
    rm -rf "$OLD"; echo "ok $(date)" > "$LOG"
  else
    rm -rf "$BUNDLE"; mv "$OLD" "$BUNDLE"; echo "copy failed $(date)" > "$LOG"
  fi
else
  echo "move failed $(date)" > "$LOG"
fi
/usr/bin/xattr -dr com.apple.quarantine "$BUNDLE" 2>/dev/null
/usr/bin/open "$BUNDLE"
''';
}
