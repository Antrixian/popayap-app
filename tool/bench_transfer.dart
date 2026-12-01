// ignore_for_file: avoid_print
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:popayap/core/identity.dart';
import 'package:popayap/core/models.dart';
import 'package:popayap/core/node.dart';
import 'package:popayap/core/store.dart';

Future<Node> mk(String name, Directory root) async {
  final s = Store.open(':memory:')..setSetting('name', name);
  final n = Node(identity: DeviceIdentity.generate(), store: s,
      downloadDir: () => Directory(p.join(root.path, name)), osName: 't',
      httpPort: 0, enableDiscovery: false);
  n.onPairRequest = (_) async => true;
  n.onOfferPending = (o) => n.acceptOffer(o.offerId);
  await n.start();
  return n;
}

Future<void> main(List<String> args) async {
  final root = await Directory.systemTemp.createTemp('bench');
  final a = await mk('A', root), b = await mk('B', root);
  final bi = b.selfInfo.copyWith(host: '127.0.0.1');
  await a.preparePair(bi);
  await a.confirmPair((await a.requestPair(bi))!, true);
  final sw = Stopwatch()..start();
  final m = (await a.sendFiles(b.id, [args[0]])).single;
  var lastP = 0;
  while (m.status != MessageStatus.done && m.status != MessageStatus.failed) {
    await Future<void>.delayed(const Duration(seconds: 1));
    print('${sw.elapsed.inSeconds}s ${formatBytes(m.progressBytes)} ${formatBytes(m.progressBytes - lastP)}/s ${m.status} ${m.detail ?? ''}');
    lastP = m.progressBytes;
  }
  final mb = File(args[0]).lengthSync() / 1048576;
  print('${m.status} ${mb.toStringAsFixed(0)} MB in ${sw.elapsedMilliseconds / 1000}s');
  await a.stop(); await b.stop(); await root.delete(recursive: true);
}
