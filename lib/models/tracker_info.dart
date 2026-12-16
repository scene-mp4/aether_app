// lib/models/tracker_info.dart

class TrackerInfo {
  final String id;
  final String deviceName;
  final String location;
  final List<String> ownerIds;

  String get ownerId => ownerIds.isEmpty ? '' : ownerIds.first;

  const TrackerInfo({
    required this.id,
    required this.deviceName,
    required this.location,
    required this.ownerIds,
  });

  static List<String> ownerIdsFrom(Map<String, dynamic> data) {
    final assigned = data['owner_ids'];
    final ownerIds = assigned is List
        ? assigned
              .whereType<String>()
              .where((id) => id.isNotEmpty)
              .toSet()
              .toList()
        : <String>[];
    final legacyOwnerId = data['owner_id'];
    if (legacyOwnerId is String &&
        legacyOwnerId.isNotEmpty &&
        !ownerIds.contains(legacyOwnerId)) {
      ownerIds.insert(0, legacyOwnerId);
    }
    return ownerIds;
  }

  factory TrackerInfo.fromFirestore(String id, Map<String, dynamic> data) {
    return TrackerInfo(
      id: id,
      deviceName: data['device_name'] ?? 'Unnamed',
      location: data['location'] ?? '',
      ownerIds: ownerIdsFrom(data),
    );
  }
}
