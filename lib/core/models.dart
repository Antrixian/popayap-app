/// Data types shared by the core and the UI.
library;

class PeerInfo {
  PeerInfo({required this.id, required this.name, required this.os, required this.host, required this.port});

  final String id; // certificate fingerprint
  final String name;
  final String os;
  final String host;
  final int port;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'os': os, 'host': host, 'port': port};

  static PeerInfo fromJson(Map<String, Object?> j, {String? host}) => PeerInfo(
    id: j['id'] as String,
    name: (j['name'] as String?) ?? 'Unknown',
    os: (j['os'] as String?) ?? '',
    host: host ?? (j['host'] as String? ?? ''),
    port: (j['port'] as num).toInt(),
  );

  PeerInfo copyWith({String? name, String? host, int? port, String? os}) =>
      PeerInfo(id: id, name: name ?? this.name, os: os ?? this.os, host: host ?? this.host, port: port ?? this.port);
}

class PairedPeer {
  PairedPeer({required this.info, required this.certificatePem, required this.pairedAt});

  final PeerInfo info;
  final String certificatePem;
  final DateTime pairedAt;

  String get id => info.id;

  Map<String, Object?> toJson() => {
    'info': info.toJson(),
    'certPem': certificatePem,
    'pairedAt': pairedAt.millisecondsSinceEpoch,
  };

  static PairedPeer fromJson(Map<String, Object?> j) => PairedPeer(
    info: PeerInfo.fromJson((j['info'] as Map).cast<String, Object?>()),
    certificatePem: j['certPem'] as String,
    pairedAt: DateTime.fromMillisecondsSinceEpoch((j['pairedAt'] as num).toInt()),
  );
}

enum MessageKind { text, file }

enum MessageStatus {
  sending,
  queued, // accepted, waits for the files before it
  waitingOnline, // sender: waits for the peer to come online
  offerPending, // receiver: waits for this user to accept or decline
  sent, // delivered to the peer
  failed,
  waitingAccept,
  declined,
  noSpace,
  transferring,
  done,
  cancelled,
  received,
}

extension MessageStatusX on MessageStatus {
  /// No more changes happen to a message in this state.
  bool get isFinal => const {
    MessageStatus.sent,
    MessageStatus.failed,
    MessageStatus.declined,
    MessageStatus.noSpace,
    MessageStatus.done,
    MessageStatus.cancelled,
    MessageStatus.received,
  }.contains(this);
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.peerId,
    required this.outgoing,
    required this.kind,
    required this.createdAt,
    required this.status,
    this.text,
    this.fileName,
    this.fileSize,
    this.filePath,
    this.offerId,
    this.detail,
    this.myReaction,
    this.theirReaction,
    this.reactionPending = false,
    this.replyTo,
    this.seen = 0,
  });

  final String id;
  final String peerId;
  final bool outgoing;
  final MessageKind kind;
  final DateTime createdAt;
  MessageStatus status;
  final String? text;
  final String? fileName;
  final int? fileSize;
  String? filePath;
  final String? offerId;

  /// Extra status text, for example the free-space numbers.
  String? detail;

  /// One emoji reaction per person, or null.
  String? myReaction;
  String? theirReaction;

  /// My reaction (or its removal) is not yet delivered to the peer.
  bool reactionPending;

  /// The id of the message this text answers (a quote), or null.
  final String? replyTo;

  /// Outgoing: 1 = the peer has seen it. Incoming: 0 = unread,
  /// 1 = read here but not yet reported, 2 = reported to the peer.
  int seen;

  bool get seenByPeer => outgoing && seen == 1;

  /// Both sides know this message, so a reaction can be delivered.
  bool get canReact => switch (kind) {
    MessageKind.text => status == MessageStatus.sent || status == MessageStatus.received,
    MessageKind.file => status == MessageStatus.done,
  };

  /// Bytes done, only in memory during a transfer.
  int progressBytes = 0;
  double speedBytesPerSecond = 0;
}

/// One file in an offer, in the order the sender chose.
class OfferFile {
  OfferFile({required this.fileId, required this.name, required this.size});

  final String fileId;
  final String name;
  final int size;

  Map<String, Object?> toJson() => {'fileId': fileId, 'name': name, 'size': size};

  static OfferFile fromJson(Map<String, Object?> j) =>
      OfferFile(fileId: j['fileId'] as String, name: j['name'] as String, size: (j['size'] as num).toInt());
}

/// Live state of a running transfer, sent from the engine to the UI.
class LiveProgress {
  LiveProgress(this.status, this.bytes, this.speed, this.detail);
  final MessageStatus status;
  final int bytes;
  final double speed;
  final String? detail;

  List<Object?> toWire() => [status.index, bytes, speed, detail];
  static LiveProgress fromWire(List<Object?> w) =>
      LiveProgress(MessageStatus.values[w[0] as int], w[1] as int, (w[2] as num).toDouble(), w[3] as String?);
}

class IncomingOffer {
  IncomingOffer({required this.offerId, required this.from, required this.files, required this.freeBytes});

  final String offerId;
  final PairedPeer from;
  final List<OfferFile> files;
  final int freeBytes;

  int get totalBytes => files.fold(0, (a, f) => a + f.size);
}

class IncomingPairRequest {
  IncomingPairRequest({required this.peer, required this.code});
  final PeerInfo peer;
  final String code;
}

class InsufficientSpace implements Exception {
  InsufficientSpace(this.requiredBytes, this.freeBytes);
  final int requiredBytes;
  final int freeBytes;
  @override
  String toString() => 'InsufficientSpace(required: $requiredBytes, free: $freeBytes)';
}

String formatBytes(int b) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '$b B' : '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}
