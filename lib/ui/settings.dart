import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'autostart.dart';
import 'update_ui.dart';
import 'video_test.dart';
import '../core/updater.dart';

import 'package:url_launcher/url_launcher.dart';

Future<void> showSettingsDialog(BuildContext context, AppState state) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _SettingsDialog(state: state),
  );
}

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.state});
  final AppState state;
  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  static const _mb = 1024 * 1024;
  static const _autoAcceptChoices = [
    (0, 'Never (always ask)'),
    (10 * _mb, 'Up to 10 MB'),
    (100 * _mb, 'Up to 100 MB'),
    (1024 * _mb, 'Up to 1 GB'),
    (1 << 50, 'Any size'),
  ];

  int _autoAcceptValue(String peerId) {
    final v = int.tryParse(widget.state.node.store.getSetting('autoAccept:$peerId') ?? '') ?? 0;
    return _autoAcceptChoices.any((c) => c.$1 == v) ? v : 0;
  }

  late final _name = TextEditingController(text: widget.state.node.name);
  bool? _autostart;
  bool _checking = false;
  String? _updateMsg;

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _updateMsg = null;
    });
    final msg = await widget.state.checkForUpdates(manual: true);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _updateMsg = msg;
    });
    if (widget.state.update != null) {
      Navigator.pop(context);
      await showUpdateDialog(widget.state.navigatorKey.currentContext!, widget.state);
    }
  }

  @override
  void initState() {
    super.initState();
    if (Autostart.supported) {
      Autostart.isEnabled().then((v) {
        if (mounted) setState(() => _autostart = v);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.state.node;
    final peers = node.pairedPeers;
    return AlertDialog(
      title: const Text('Settings'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name of this device'),
              ),
              const SizedBox(height: 16),
              const Text('Received files are saved in:'),
              Row(
                children: [
                  Expanded(child: SelectableText(node.downloadDir)),
                  TextButton(
                    onPressed: () async {
                      final dir = await getDirectoryPath();
                      if (dir != null) {
                        await node.setDownloadDir(dir);
                        setState(() {});
                      }
                    },
                    child: const Text('Change'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Sounds'),
                subtitle: const Text('New message, file offer, file received or sent, errors'),
                value: widget.state.sounds.enabled,
                onChanged: (v) => setState(() => widget.state.setSounds(v)),
              ),
              if (Autostart.supported)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Start PopaYap when I sign in'),
                  subtitle: const Text('Runs in the background, so messages and files can arrive'),
                  value: _autostart ?? false,
                  onChanged: _autostart == null
                      ? null
                      : (v) async {
                          final messenger = ScaffoldMessenger.of(context);
                          try {
                            await Autostart.setEnabled(v);
                          } catch (e) {
                            messenger.showSnackBar(SnackBar(content: Text('$e')));
                          }
                          final now = await Autostart.isEnabled();
                          if (mounted) setState(() => _autostart = now);
                        },
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Notification popups'),
                subtitle: const Text('When PopaYap is in the background'),
                value: widget.state.popups,
                onChanged: (v) => setState(() => widget.state.setPopups(v)),
              ),
              if (widget.state.popups)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () {
                      widget.state.testPopup();
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('A test popup shows in 5 seconds. Switch to another window to see it.')));
                    },
                    child: const Text('Send a test popup in 5 seconds'),
                  ),
                ),
              if (widget.state.popups)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show message text and file names in popups'),
                  value: widget.state.popupText,
                  onChanged: (v) => setState(() => widget.state.setPopupText(v)),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => showVideoTestDialog(context, widget.state.node),
                  child: const Text('Microphone, speaker and camera (test and choose)'),
                ),
              ),
              const SizedBox(height: 8),
              const Text('Paired devices'),
              if (peers.isEmpty) const Text('None'),
              for (final p in peers)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(p.info.name),
                  subtitle: Row(children: [
                    const Text('Accept files without asking: '),
                    DropdownButton<int>(
                      isDense: true,
                      value: _autoAcceptValue(p.id),
                      items: [
                        for (final (bytes, label) in _autoAcceptChoices)
                          DropdownMenuItem(value: bytes, child: Text(label)),
                      ],
                      onChanged: (v) async {
                        await node.setSetting('autoAccept:${p.id}', '${v ?? 0}');
                        setState(() {});
                      },
                    ),
                  ]),
                  trailing: TextButton(
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text('Unpair ${p.info.name}?'),
                          content: const Text('You must pair again to send messages. Chat history stays.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Unpair')),
                          ],
                        ),
                      );
                      if (ok == true) {
                        if (widget.state.selectedPeerId == p.id) widget.state.select(null);
                        await node.unpair(p.id);
                        setState(() {});
                      }
                    },
                    child: const Text('Unpair'),
                  ),
                ),
              const Divider(height: 24),
              Row(
                children: [
                  Expanded(child: Text('PopaYap $appVersion')),
                  if (Updater.supported)
                    TextButton(
                      onPressed: _checking ? null : _check,
                      child: Text(_checking ? 'Checking...' : 'Check for updates'),
                    ),
                ],
              ),
              if (_updateMsg != null) Text(_updateMsg!),
              if (Updater.supported)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Check for updates automatically'),
                  subtitle: const Text('Asks GitHub for the newest version twice a day. Sends no personal data.'),
                  value: widget.state.autoUpdateCheck,
                  onChanged: (v) => setState(() => widget.state.setAutoUpdateCheck(v)),
                ),
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () => launchUrl(Uri.parse(projectPage)),
                child: const Text('Website, source code and license'),
              ),
              if (Platform.isWindows)
                Text(
                  'Emoji graphics by Twemoji (CC-BY 4.0)',
                  style: TextStyle(color: Theme.of(context).colorScheme.outline, fontSize: 12),
                ),
              Text(
                'This device ID: ${node.id.substring(0, 8)}',
                style: TextStyle(color: Theme.of(context).colorScheme.outline, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(
          onPressed: () {
            final n = _name.text.trim();
            if (n.isNotEmpty) node.setName(n);
            Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
