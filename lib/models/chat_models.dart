import 'call_models.dart';
import 'device_models.dart';
import 'transfer_models.dart';

class GroupMember {
  const GroupMember({
    required this.ip,
    required this.name,
    required this.port,
  });

  final String ip;
  final String name;
  final int port;

  PeerDevice toPeerDevice() => PeerDevice(
        id: 'chat_$ip',
        name: name.isEmpty ? ip : name,
        ip: ip,
        port: port > 0 ? port : 45454,
        transport: 'lan',
        status: 'connected',
      );

  Map<String, dynamic> toMap() => {
        'ip': ip,
        'name': name,
        'port': port,
      };

  factory GroupMember.fromMap(Map<dynamic, dynamic> map) {
    return GroupMember(
      ip: (map['ip'] as String?)?.trim() ?? '',
      name: (map['name'] as String?)?.trim() ?? '',
      port: ((map['port'] as num?)?.toInt()) ?? 45454,
    );
  }
}

class GroupChat {
  const GroupChat({
    required this.id,
    required this.name,
    required this.members,
    required this.createdAtMs,
  });

  final String id;
  final String name;
  final List<GroupMember> members;
  final int createdAtMs;

  String get threadKey => 'group:$id';

  GroupChat copyWith({
    String? name,
    List<GroupMember>? members,
  }) {
    return GroupChat(
      id: id,
      name: name ?? this.name,
      members: members ?? this.members,
      createdAtMs: createdAtMs,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'members': members.map((m) => m.toMap()).toList(),
        'createdAtMs': createdAtMs,
      };

  factory GroupChat.fromMap(Map<dynamic, dynamic> map) {
    final rawMembers = (map['members'] as List<dynamic>?) ?? const [];
    return GroupChat(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Group Chat',
      members: rawMembers
          .whereType<Map<dynamic, dynamic>>()
          .map(GroupMember.fromMap)
          .where((m) => m.ip.isNotEmpty)
          .toList(),
      createdAtMs: ((map['createdAtMs'] as num?)?.toInt()) ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.peerIp,
    required this.peerName,
    required this.peerPort,
    required this.text,
    required this.direction,
    required this.timestampMs,
    this.status = 'sent',
    this.error,
    this.groupId,
    this.groupName,
    this.groupMembers = const [],
    this.messageType = 'text',
    this.callMeta,
  });

  final String id;
  final String peerIp;
  final String peerName;
  final int peerPort;
  final String text;
  final String direction; // 'sent' or 'received'
  final int timestampMs;
  final String status; // 'sending', 'sent', 'received', 'read', 'failed'
  final String? error;
  final String? groupId;
  final String? groupName;
  final List<GroupMember> groupMembers;
  final String messageType; // 'text' or 'call'
  final CallEventMeta? callMeta;

  bool get isSent => direction == 'sent';
  bool get isRead => status == 'read';
  bool get isReceived => status == 'received' || status == 'read';
  bool get isGroup => groupId != null && groupId!.isNotEmpty;
  bool get isCallEvent => messageType == 'call' && callMeta != null;

  ChatMessage copyWith({
    String? status,
    String? error,
  }) {
    return ChatMessage(
      id: id,
      peerIp: peerIp,
      peerName: peerName,
      peerPort: peerPort,
      text: text,
      direction: direction,
      timestampMs: timestampMs,
      status: status ?? this.status,
      error: error,
      groupId: groupId,
      groupName: groupName,
      groupMembers: groupMembers,
      messageType: messageType,
      callMeta: callMeta,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'peerIp': peerIp,
        'peerName': peerName,
        'peerPort': peerPort,
        'text': text,
        'direction': direction,
        'timestampMs': timestampMs,
        'status': status,
        'error': error,
        'groupId': groupId,
        'groupName': groupName,
        if (groupMembers.isNotEmpty)
          'groupMembers': groupMembers.map((m) => m.toMap()).toList(),
        'messageType': messageType,
        if (callMeta != null) 'callMeta': callMeta!.toMap(),
      };

  factory ChatMessage.fromMap(Map<dynamic, dynamic> map) {
    final rawMembers = map['groupMembers'] as List<dynamic>?;
    final members = rawMembers == null
        ? const <GroupMember>[]
        : rawMembers
            .whereType<Map<dynamic, dynamic>>()
            .map(GroupMember.fromMap)
            .where((m) => m.ip.isNotEmpty)
            .toList();
    final rawGroupId = (map['groupId'] as String?)?.trim();
    final rawGroupName = (map['groupName'] as String?)?.trim();
    final rawCallMeta = map['callMeta'] as Map<dynamic, dynamic>?;
    final callMeta =
        rawCallMeta != null ? CallEventMeta.fromMap(rawCallMeta) : null;
    final msgType = (map['messageType'] as String?)?.trim();
    return ChatMessage(
      id: (map['id'] as String?) ?? '',
      peerIp: (map['peerIp'] as String?) ?? '',
      peerName: (map['peerName'] as String?) ?? 'Device',
      peerPort: ((map['peerPort'] as num?)?.toInt()) ?? 45454,
      text: (map['text'] as String?) ?? '',
      direction: (map['direction'] as String?) ?? 'received',
      timestampMs: ((map['timestampMs'] as num?)?.toInt()) ??
          DateTime.now().millisecondsSinceEpoch,
      status: (map['status'] as String?) ?? 'received',
      error: map['error'] as String?,
      groupId: (rawGroupId != null && rawGroupId.isNotEmpty) ? rawGroupId : null,
      groupName:
          (rawGroupName != null && rawGroupName.isNotEmpty) ? rawGroupName : null,
      groupMembers: members,
      messageType: (msgType != null && msgType.isNotEmpty) ? msgType : 'text',
      callMeta: callMeta,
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

class CustomChatList {
  const CustomChatList({
    required this.id,
    required this.name,
    required this.memberKeys,
    this.colorValue = 0xFF0E7490,
  });

  final String id;
  final String name;
  final List<String> memberKeys;
  final int colorValue;

  bool containsKey(String key) => memberKeys.contains(key);

  CustomChatList copyWith({
    String? name,
    List<String>? memberKeys,
    int? colorValue,
  }) {
    return CustomChatList(
      id: id,
      name: name ?? this.name,
      memberKeys: memberKeys ?? this.memberKeys,
      colorValue: colorValue ?? this.colorValue,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'memberKeys': memberKeys,
        'colorValue': colorValue,
      };

  factory CustomChatList.fromMap(Map<dynamic, dynamic> map) {
    final rawKeys = (map['memberKeys'] as List<dynamic>?) ?? const [];
    return CustomChatList(
      id: (map['id'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'List',
      memberKeys: rawKeys
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList(),
      colorValue: ((map['colorValue'] as num?)?.toInt()) ?? 0xFF0E7490,
    );
  }
}
