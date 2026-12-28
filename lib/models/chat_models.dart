import 'call_models.dart';
import 'transfer_models.dart';

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.peerId,
    required this.peerIp,
    required this.peerName,
    required this.peerPort,
    required this.text,
    required this.direction,
    required this.timestampMs,
    this.status = 'sent',
    this.error,
    this.messageType = 'text',
    this.callMeta,
  });

  final String id;
  final String peerId;
  final String peerIp;
  final String peerName;
  final int peerPort;
  final String text;
  final String direction; // 'sent' or 'received'
  final int timestampMs;
  final String status; // 'sending', 'sent', 'received', 'read', 'failed'
  final String? error;
  final String messageType; // 'text' or 'call'
  final CallEventMeta? callMeta;

  bool get isSent => direction == 'sent';
  bool get isRead => status == 'read';
  bool get isReceived => status == 'received' || status == 'read';
  bool get isCallEvent => messageType == 'call' && callMeta != null;

  ChatMessage copyWith({
    String? status,
    String? error,
  }) {
    return ChatMessage(
      id: id,
      peerId: peerId,
      peerIp: peerIp,
      peerName: peerName,
      peerPort: peerPort,
      text: text,
      direction: direction,
      timestampMs: timestampMs,
      status: status ?? this.status,
      error: error,
      messageType: messageType,
      callMeta: callMeta,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'peerId': peerId,
        'peerIp': peerIp,
        'peerName': peerName,
        'peerPort': peerPort,
        'text': text,
        'direction': direction,
        'timestampMs': timestampMs,
        'status': status,
        'error': error,
        'messageType': messageType,
        if (callMeta != null) 'callMeta': callMeta!.toMap(),
      };

  factory ChatMessage.fromMap(Map<dynamic, dynamic> map) {
    final peerIp = (map['peerIp'] as String?) ?? '';
    final rawPeerId = (map['peerId'] as String?)?.trim() ?? '';
    final rawCallMeta = map['callMeta'] as Map<dynamic, dynamic>?;
    final msgType = (map['messageType'] as String?)?.trim();
    return ChatMessage(
      id: (map['id'] as String?) ?? '',
      peerId: rawPeerId.isNotEmpty ? rawPeerId : peerIp,
      peerIp: peerIp,
      peerName: (map['peerName'] as String?) ?? 'Device',
      peerPort: ((map['peerPort'] as num?)?.toInt()) ?? 45454,
      text: (map['text'] as String?) ?? '',
      direction: (map['direction'] as String?) ?? 'received',
      timestampMs: ((map['timestampMs'] as num?)?.toInt()) ??
          DateTime.now().millisecondsSinceEpoch,
      status: (map['status'] as String?) ?? 'received',
      error: map['error'] as String?,
      messageType: (msgType != null && msgType.isNotEmpty) ? msgType : 'text',
      callMeta: rawCallMeta != null ? CallEventMeta.fromMap(rawCallMeta) : null,
    );
  }
}

class ChatTimelineItem {
  ChatTimelineItem.message(ChatMessage this.message)
      : transfer = null,
        activeTransfer = null,
        timestampMs = message.timestampMs;

  ChatTimelineItem.transfer(TransferRecord this.transfer)
      : message = null,
        activeTransfer = null,
        timestampMs = transfer.timestampMs;

  const ChatTimelineItem.active(
    TransferProgress this.activeTransfer,
    this.timestampMs,
  )   : message = null,
        transfer = null;

  final ChatMessage? message;
  final TransferRecord? transfer;
  final TransferProgress? activeTransfer;
  final int timestampMs;
}
