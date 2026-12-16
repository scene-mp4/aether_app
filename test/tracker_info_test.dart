import 'package:flutter_test/flutter_test.dart';
import 'package:pollutracker_app/models/tracker_info.dart';

void main() {
  group('TrackerInfo owner assignments', () {
    test('reads multiple assigned users and keeps the primary owner first', () {
      final tracker = TrackerInfo.fromFirestore('tracker-1', {
        'owner_ids': ['user-2', 'user-1'],
        'owner_id': 'user-2',
      });

      expect(tracker.ownerIds, ['user-2', 'user-1']);
      expect(tracker.ownerId, 'user-2');
    });

    test('continues reading legacy single-owner documents', () {
      final tracker = TrackerInfo.fromFirestore('tracker-1', {
        'owner_id': 'user-1',
      });

      expect(tracker.ownerIds, ['user-1']);
      expect(tracker.ownerId, 'user-1');
    });
  });
}
