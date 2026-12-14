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
import 'emoji.dart';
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
        body: Column(
          children: [
            UpdateBanner(state: state),
            if (state.node.stopped)
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.errorContainer,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Text(
                  'PopaYap stopped working in the background, so contacts show offline. '
                  'Quit PopaYap and open it again.',
                  style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
                ),
              ),
            Expanded(
              child: Row(
                children: [
                  SizedBox(width: 300, child: _Sidebar(state: state)),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: state.selectedPeer == null
                        ? const _EmptyChat()
                        : _ChatView(key: ValueKey(state.selectedPeerId), state: state, peer: state.selectedPeer!),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat();
  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.forum_outlined, size: 64, color: Theme.of(context).colorScheme.outline),
        const SizedBox(height: 12),
        const Text('Select a device to chat.'),
        const SizedBox(height: 4),
        Text(
          'New device? Pair it from the Nearby list.',
          style: TextStyle(color: Theme.of(context).colorScheme.outline),
        ),
      ],
    ),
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
      child: Column(
        children: [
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
            child: ListView(
              children: [
                const _SectionHeader('Contacts'),
                if (paired.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text('No paired devices yet.'),
                  ),
                for (final p in paired)
                  ListTile(
                    selected: p.id == state.selectedPeerId,
                    leading: Stack(
                      children: [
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
                      ],
                    ),
                    title: Text(p.info.name),
                    subtitle: Text(node.isOnline(p.id) ? 'Online' : 'Offline'),
                    trailing: (state.unread[p.id] ?? 0) > 0 ? Badge(label: Text('${state.unread[p.id]}')) : null,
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
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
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
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelMedium
          ?.copyWith(color: Theme.of(context).colorScheme.primary, letterSpacing: 1.2),
    ),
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
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  bool _dragging = false;
  bool _picker = false;
  bool _searching = false;
  ChatMessage? _replyTo;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final reply = _replyTo;
    _text.clear();
    setState(() => _replyTo = null);
    _focus.requestFocus();
    await widget.state.node.sendText(widget.peer.id, t, replyTo: reply?.id);
  }

  void _startReply(ChatMessage m) {
    setState(() => _replyTo = m);
    _focus.requestFocus();
  }

  void _openSearch() {
    setState(() => _searching = true);
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    setState(() {
      _searching = false;
      _search.clear();
    });
    _focus.requestFocus();
  }

  /// Escape closes the newest open thing: search, picker, then reply.
  void _escape() {
    if (_searching) return _closeSearch();
    if (_picker) return setState(() => _picker = false);
    if (_replyTo != null) setState(() => _replyTo = null);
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

  bool _matches(ChatMessage m, String q) =>
      (m.text ?? '').toLowerCase().contains(q) || (m.fileName ?? '').toLowerCase().contains(q);

  @override
  Widget build(BuildContext context) {
    final node = widget.state.node;
    final all = node.messages(widget.peer.id);
    final byId = {for (final m in all) m.id: m};
    // Batch of each pending incoming offer, for the Accept / Decline card.
    final batches = <String, List<ChatMessage>>{};
    for (final m in all) {
      if (m.offerId != null) batches.putIfAbsent(m.offerId!, () => []).add(m);
    }
    final q = _search.text.trim().toLowerCase();
    final shown = _searching && q.isNotEmpty ? all.where((m) => _matches(m, q)).toList() : all;
    // Newest first (the list is reversed), with a day line above each day.
    final items = <Object>[];
    for (var i = shown.length - 1; i >= 0; i--) {
      items.add(shown[i]);
      if (i == 0 || !_sameDay(shown[i - 1].createdAt, shown[i].createdAt)) items.add(shown[i].createdAt);
    }
    final online = node.isOnline(widget.peer.id);
    final scheme = Theme.of(context).colorScheme;
    final name = widget.peer.info.name;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openSearch,
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
      },
      child: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (d) {
          setState(() => _dragging = false);
          widget.state.sendFiles(context, [for (final f in d.files) f.path]);
        },
        child: Stack(
          children: [
            Column(
              children: [
                Material(
                  elevation: 0,
                  child: ListTile(
                    leading: Icon(_osIcon(widget.peer.info.os), size: 32),
                    title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(online ? 'Online' : 'Offline. Messages and files wait and go when it is online.'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: online ? 'Call' : 'Calls work when $name is online',
                          icon: const Icon(Icons.call),
                          onPressed: online ? () => widget.state.calls.start(widget.peer.id, withVideo: false) : null,
                        ),
                        IconButton(
                          tooltip: online ? 'Video call' : 'Calls work when $name is online',
                          icon: const Icon(Icons.videocam),
                          onPressed: online ? () => widget.state.calls.start(widget.peer.id, withVideo: true) : null,
                        ),
                        IconButton(
                          tooltip: 'Search this chat (${Platform.isMacOS ? 'Cmd' : 'Ctrl'}+F)',
                          icon: const Icon(Icons.search),
                          onPressed: _searching ? _closeSearch : _openSearch,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_searching)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search messages and file names',
                        helperText: q.isEmpty ? null : '${shown.length} found',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: 'Close search (Esc)',
                          icon: const Icon(Icons.close),
                          onPressed: _closeSearch,
                        ),
                      ),
                    ),
                  ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length,
                    itemBuilder: (context, i) {
                      final it = items[i];
                      if (it is DateTime) return _DayLine(it);
                      final m = it as ChatMessage;
                      return _MessageBubble(
                        key: ValueKey(m.id),
                        state: widget.state,
                        m: m,
                        peerName: name,
                        batch: m.offerId == null ? null : batches[m.offerId!],
                        quoted: m.replyTo == null ? null : byId[m.replyTo!],
                        highlight: _searching ? q : '',
                        onReply: _startReply,
                      );
                    },
                  ),
                ),
                const Divider(height: 1),
                if (_replyTo != null)
                  _ReplyBar(m: _replyTo!, peerName: name, onClose: () => setState(() => _replyTo = null)),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(tooltip: 'Send files', icon: const Icon(Icons.attach_file), onPressed: _attach),
                      IconButton(
                        tooltip: 'Send a folder',
                        icon: const Icon(Icons.folder_outlined),
                        onPressed: _attachFolder,
                      ),
                      IconButton(
                        tooltip: 'Emojis',
                        isSelected: _picker,
                        icon: const Icon(Icons.emoji_emotions_outlined),
                        selectedIcon: const Icon(Icons.emoji_emotions),
                        onPressed: () {
                          setState(() => _picker = !_picker);
                          _focus.requestFocus();
                        },
                      ),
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
                            decoration: InputDecoration(
                              hintText: _replyTo != null ? 'Reply' : 'Message. Paste or drop files to send them',
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(tooltip: 'Send', icon: const Icon(Icons.send), onPressed: _send),
                    ],
                  ),
                ),
                if (_picker) ThemedEmojiPicker(controller: _text, onSelected: (_) => _focus.requestFocus()),
              ],
            ),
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
                      child: Text('Drop files to send to $name', style: Theme.of(context).textTheme.titleLarge),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today", "Yesterday", "Mon 30 Nov", or "Mon 30 Nov 2025" for other years.
String dayLabel(DateTime d, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inHours / 24;
  if (diff.round() == 0) return 'Today';
  if (diff.round() == 1) return 'Yesterday';
  final s = '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
  return d.year == now.year ? s : '$s ${d.year}';
}

class _DayLine extends StatelessWidget {
  const _DayLine(this.day);
  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(child: Divider(color: scheme.outlineVariant)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              dayLabel(day, DateTime.now()),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.outline),
            ),
          ),
          Expanded(child: Divider(color: scheme.outlineVariant)),
        ],
      ),
    );
  }
}

/// One line that stands for a message: its text, or the file name.
String _snippet(ChatMessage m) {
  final t = m.kind == MessageKind.text ? (m.text ?? '') : '📎 ${m.fileName ?? 'File'}';
  final line = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length > 120 ? '${line.substring(0, 120)}…' : line;
}

/// Above the message field while answering a message.
class _ReplyBar extends StatelessWidget {
  const _ReplyBar({required this.m, required this.peerName, required this.onClose});
  final ChatMessage m;
  final String peerName;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Row(
        children: [
          Icon(Icons.reply, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Reply to ${m.outgoing ? 'yourself' : peerName}',
                  style: TextStyle(color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Text(_snippet(m), maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          IconButton(tooltip: 'Cancel reply (Esc)', icon: const Icon(Icons.close, size: 18), onPressed: onClose),
        ],
      ),
    );
  }
}

/// The quoted message at the top of a reply.
class _Quote extends StatelessWidget {
  const _Quote({required this.m, required this.peerName});
  final ChatMessage? m;
  final String peerName;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = m;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            q == null ? 'Reply' : (q.outgoing ? 'You' : peerName),
            style: TextStyle(color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w600),
          ),
          Text(
            q == null ? 'Message not on this computer' : _snippet(q),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

final _urlPattern = RegExp(r'(https?://[^\s<>"]+|www\.[^\s<>"]+)', caseSensitive: false);

class _MessageBubble extends StatefulWidget {
  const _MessageBubble({
    super.key,
    required this.state,
    required this.m,
    required this.peerName,
    required this.onReply,
    this.batch,
    this.quoted,
    this.highlight = '',
  });
  final AppState state;
  final ChatMessage m;
  final String peerName;
  final List<ChatMessage>? batch;
  final ChatMessage? quoted;
  final String highlight;
  final void Function(ChatMessage m) onReply;

  @override
  State<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<_MessageBubble> {
  bool _hover = false;

  ChatMessage get m => widget.m;

  void _react(String emoji) {
    // Choosing the same emoji again removes it.
    widget.state.node.react(m.id, m.myReaction == emoji ? null : emoji);
  }

  Future<void> _more() async {
    final e = await pickEmoji(context);
    if (e != null) _react(e);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mine = m.outgoing;
    final big = m.kind == MessageKind.text && m.replyTo == null && isBigEmoji(m.text ?? '');
    final bg = big ? Colors.transparent : (mine ? scheme.primaryContainer : scheme.surfaceContainerHighest);
    final time = TimeOfDay.fromDateTime(m.createdAt).format(context);
    // Search results can come from any day, so they show the date too.
    final stamp = widget.highlight.isEmpty ? time : '${dayLabel(m.createdAt, DateTime.now())} $time';
    final bubble = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: Container(
        margin: const EdgeInsets.only(top: 4),
        padding: big ? const EdgeInsets.symmetric(horizontal: 4) : const EdgeInsets.all(12),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
        child: Column(
          crossAxisAlignment: mine && big ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (m.replyTo != null) _Quote(m: widget.quoted, peerName: widget.peerName),
            if (big)
              SelectableText(m.text!.trim(), style: emojiStyle(44))
            else if (m.kind == MessageKind.text)
              _LinkText(m.text ?? '', highlight: widget.highlight)
            else
              _FileBody(state: widget.state, m: m, peerName: widget.peerName, batch: widget.batch),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(stamp, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.outline)),
                if (mine && m.kind == MessageKind.text) ...[const SizedBox(width: 6), _textStatus(context)],
              ],
            ),
          ],
        ),
      ),
    );
    final tools = AnimatedOpacity(
      opacity: _hover ? 1 : 0,
      duration: const Duration(milliseconds: 120),
      child: IgnorePointer(
        ignoring: !_hover,
        child: _HoverBar(m: m, onReact: _react, onMore: _more, onReply: () => widget.onReply(m)),
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: mine
                  ? [tools, const SizedBox(width: 6), Flexible(child: bubble)]
                  : [Flexible(child: bubble), const SizedBox(width: 6), tools],
            ),
            if (m.myReaction != null || m.theirReaction != null)
              _Reactions(m: m, peerName: widget.peerName, onTapMine: () => widget.state.node.react(m.id, null)),
          ],
        ),
      ),
    );
  }

  Widget _textStatus(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final peerName = widget.peerName;
    switch (m.status) {
      case MessageStatus.sending:
        return const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5));
      case MessageStatus.waitingOnline:
        return Tooltip(
          message: 'Waiting for $peerName to come online',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.schedule, size: 14, color: scheme.outline),
              const SizedBox(width: 4),
              Text('Waiting for $peerName', style: TextStyle(color: scheme.outline, fontSize: 12)),
            ],
          ),
        );
      case MessageStatus.failed:
        return InkWell(
          onTap: () => widget.state.node.retryText(m.id),
          child: Text('Not sent. Retry', style: TextStyle(color: scheme.error, fontSize: 12)),
        );
      default:
        return m.seenByPeer
            ? Tooltip(
                message: 'Seen by $peerName',
                child: Icon(Icons.done_all, size: 15, color: scheme.primary),
              )
            : Tooltip(
                message: 'Delivered',
                child: Icon(Icons.done, size: 14, color: scheme.outline),
              );
    }
  }
}

/// Quick reactions, more emojis and Reply. Shows while the mouse is over
/// a message.
class _HoverBar extends StatelessWidget {
  const _HoverBar({required this.m, required this.onReact, required this.onMore, required this.onReply});
  final ChatMessage m;
  final void Function(String emoji) onReact;
  final VoidCallback onMore;
  final VoidCallback onReply;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canReact = m.canReact;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 1,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canReact)
              for (final e in quickReactions)
                InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => onReact(e),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: m.myReaction == e
                        ? BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(14))
                        : null,
                    child: Text(e, style: emojiStyle(18)),
                  ),
                ),
            if (canReact)
              IconButton(
                tooltip: 'More emojis',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const Icon(Icons.add_reaction_outlined),
                onPressed: onMore,
              ),
            if (m.kind == MessageKind.text || m.status == MessageStatus.done)
              IconButton(
                tooltip: 'Reply',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const Icon(Icons.reply),
                onPressed: onReply,
              ),
          ],
        ),
      ),
    );
  }
}

/// The reactions under a message. A click on your own removes it.
class _Reactions extends StatelessWidget {
  const _Reactions({required this.m, required this.peerName, required this.onTapMine});
  final ChatMessage m;
  final String peerName;
  final VoidCallback onTapMine;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String emoji, String who, {int count = 1, VoidCallback? onTap, bool mine = false}) => Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Tooltip(
        message: onTap == null ? who : '$who. Click to remove',
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: mine ? scheme.primaryContainer : scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: mine ? scheme.primary : scheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(emoji, style: emojiStyle(15)),
                if (count > 1) Text(' $count', style: const TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
      ),
    );
    final mine = m.myReaction, theirs = m.theirReaction;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (mine != null && mine == theirs)
            chip(mine, 'You and $peerName', count: 2, onTap: onTapMine, mine: true)
          else ...[
            if (theirs != null) chip(theirs, peerName),
            if (mine != null)
              chip(mine, m.reactionPending ? 'You (not delivered yet)' : 'You', onTap: onTapMine, mine: true),
          ],
        ],
      ),
    );
  }
}

class _LinkText extends StatelessWidget {
  const _LinkText(this.text, {this.highlight = ''});
  final String text;

  /// Search words to mark (lower case), or empty.
  final String highlight;

  /// Splits [s] into spans, with the search words marked.
  List<TextSpan> _marked(String s, Color mark) {
    final lower = s.toLowerCase();
    // Some letters change length in lower case; then positions differ.
    if (highlight.isEmpty || lower.length != s.length) return [TextSpan(text: s)];
    final out = <TextSpan>[];
    var i = 0;
    while (true) {
      final j = lower.indexOf(highlight, i);
      if (j < 0) break;
      if (j > i) out.add(TextSpan(text: s.substring(i, j)));
      out.add(
        TextSpan(
          text: s.substring(j, j + highlight.length),
          style: TextStyle(backgroundColor: mark),
        ),
      );
      i = j + highlight.length;
    }
    if (i < s.length) out.add(TextSpan(text: s.substring(i)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final mark = Theme.of(context).colorScheme.tertiaryContainer;
    final spans = <InlineSpan>[];
    var last = 0;
    for (final match in _urlPattern.allMatches(text)) {
      if (match.start > last) spans.addAll(_marked(text.substring(last, match.start), mark));
      final url = match.group(0)!;
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: InkWell(
            onTap: () => launchUrl(Uri.parse(url.startsWith('http') ? url : 'https://$url')),
            child: Text(
              url,
              style: TextStyle(color: Theme.of(context).colorScheme.primary, decoration: TextDecoration.underline),
            ),
          ),
        ),
      );
      last = match.end;
    }
    if (last < text.length) spans.addAll(_marked(text.substring(last), mark));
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
    final active =
        m.status == MessageStatus.transferring ||
        m.status == MessageStatus.waitingAccept ||
        m.status == MessageStatus.waitingOnline ||
        m.status == MessageStatus.queued;
    final pendingHere = !m.outgoing && m.status == MessageStatus.offerPending;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasFile && done && _imageExt.contains(_ext))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                File(path),
                height: 180,
                fit: BoxFit.cover,
                cacheHeight: 360,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          ),
        Row(
          children: [
            Icon(_iconFor(_ext), size: 32),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    m.fileName ?? 'file',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(formatBytes(size), style: TextStyle(color: scheme.outline, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
        if (m.status == MessageStatus.transferring) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: size == 0 ? null : m.progressBytes / size),
          const SizedBox(height: 4),
          Text(_progressText(), style: const TextStyle(fontSize: 12)),
        ],
        if (_statusText() case final s?) ...[
          const SizedBox(height: 6),
          Text(
            s,
            style: TextStyle(
              fontSize: 12,
              color: (m.status == MessageStatus.failed || m.status == MessageStatus.noSpace)
                  ? scheme.error
                  : scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          children: [
            if (hasFile && (done || m.outgoing)) TextButton(onPressed: () => _open(path), child: const Text('Open')),
            if (hasFile && (done || m.outgoing))
              TextButton(onPressed: () => _reveal(path), child: const Text('Show in folder')),
            if (active && m.offerId != null && _firstOfBatch)
              TextButton(
                onPressed: () => state.node.cancelOffer(m.offerId!),
                child: Text((batch?.length ?? 1) > 1 ? 'Cancel all ${batch!.length}' : 'Cancel'),
              ),
          ],
        ),
        if (pendingHere && _firstOfBatch) _offerCard(context),
      ],
    );
  }

  Widget _offerCard(BuildContext context) {
    final files = batch ?? [m];
    final total = files.fold<int>(0, (a, x) => a + (x.fileSize ?? 0));
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(10)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            files.length == 1
                ? '$peerName wants to send this file (${formatBytes(total)}).'
                : '$peerName wants to send ${files.length} files (${formatBytes(total)} total), in this order.',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (m.detail != null) ...[
            const SizedBox(height: 4),
            Text(m.detail!, style: TextStyle(color: scheme.error, fontSize: 12)),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              FilledButton(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final err = await state.node.acceptOffer(m.offerId!);
                  if (err != null) messenger.showSnackBar(SnackBar(content: Text(err)));
                },
                child: Text(files.length == 1 ? 'Accept' : 'Accept all'),
              ),
              const SizedBox(width: 8),
              TextButton(onPressed: () => state.node.declineOffer(m.offerId!), child: const Text('Decline')),
            ],
          ),
        ],
      ),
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
