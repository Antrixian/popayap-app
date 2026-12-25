import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/models.dart';
import '../core/updater.dart';
import 'app_state.dart';

/// Thin bar at the top of the window when a new version is available.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final r = state.update;
    if (r == null || state.updateDismissed) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: [
            Icon(Icons.system_update_alt, color: cs.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'PopaYap ${r.version} is available. You have $appVersion.',
                style: TextStyle(color: cs.onSecondaryContainer),
              ),
            ),
            TextButton(onPressed: state.dismissUpdate, child: const Text('Later')),
            const SizedBox(width: 8),
            FilledButton(onPressed: () => showUpdateDialog(context, state), child: const Text('Update')),
          ],
        ),
      ),
    );
  }
}

/// Shows what is new, then downloads, checks and installs the update.
Future<void> showUpdateDialog(BuildContext context, AppState state) async {
  final r = state.update;
  if (r == null) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(state: state, release: r),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.state, required this.release});
  final AppState state;
  final ReleaseInfo release;
  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _busy = false;
  int _got = 0, _total = 0;
  String? _error;
  String _step = '';

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _error = null;
      _step = 'Downloading...';
    });
    try {
      final why = await Updater.blocker();
      if (why != null) throw UpdateException(why);
      final zip = await widget.state.updater.download(
        widget.release,
        onProgress: (g, t) => setState(() {
          _got = g;
          _total = t;
        }),
      );
      setState(() => _step = Updater.installedWithSetup
          ? 'Windows asks for permission: select Yes. If you see no question, click the flashing '
                'shield in the taskbar. PopaYap then closes and opens again.'
          : 'Installing. PopaYap closes and opens again...');
      await Updater.startInstall(zip);
      await widget.state.quitApp?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    return AlertDialog(
      title: Text('Update to PopaYap ${r.version}'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'You have version $appVersion. Chats, contacts and settings stay. '
              'Transfers that are running continue after the restart.'
              '${Platform.isWindows && Updater.installedWithSetup ? ' The update is for all accounts on this computer. '
                        'PopaYap closes in other accounts that are signed in, until they open it again.' : ''}',
            ),
            if (r.notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text("What's new:", style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(child: SelectableText(r.notes)),
              ),
            ],
            if (_busy) ...[
              const SizedBox(height: 16),
              Text(_step),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: _total > 0 ? _got / _total : null),
              if (_total > 0) Text('${formatBytes(_got)} of ${formatBytes(_total)}'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              TextButton(
                onPressed: () => launchUrl(Uri.parse(r.pageUrl)),
                child: const Text('Download from the website instead'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!_busy) TextButton(onPressed: () => Navigator.pop(context), child: const Text('Later')),
        if (!_busy) FilledButton(onPressed: _run, child: Text(_error == null ? 'Update and restart' : 'Try again')),
      ],
    );
  }
}
