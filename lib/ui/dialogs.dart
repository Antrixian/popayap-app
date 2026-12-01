import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/engine.dart';

String formatCode(String code) => '${code.substring(0, 3)} ${code.substring(3)}';

Widget _codeBox(BuildContext context, String code) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(formatCode(code),
          style: Theme.of(context)
              .textTheme
              .displaySmall
              ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()], letterSpacing: 4)),
    );

/// Another device asks to pair with this one.
Future<bool> showIncomingPairDialog(BuildContext context, IncomingPairRequest r) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('Pair with ${r.peer.name}?'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Check that ${r.peer.name} shows the same code:'),
        const SizedBox(height: 16),
        _codeBox(ctx, r.code),
        const SizedBox(height: 16),
        const Text('If the codes are different, select Decline.'),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Decline')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Codes match, pair')),
      ],
    ),
  );
  return ok ?? false;
}

/// This device asks another device to pair. Runs the whole flow.
Future<void> runOutgoingPair(BuildContext context, EngineClient node, PeerInfo peer) async {
  final messenger = ScaffoldMessenger.of(context);
  String code;
  try {
    code = await node.preparePair(peer);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('$e')));
    return;
  }
  if (!context.mounted) return;
  final nav = Navigator.of(context);
  var cancelled = false;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('Pairing with ${peer.name}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Your code:'),
        const SizedBox(height: 16),
        _codeBox(ctx, code),
        const SizedBox(height: 16),
        Text('Waiting for someone to accept on ${peer.name}...'),
        const SizedBox(height: 12),
        const LinearProgressIndicator(),
      ]),
      actions: [
        TextButton(
            onPressed: () {
              cancelled = true;
              Navigator.pop(ctx);
            },
            child: const Text('Cancel')),
      ],
    ),
  );
  PairedPeer? result;
  Object? error;
  try {
    result = await node.requestPair(peer);
  } catch (e) {
    error = e;
  }
  if (cancelled) {
    if (result != null) await node.confirmPair(result, false);
    return;
  }
  nav.pop();
  if (result == null) {
    messenger.showSnackBar(SnackBar(
        content: Text(error != null
            ? 'Pairing failed: $error'
            : '${peer.name} declined the pairing.')));
    return;
  }
  if (!context.mounted) return;
  final match = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('${peer.name} accepted'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Does ${peer.name} show this code?'),
        const SizedBox(height: 16),
        _codeBox(ctx, code),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes, pair')),
      ],
    ),
  );
  await node.confirmPair(result, match ?? false);
  messenger.showSnackBar(SnackBar(
      content: Text(match == true
          ? 'Paired with ${peer.name}.'
          : 'Pairing cancelled. The codes did not match.')));
}

Future<void> showAddByIpDialog(BuildContext context, EngineClient node) async {
  final controller = TextEditingController();
  final messenger = ScaffoldMessenger.of(context);
  final host = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Add device by IP address'),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'For example 192.168.1.23'),
        onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Find')),
      ],
    ),
  );
  if (host == null || host.isEmpty) return;
  // Accept "host" or "host:port".
  final parts = host.split(':');
  final info = await node.probe(parts.first,
      port: parts.length == 2 ? int.tryParse(parts[1]) : null);
  messenger.showSnackBar(SnackBar(
      content: Text(info == null
          ? 'No PopaYap app found at $host.'
          : 'Found ${info.name}. It is in the Nearby list.')));
}
