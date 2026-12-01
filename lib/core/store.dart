import 'package:sqlite3/sqlite3.dart';

import 'models.dart';

/// Local storage: settings, paired devices and chat history.
class Store {
  Store._(this._db);

  final Database _db;

  static Store open(String path) {
    final db = sqlite3.open(path);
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
  static const schemaVersion = 1;

  static void _migrate(Database db) {
    var v = db.select('PRAGMA user_version').first.values.first as int;
    if (v > schemaVersion) {
      // Made by a newer PopaYap. Use it as is; do not downgrade.
      return;
    }
    // Version 0 is a file from before versioning. Its tables equal version 1.
    if (v < 1) v = 1;
    // Future steps go here, for example:
    // if (v < 2) { db.execute('ALTER TABLE messages ADD COLUMN x TEXT'); v = 2; }
    db.execute('PRAGMA user_version = $v');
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
      [key, value]);

  // Peers

  List<PairedPeer> peers() => _db
      .select('SELECT * FROM peers ORDER BY name')
      .map(_peerFromRow)
      .toList();

  PairedPeer? peer(String id) {
    final r = _db.select('SELECT * FROM peers WHERE id = ?', [id]);
    return r.isEmpty ? null : _peerFromRow(r.first);
  }

  void savePeer(PairedPeer p) => _db.execute(
      'INSERT INTO peers(id, name, os, host, port, cert_pem, paired_at) '
      'VALUES(?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
      'name = excluded.name, os = excluded.os, host = excluded.host, '
      'port = excluded.port, cert_pem = excluded.cert_pem',
      [
        p.id,
        p.info.name,
        p.info.os,
        p.info.host,
        p.info.port,
        p.certificatePem,
        p.pairedAt.millisecondsSinceEpoch
      ]);

  void updatePeerAddress(String id, String name, String host, int port) =>
      _db.execute('UPDATE peers SET name = ?, host = ?, port = ? WHERE id = ?',
          [name, host, port, id]);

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
      'text, file_name, file_size, file_path, offer_id, detail) '
      'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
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
      ]);

  bool hasMessage(String id) =>
      _db.select('SELECT 1 FROM messages WHERE id = ?', [id]).isNotEmpty;

  List<ChatMessage> messages(String peerId) => _db
      .select('SELECT * FROM messages WHERE peer_id = ? ORDER BY created_at, rowid',
          [peerId])
      .map(_messageFromRow)
      .toList();

  /// After a restart: running work goes back into the queue.
  void recoverAfterRestart() {
    _db.execute("UPDATE messages SET status = 'waitingOnline' "
        "WHERE outgoing = 1 AND status = 'sending'");
    _db.execute("UPDATE messages SET status = 'queued', detail = NULL "
        "WHERE status = 'transferring'");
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
          [peerId, status.name])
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
        [peerId, peerId, ...states.map((x) => x.name)]);
    final byOffer = <String, List<ChatMessage>>{};
    for (final r in rows) {
      final m = _messageFromRow(r);
      byOffer.putIfAbsent(m.offerId!, () => []).add(m);
    }
    return byOffer.values.toList();
  }

  /// Peers that have queued texts or files.
  List<String> peersWithQueuedWork() => _db
      .select('SELECT DISTINCT peer_id FROM messages WHERE outgoing = 1 AND status IN '
          "('waitingOnline', 'waitingAccept', 'queued', 'transferring')")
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
      );
}
