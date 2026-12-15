import 'dart:convert';

import 'package:quark/utils/listing_snapshot_store.dart';

/// A [ListingSnapshotStore] that keeps its snapshots in memory, encoded the
/// way the disk holds them, so a value JSON cannot carry fails here too. A
/// second cache built on the same store is the next launch.
class MemoryListingSnapshotStore implements ListingSnapshotStore {
  /// The snapshots kept, by name.
  final snapshots = <String, ({String scope, String encoded})>{};

  /// How many times [clear] ran.
  int clears = 0;

  @override
  Future<Object?> read(String name, {required String scope}) async {
    final kept = snapshots[name];
    if (kept == null) return null;
    if (kept.scope != scope) {
      snapshots.remove(name);
      return null;
    }
    return jsonDecode(kept.encoded);
  }

  @override
  Future<void> write(String name, Object? data, {required String scope}) async {
    snapshots[name] = (scope: scope, encoded: jsonEncode(data));
  }

  @override
  Future<void> delete(String name) async => snapshots.remove(name);

  @override
  Future<void> clear() async {
    clears++;
    snapshots.clear();
  }
}
