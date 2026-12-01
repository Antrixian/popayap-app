import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/models.dart';
import 'app_state.dart';
import 'dialogs.dart';
import 'paste.dart';
import 'settings.dart';
import 'update_ui.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => Scaffold(
        body: Column(children: [
          UpdateBanner(state: state),
          Expanded(
            child: Row(children: [
              SizedBox(width: 300, child: _Sidebar(state: state)),
              const VerticalDivider(width: 1),
              Expanded(
                child: state.selectedPeer == null
                    ? const _EmptyChat()
                    : _ChatView(key: ValueKey(state.selectedPeerId), state: state, peer: state.selectedPeer!),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat();
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.forum_outlined, size: 64, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          const Text('Select a device to chat.'),
          const SizedBox(height: 4),
          Text('New device? Pair it from the Nearby list.',
              style: TextStyle(color: Theme.of(context).colorScheme.outline)),
        ]),
      );
}

IconData _osIcon(String os) => switch (os) {
      'macos' => Icons.laptop_mac,
      'windows' => Icons.laptop_windows,
      _ => Icons.computer,
    };

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final node = state.node;
    final scheme = Theme.of(context).colorScheme;
    final paired = node.pairedPeers;
    final nearby = node.unpairedNearby;
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(children: [
        ListTile(
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          title: const Text('PopaYap', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20)),
          subtitle: Text('This device: ${node.name}'),
          trailing: IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => showSettingsDialog(context, state),
          ),
        ),
        Expanded(
          child: ListView(children: [
            const _SectionHeader('Contacts'),
            if (paired.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text('No paired devices yet.'),
              ),
            for (final p in paired)
              ListTile(
                selected: p.id == state.selectedPeerId,
                leading: Stack(children: [
                  Icon(_osIcon(p.info.os), size: 32),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: node.isOnline(p.id) ? Colors.green : scheme.outline,
                        border: Border.all(color: scheme.surface, width: 1.5),
                      ),
                    ),
                  ),
                ]),
                title: Text(p.info.name),
                subtitle: Text(node.isOnline(p.id) ? 'Online' : 'Offline'),
                trailing: (state.unread[p.id] ?? 0) > 0
                    ? Badge(label: Text('${state.unread[p.id]}'))
                    : null,
                onTap: () => state.select(p.id),
              ),
            const _SectionHeader('Nearby'),
            if (nearby.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text('No new devices found. Open PopaYap on the other computer, on the same Wi-Fi.'),
              ),
            for (final n in nearby)
              ListTile(
                leading: Icon(_osIcon(n.os), size: 32),
                title: Text(n.name),
                subtitle: Text(n.host),
                trailing: FilledButton.tonal(
                  onPressed: () => runOutgoingPair(context, node, n),
                  child: const Text('Pair'),
                ),
              ),
          ]),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            Expanded(
              child: TextButton.icon(
                onPressed: state.scanning ? null : state.scan,
                icon: state.scanning
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.radar),
                label: const Text('Scan'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                onPressed: () => showAddByIpDialog(context, node),
                icon: const Icon(Icons.add),
                label: const Text('Add by IP'),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(text.toUpperCase(),
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary, letterSpacing: 1.2)),
      );
}

class _ChatView extends StatefulWidget {
  const _ChatView({super.key, required this.state, required this.peer});
  final AppState state;
  final PairedPeer peer;

  @override
  State<_ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<_ChatView> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _dragging = false;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    _text.clear();
    _focus.requestFocus();
    await widget.state.node.sendText(widget.peer.id, t);
  }

  Future<void> _attach() async {
    final files = await openFiles();
    if (!mounted || files.isEmpty) return;
    await widget.state.sendFiles(context, [for (final f in files) f.path]);
  }

  Future<void> _attachFolder() async {
    final dir = await getDirectoryPath();
    if (!mounted || dir == null) return;
    await widget.state.sendFiles(context, [dir]);
  }

  /// Ctrl+V / Cmd+V: copied files and images (for example screenshots) are
  /// sent. Text is pasted into the message field as usual.
  Future<void> _paste() async {
    try {
      final files = await Pasteboard.files();
      if (files.isNotEmpty) {
        if (mounted) await widget.state.sendFiles(context, files);
        return;
      }
      final image = await Pasteboard.image;
      if (image != null && image.isNotEmpty) {
        final path = await savePastedImage(image);
        if (mounted) await widget.state.sendFiles(context, [path]);
        return;
      }
    } catch (_) {}
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) return;
    final v = _text.value;
    final start = v.selection.isValid ? v.selection.start : v.text.length;
    final end = v.selection.isValid ? v.selection.end : v.text.length;
    _text.value = TextEditingValue(
      text: v.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.state.node;
    final msgs = node.messages(widget.peer.id).reversed.toList();
    // Batch of each pending incoming offer, for the Accept / Decline card.
    final batches = <String, List<ChatMessage>>{};
    for (final m in msgs.reversed) {
      if (m.offerId != null) batches.putIfAbsent(m.offerId!, () => []).add(m);
    }
    final online = node.isOnline(widget.peer.id);
    final scheme = Theme.of(context).colorScheme;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (d) {
        setState(() => _dragging = false);
        widget.state.sendFiles(context, [for (final f in d.files) f.path]);
      },
      child: Stack(children: [
        Column(children: [
          Material(
            elevation: 0,
            child: ListTile(
              leading: Icon(_osIcon(widget.peer.info.os), size: 32),
              title: Text(widget.peer.info.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(online ? 'Online' : 'Offline. Messages and files wait and go when it is online.'),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              reverse: true,
              padding: const EdgeInsets.all(16),
              itemCount: msgs.length,
              itemBuilder: (context, i) => _MessageBubble(
                state: widget.state,
                m: msgs[i],
                peerName: widget.peer.info.name,
                batch: msgs[i].offerId == null ? null : batches[msgs[i].offerId!],
              ),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconButton(tooltip: 'Send files', icon: const Icon(Icons.attach_file), onPressed: _attach),
              IconButton(tooltip: 'Send a folder', icon: const Icon(Icons.folder_outlined), onPressed: _attachFolder),
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.enter): _send,
                    const SingleActivator(LogicalKeyboardKey.keyV, control: true): _paste,
                    const SingleActivator(LogicalKeyboardKey.keyV, meta: true): _paste,
                  },
                  child: TextField(
                    controller: _text,
                    focusNode: _focus,
                    autofocus: true,
                    minLines: 1,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      hintText: 'Message. Paste or drop files to send them',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(tooltip: 'Send', icon: const Icon(Icons.send), onPressed: _send),
            ]),
          ),
        ]),
        if (_dragging)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                margin: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: scheme.primary, width: 2),
                ),
                child: Center(
                  child: Text('Drop files to send to ${widget.peer.info.name}',
                      style: Theme.of(context).textTheme.titleLarge),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

final _urlPattern = RegExp(r'(https?://[^\s<>"]+|www\.[^\s<>"]+)', caseSensitive: false);

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.state, required this.m, required this.peerName, this.batch});
  final AppState state;
  final ChatMessage m;
  final String peerName;
  final List<ChatMessage>? batch;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mine = m.outgoing;
    final bg = mine ? scheme.primaryContainer : scheme.surfaceContainerHighest;
    final time = TimeOfDay.fromDateTime(m.createdAt).format(context);
    final date = m.createdAt;
    final now = DateTime.now();
    final stamp = (date.year == now.year && date.month == now.month && date.day == now.day)
        ? time
        : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} $time';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (m.kind == MessageKind.text) _LinkText(m.text ?? '') else _FileBody(state: state, m: m, peerName: peerName, batch: batch),
            const SizedBox(height: 4),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text(stamp, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.outline)),
              if (mine && m.kind == MessageKind.text) ...[
                const SizedBox(width: 6),
                _textStatus(context),
              ],
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _textStatus(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (m.status) {
      case MessageStatus.sending:
        return const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5));
      case MessageStatus.waitingOnline:
        return Tooltip(
          message: 'Waiting for $peerName to come online',
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.schedule, size: 14, color: scheme.outline),
            const SizedBox(width: 4),
            Text('Waiting for $peerName', style: TextStyle(color: scheme.outline, fontSize: 12)),
          ]),
        );
      case MessageStatus.failed:
        return InkWell(
          onTap: () => state.node.retryText(m.id),
          child: Text('Not sent. Retry', style: TextStyle(color: scheme.error, fontSize: 12)),
        );
      default:
        return Icon(Icons.done, size: 14, color: scheme.outline);
    }
  }
}

class _LinkText extends StatelessWidget {
  const _LinkText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final match in _urlPattern.allMatches(text)) {
      if (match.start > last) spans.add(TextSpan(text: text.substring(last, match.start)));
      final url = match.group(0)!;
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: InkWell(
          onTap: () => launchUrl(Uri.parse(url.startsWith('http') ? url : 'https://$url')),
          child: Text(url,
              style: TextStyle(
                  color: Theme.of(context).colorScheme.primary, decoration: TextDecoration.underline)),
        ),
      ));
      last = match.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return SelectableText.rich(TextSpan(children: spans));
  }
}

const _imageExt = {'.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'};

class _FileBody extends StatelessWidget {
  const _FileBody({required this.state, required this.m, required this.peerName, this.batch});
  final AppState state;
  final ChatMessage m;
  final String peerName;
  final List<ChatMessage>? batch;

  bool get _firstOfBatch => batch == null || batch!.first.id == m.id;

  String get _ext {
    final n = (m.fileName ?? '').toLowerCase();
    final i = n.lastIndexOf('.');
    return i < 0 ? '' : n.substring(i);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = m.fileSize ?? 0;
    final path = m.filePath;
    final done = m.status == MessageStatus.done;
    final hasFile = path != null && (done || m.outgoing) && File(path).existsSync();
    final active = m.status == MessageStatus.transferring ||
        m.status == MessageStatus.waitingAccept ||
        m.status == MessageStatus.waitingOnline ||
        m.status == MessageStatus.queued;
    final pendingHere = !m.outgoing && m.status == MessageStatus.offerPending;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (hasFile && done && _imageExt.contains(_ext))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(File(path), height: 180, fit: BoxFit.cover, cacheHeight: 360,
                errorBuilder: (_, _, _) => const SizedBox.shrink()),
          ),
        ),
      Row(children: [
        Icon(_iconFor(_ext), size: 32),
        const SizedBox(width: 8),
        Flexible(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.fileName ?? 'file', style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
            Text(formatBytes(size), style: TextStyle(color: scheme.outline, fontSize: 12)),
          ]),
        ),
      ]),
      if (m.status == MessageStatus.transferring) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(value: size == 0 ? null : m.progressBytes / size),
        const SizedBox(height: 4),
        Text(_progressText(), style: const TextStyle(fontSize: 12)),
      ],
      if (_statusText() case final s?) ...[
        const SizedBox(height: 6),
        Text(s,
            style: TextStyle(
                fontSize: 12,
                color: (m.status == MessageStatus.failed || m.status == MessageStatus.noSpace)
                    ? scheme.error
                    : scheme.onSurfaceVariant)),
      ],
      const SizedBox(height: 4),
      Wrap(spacing: 4, children: [
        if (hasFile && (done || m.outgoing))
          TextButton(onPressed: () => _open(path), child: const Text('Open')),
        if (hasFile && (done || m.outgoing))
          TextButton(onPressed: () => _reveal(path), child: const Text('Show in folder')),
        if (active && m.offerId != null && _firstOfBatch)
          TextButton(
              onPressed: () => state.node.cancelOffer(m.offerId!),
              child: Text((batch?.length ?? 1) > 1 ? 'Cancel all ${batch!.length}' : 'Cancel')),
      ]),
      if (pendingHere && _firstOfBatch) _offerCard(context),
    ]);
  }

  Widget _offerCard(BuildContext context) {
    final files = batch ?? [m];
    final total = files.fold<int>(0, (a, x) => a + (x.fileSize ?? 0));
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            files.length == 1
                ? '$peerName wants to send this file (${formatBytes(total)}).'
                : '$peerName wants to send ${files.length} files (${formatBytes(total)} total), in this order.',
            style: const TextStyle(fontWeight: FontWeight.w600)),
        if (m.detail != null) ...[
          const SizedBox(height: 4),
          Text(m.detail!, style: TextStyle(color: scheme.error, fontSize: 12)),
        ],
        const SizedBox(height: 6),
        Row(children: [
          FilledButton(
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final err = await state.node.acceptOffer(m.offerId!);
              if (err != null) messenger.showSnackBar(SnackBar(content: Text(err)));
            },
            child: Text(files.length == 1 ? 'Accept' : 'Accept all'),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => state.node.declineOffer(m.offerId!),
            child: const Text('Decline'),
          ),
        ]),
      ]),
    );
  }

  String _progressText() {
    final size = m.fileSize ?? 0;
    final pct = size == 0 ? 100 : (m.progressBytes * 100 / size).floor();
    final speed = m.speedBytesPerSecond;
    var s = '$pct %  ${formatBytes(m.progressBytes)} of ${formatBytes(size)}';
    if (speed > 0) {
      final left = ((size - m.progressBytes) / speed).round();
      s += '  ${formatBytes(speed.round())}/s  ${_duration(left)} left';
    }
    if (m.detail != null) s += '\n${m.detail}';
    return s;
  }

  String? _statusText() => switch (m.status) {
        MessageStatus.waitingOnline => 'Waiting for $peerName to come online',
        MessageStatus.waitingAccept => 'Waiting for $peerName to accept',
        MessageStatus.offerPending => _firstOfBatch ? null : 'Waiting for your answer',
        MessageStatus.queued => 'Queued',
        MessageStatus.declined => m.detail ?? 'Declined.',
        MessageStatus.noSpace => m.detail ?? 'Not enough space on the other device.',
        MessageStatus.failed => m.detail ?? 'Failed.',
        MessageStatus.cancelled => m.detail ?? 'Cancelled.',
        MessageStatus.done => m.outgoing ? 'Sent' : 'Received',
        _ => null,
      };
}

String _duration(int seconds) {
  if (seconds < 60) return '${seconds}s';
  if (seconds < 3600) return '${seconds ~/ 60} min';
  return '${seconds ~/ 3600} h ${(seconds % 3600) ~/ 60} min';
}

IconData _iconFor(String ext) => switch (ext) {
      '.png' || '.jpg' || '.jpeg' || '.gif' || '.webp' || '.heic' || '.bmp' => Icons.image_outlined,
      '.mp4' || '.mov' || '.mkv' || '.avi' || '.webm' => Icons.movie_outlined,
      '.mp3' || '.wav' || '.m4a' || '.flac' => Icons.audio_file_outlined,
      '.pdf' => Icons.picture_as_pdf_outlined,
      '.zip' || '.rar' || '.7z' => Icons.folder_zip_outlined,
      _ => Icons.insert_drive_file_outlined,
    };

/// Opens a file with its default app. On Windows a file:// link fails
/// for some names (for example names with spaces), so ask Explorer.
Future<void> _open(String path) async {
  if (Platform.isWindows) {
    await Process.start('explorer.exe', [path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else {
    await Process.run('xdg-open', [path]);
  }
}

Future<void> _reveal(String path) async {
  if (Platform.isMacOS) {
    await Process.run('open', ['-R', path]);
  } else if (Platform.isWindows) {
    await Process.run('explorer.exe', ['/select,', path]);
  } else {
    await launchUrl(Uri.file(File(path).parent.path));
  }
}
