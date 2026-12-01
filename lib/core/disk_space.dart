import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

class DiskSpace {
  DiskSpace(this.freeBytes, this.totalBytes);
  final int freeBytes;
  final int totalBytes;
}

/// Safety margin: the larger of 500 MB or 2 % of the volume.
int safetyMargin(int volumeBytes) {
  const minMargin = 500 * 1024 * 1024;
  final pct = volumeBytes ~/ 50;
  return pct > minMargin ? pct : minMargin;
}

/// Free and total bytes of the volume that holds [path].
/// [path] must exist.
Future<DiskSpace> diskSpaceOf(String path) async {
  if (Platform.isWindows) return _windows(path);
  final r = await Process.run('df', ['-Pk', path]);
  if (r.exitCode != 0) {
    throw FileSystemException('df failed: ${r.stderr}', path);
  }
  final lines = (r.stdout as String).trim().split('\n');
  final cols = lines.last.trim().split(RegExp(r'\s+'));
  // Filesystem 1024-blocks Used Available Capacity Mounted-on
  final total = int.parse(cols[1]) * 1024;
  final avail = int.parse(cols[3]) * 1024;
  return DiskSpace(avail, total);
}

typedef _GetDiskFreeSpaceExNative = Int32 Function(Pointer<Utf16> dir,
    Pointer<Uint64> freeToCaller, Pointer<Uint64> total, Pointer<Uint64> free);
typedef _GetDiskFreeSpaceExDart = int Function(Pointer<Utf16> dir,
    Pointer<Uint64> freeToCaller, Pointer<Uint64> total, Pointer<Uint64> free);

DiskSpace _windows(String path) {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final fn = kernel32.lookupFunction<_GetDiskFreeSpaceExNative,
      _GetDiskFreeSpaceExDart>('GetDiskFreeSpaceExW');
  final dir = path.toNativeUtf16();
  final freeToCaller = calloc<Uint64>();
  final total = calloc<Uint64>();
  final free = calloc<Uint64>();
  try {
    final ok = fn(dir, freeToCaller, total, free);
    if (ok == 0) throw FileSystemException('GetDiskFreeSpaceExW failed', path);
    return DiskSpace(freeToCaller.value, total.value);
  } finally {
    calloc.free(dir);
    calloc.free(freeToCaller);
    calloc.free(total);
    calloc.free(free);
  }
}
