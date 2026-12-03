import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

/// Local storage: settings, paired devices and chat history.
class Store {
  Store._(this._db);

  final Database _db;

  /// Opens the database at [path]. With [keyHex] (the data key from
  /// KeyVault) the file is encrypted (SQLite3 Multiple Ciphers); a plain
  /// file from 1.2 and older is encrypted in place first.
  static Store open(String path, {String? keyHex}) {
    if (keyHex != null && path != ':memory:') encryptIfPlain(path, keyHex);
    final db = sqlite3.open(path);
    if (keyHex != null) {
      db.execute("PRAGMA key = '$keyHex'");
      // Fails here, not later, when the key is wrong.
      db.select('SELECT count(*) FROM sqlite_master');
    }
    db.execute('PRAGMA journal_mode=WAL');
    db.execute('PRAGMA busy_timeout=5000');
    db.execute('''
      CREATE TABLE IF NOT EXISTS settings (
        key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS peers (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, os TEXT NOT NULL,
        host TEXT NOT NULL, port INTEGER NOT NULL,
        cert_pem TEXT NOT NULL, paired_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY, peer_id TEXT NOT NULL, outgoing INTEGER NOT NULL,
        kind TEXT NOT NULL, created_at INTEGER NOT NULL, status TEXT NOT NULL,
        text TEXT, file_name TEXT, file_size INTEGER, file_path TEXT,
        offer_id TEXT, detail TEXT);
      CREATE INDEX IF NOT EXISTS messages_peer ON messages(peer_id, created_at);
    ''');
    _migrate(db);
    return Store._(db);
  }

  /// Schema version of the database file. Each new version adds one
  /// migration step, so an update keeps the old chat history.
  static const schemaVersion = 2;

  static void _migrate(Database db) {
    var v = db.select('PRAGMA user_version').first.values.first as int;
    if (v > schemaVersion) {
      // Made by a newer PopaYap. Use it as is; do not downgrade.
      return;
    }
    // Version 0 is a file from before versioning. Its tables equal version 1.
    if (v < 1) v = 1;
    if (v < 2) {
      // 1.2: emoji reactions.
      db.execute('ALTER TABLE messages ADD COLUMN my_reaction TEXT');
      db.execute('ALTER TABLE messages ADD COLUMN their_reaction TEXT');
      db.execute('ALTER TABLE messages ADD COLUMN reaction_pending INTEGER NOT NULL DEFAULT 0');
      // Replies (quotes) and "seen" ticks. Old incoming messages count as
      // read and reported, so they are not sent as "seen" all at once.
      db.execute('ALTER TABLE messages ADD COLUMN reply_to TEXT');
      db.execute('ALTER TABLE messages ADD COLUMN seen INTEGER NOT NULL DEFAULT 0');
      db.execute('UPDATE messages SET seen = 2 WHERE outgoing = 0');
      v = 2;
    }
    // Future steps go here, for example:
    // if (v < 3) { db.execute('ALTER TABLE messages ADD COLUMN x TEXT'); v = 3; }
    db.execute('PRAGMA user_version = $v');
  }

  /// True when [path] is a plain (not encrypted) SQLite file.
  static bool isPlain(String path) {
    final f = File(path);
    if (!f.existsSync() || f.lengthSync() < 16) return false;
    final raf = f.openSync();
    try {
      return String.fromCharCodes(raf.readSync(15)) == 'SQLite format 3';
    } finally {
      raf.closeSync();
    }
  }

  /// Encrypts a plain database file in place with [keyHex], then checks
  /// that it opens with the key and holds the same number of messages.
  static void encryptIfPlain(String path, String keyHex) {
    if (!isPlain(path)) return;
    int count(Database db) {
      final t = db.select("SELECT count(*) FROM sqlite_master WHERE name = 'messages'").first.values.first as int;
      return t == 0 ? -1 : db.select('SELECT count(*) FROM messages').first.values.first as int;
    }

    final db = sqlite3.open(path);
    final int before;
    try {
      // Rekey needs a rollback journal; this also folds the WAL into the file.
      db.execute('PRAGMA journal_mode=DELETE');
      before = count(db);
      db.execute("PRAGMA rekey = '$keyHex'");
    } finally {
      db.close();
    }
    if (isPlain(path)) throw StateError('The chat database was not encrypted');
    final check = sqlite3.open(path);
    try {
      check.execute("PRAGMA key = '$keyHex'");
      if (count(check) != before) throw StateError('Chat database check failed after encryption');
    } finally {
      check.close();
    }
  }

  void close() => _db.close();

  // Settings

  String? getSetting(String key) {
    final r = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return r.isEmpty ? null : r.first['value'] as String;
  }

  void setSetting(String key, String value) => _db.execute(
    'INSERT INTO settings(key, value) VALUES(?, ?) '
    'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, value],
  );

  // Peers

  List<PairedPeer> peers() => _db.select('SELECT * FROM peers ORDER BY name').map(_peerFromRow).toList();

  PairedPeer? peer(String id) {
    final r = _db.select('SELECT * FROM peers WHERE id = ?', [id]);
    return r.isEmpty ? null : _peerFromRow(r.first);
  }

  void savePeer(PairedPeer p) => _db.execute(
    'INSERT INTO peers(id, name, os, host, port, cert_pem, paired_at) '
    'VALUES(?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
    'name = excluded.name, os = excluded.os, host = excluded.host, '
    'port = excluded.port, cert_pem = excluded.cert_pem',
    [p.id, p.info.name, p.info.os, p.info.host, p.info.port, p.certificatePem, p.pairedAt.millisecondsSinceEpoch],
  );

  void updatePeerAddress(String id, String name, String host, int port) =>
      _db.execute('UPDATE peers SET name = ?, host = ?, port = ? WHERE id = ?', [name, host, port, id]);

  void deletePeer(String id, {bool deleteHistory = false}) {
    _db.execute('DELETE FROM peers WHERE id = ?', [id]);
    if (deleteHistory) {
      _db.execute('DELETE FROM messages WHERE peer_id = ?', [id]);
    }
  }

  PairedPeer _peerFromRow(Row r) => PairedPeer(
    info: PeerInfo(
      id: r['id'] as String,
      name: r['name'] as String,
      os: r['os'] as String,
      host: r['host'] as String,
      port: r['port'] as int,
    ),
    certificatePem: r['cert_pem'] as String,
    pairedAt: DateTime.fromMillisecondsSinceEpoch(r['paired_at'] as int),
  );

  // Messages

  void saveMessage(ChatMessage m) => _db.execute(
    'INSERT INTO messages(id, peer_id, outgoing, kind, created_at, status, '
    'text, file_name, file_size, file_path, offer_id, detail, reply_to) '
    'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
    'status = excluded.status, file_path = excluded.file_path, '
    'detail = excluded.detail',
    [
      m.id,
      m.peerId,
      m.outgoing ? 1 : 0,
      m.kind.name,
      m.createdAt.millisecondsSinceEpoch,
      m.status.name,
      m.text,
      m.fileName,
      m.fileSize,
      m.filePath,
      m.offerId,
      m.detail,
      m.replyTo,
    ],
  );

  bool hasMessage(String id) => _db.select('SELECT 1 FROM messages WHERE id = ?', [id]).isNotEmpty;

  List<ChatMessage> messages(String peerId) => _db
      .select('SELECT * FROM messages WHERE peer_id = ? ORDER BY created_at, rowid', [peerId])
      .map(_messageFromRow)
      .toList();

  /// After a restart: running work goes back into the queue.
  void recoverAfterRestart() {
    _db.execute(
      "UPDATE messages SET status = 'waitingOnline' "
      "WHERE outgoing = 1 AND status = 'sending'",
    );
    _db.execute(
      "UPDATE messages SET status = 'queued', detail = NULL "
      "WHERE status = 'transferring'",
    );
  }

  ChatMessage? message(String id) {
    final r = _db.select('SELECT * FROM messages WHERE id = ?', [id]);
    return r.isEmpty ? null : _messageFromRow(r.first);
  }

  List<ChatMessage> messagesByOffer(String offerId) => _db
      .select('SELECT * FROM messages WHERE offer_id = ? ORDER BY created_at, rowid', [offerId])
      .map(_messageFromRow)
      .toList();

  List<ChatMessage> outgoingTexts(String peerId, MessageStatus status) => _db
      .select(
        "SELECT * FROM messages WHERE peer_id = ? AND outgoing = 1 AND kind = 'text' "
        'AND status = ? ORDER BY created_at, rowid',
        [peerId, status.name],
      )
      .map(_messageFromRow)
      .toList();

  /// Outgoing file batches in the given states, oldest first. Each batch
  /// is in the order the user chose the files.
  List<List<ChatMessage>> outgoingOffers(String peerId, List<MessageStatus> states) {
    final rows = _db.select(
      "SELECT * FROM messages WHERE peer_id = ? AND outgoing = 1 AND kind = 'file' "
      'AND offer_id IN (SELECT offer_id FROM messages WHERE peer_id = ? AND outgoing = 1 '
      "AND kind = 'file' AND status IN (${List.filled(states.length, '?').join(',')})) "
      'ORDER BY created_at, rowid',
      [peerId, peerId, ...states.map((x) => x.name)],
    );
    final byOffer = <String, List<ChatMessage>>{};
    for (final r in rows) {
      final m = _messageFromRow(r);
      byOffer.putIfAbsent(m.offerId!, () => []).add(m);
    }
    return byOffer.values.toList();
  }

  /// Sets my reaction (null removes it) and marks it for delivery.
  void setMyReaction(String id, String? emoji) =>
      _db.execute('UPDATE messages SET my_reaction = ?, reaction_pending = 1 WHERE id = ?', [emoji, id]);

  /// Sets the peer's reaction. Returns false when the peer has no such message.
  bool setTheirReaction(String id, String peerId, String? emoji) {
    _db.execute('UPDATE messages SET their_reaction = ? WHERE id = ? AND peer_id = ?', [emoji, id, peerId]);
    return _db.updatedRows > 0;
  }

  /// My reactions that the peer does not have yet, oldest message first.
  List<(String id, String? emoji)> pendingReactions(String peerId) => [
    for (final r in _db.select(
      'SELECT id, my_reaction FROM messages WHERE peer_id = ? AND reaction_pending = 1 '
      'ORDER BY created_at, rowid',
      [peerId],
    ))
      (r['id'] as String, r['my_reaction'] as String?),
  ];

  /// Marks a reaction as delivered, unless the user changed it meanwhile.
  void reactionDelivered(String id, String? emoji) =>
      _db.execute('UPDATE messages SET reaction_pending = 0 WHERE id = ? AND my_reaction IS ?', [id, emoji]);

  /// Marks all incoming messages from [peerId] as read here. Returns how
  /// many were unread.
  int markIncomingRead(String peerId) {
    _db.execute('UPDATE messages SET seen = 1 WHERE peer_id = ? AND outgoing = 0 AND seen = 0', [peerId]);
    return _db.updatedRows;
  }

  /// Read messages that the peer does not know are read yet.
  List<String> unreportedReads(String peerId) => [
    for (final r in _db.select('SELECT id FROM messages WHERE peer_id = ? AND outgoing = 0 AND seen = 1 LIMIT 500', [
      peerId,
    ]))
      r['id'] as String,
  ];

  void readsReported(List<String> ids) {
    if (ids.isEmpty) return;
    _db.execute('UPDATE messages SET seen = 2 WHERE id IN (${List.filled(ids.length, '?').join(',')})', ids);
  }

  /// The peer has seen these of my messages. Returns how many changed.
  int markSeenByPeer(String peerId, List<String> ids) {
    if (ids.isEmpty) return 0;
    _db.execute(
      'UPDATE messages SET seen = 1 WHERE peer_id = ? AND outgoing = 1 AND seen = 0 '
      'AND id IN (${List.filled(ids.length, '?').join(',')})',
      [peerId, ...ids],
    );
    return _db.updatedRows;
  }

  /// Peers that have queued texts, files or reactions.
  List<String> peersWithQueuedWork() => _db
      .select(
        'SELECT DISTINCT peer_id FROM messages WHERE (outgoing = 1 AND status IN '
        "('waitingOnline', 'waitingAccept', 'queued', 'transferring')) OR reaction_pending = 1 "
        'OR (outgoing = 0 AND seen = 1)',
      )
      .map((r) => r['peer_id'] as String)
      .toList();

  ChatMessage _messageFromRow(Row r) => ChatMessage(
    id: r['id'] as String,
    peerId: r['peer_id'] as String,
    outgoing: (r['outgoing'] as int) == 1,
    kind: MessageKind.values.byName(r['kind'] as String),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
    status: MessageStatus.values.byName(r['status'] as String),
    text: r['text'] as String?,
    fileName: r['file_name'] as String?,
    fileSize: r['file_size'] as int?,
    filePath: r['file_path'] as String?,
    offerId: r['offer_id'] as String?,
    detail: r['detail'] as String?,
    myReaction: r['my_reaction'] as String?,
    theirReaction: r['their_reaction'] as String?,
    reactionPending: (r['reaction_pending'] as int? ?? 0) == 1,
    replyTo: r['reply_to'] as String?,
    seen: r['seen'] as int? ?? 0,
  );
}
