/// One of the two marks an account can put on its own photos (#3499): each
/// takes a photo out of that account's everyday view without deleting
/// anything, and changes nobody else's view, an admin's included.
enum PhotoMark {
  /// Out of the library, month sections and search; still in the albums it
  /// was already in. Listed by `GET /photos?collection=archived`.
  archived,

  /// Out of the library, search, albums and slideshows, and unreadable to
  /// the account until it unlocks the private collection with its password.
  /// Listed by `GET /photos?collection=private` while unlocked.
  private;

  /// The word the Quark uses for the mark, in `state` and `collection`.
  String get apiValue => name;
}

/// Whether the private collection is open on this session, and until when,
/// as `GET /photos/private`, `POST /photos/private/unlock` and
/// `POST /photos/private/lock` answer.
class PrivateCollectionStatus {
  /// Creates a status.
  const PrivateCollectionStatus({required this.unlocked, this.expiresAt});

  /// The closed collection.
  static const locked = PrivateCollectionStatus(unlocked: false);

  /// Reads the Quark's `{"unlocked": bool, "expiresAt"?: RFC 3339}`.
  factory PrivateCollectionStatus.fromJson(Map<String, dynamic> json) {
    final expiresAt = json['expiresAt'];
    return PrivateCollectionStatus(
      unlocked: json['unlocked'] == true,
      expiresAt: expiresAt is String ? DateTime.tryParse(expiresAt) : null,
    );
  }

  /// Whether this session may list and open the private photos.
  final bool unlocked;

  /// When the Quark closes the collection again by itself; null while
  /// locked.
  final DateTime? expiresAt;
}
