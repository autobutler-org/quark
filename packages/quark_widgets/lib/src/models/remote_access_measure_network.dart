/// A kind of network a connection check can be filed under, such as home
/// Wi-Fi or mobile data (#4469).
class RemoteAccessMeasureNetwork {
  /// Creates the network [id], named [label] for the person choosing it.
  const RemoteAccessMeasureNetwork({required this.id, required this.label});

  /// A stable name for the network, used in keys and handed back when it is
  /// chosen.
  final String id;

  /// What the person reads, such as "Mobile data".
  final String label;
}
