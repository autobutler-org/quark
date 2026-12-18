/// Live DNS verification state for a custom remote-access subdomain (#1558),
/// along with client-side subdomain validation matching the server's rules.
enum CustomDomainVerificationStatus {
  /// No custom domain has been saved.
  unconfigured,

  /// A custom domain is saved, but remote access is not connected with a
  /// MagicDNS hostname yet.
  pendingTarget,

  /// DNS did not return a CNAME record pointing anywhere yet.
  notPropagated,

  /// DNS returned a CNAME pointing to a different hostname than this Quark's
  /// MagicDNS target.
  mismatch,

  /// DNS returned a CNAME matching this Quark's MagicDNS target.
  verified;

  /// Parses the backend's snake_case `status` string, defaulting to
  /// [unconfigured] for unknown or missing values.
  static CustomDomainVerificationStatus parse(String? raw) => switch (raw) {
    'pending_target' => pendingTarget,
    'not_propagated' => notPropagated,
    'mismatch' => mismatch,
    'verified' => verified,
    _ => unconfigured,
  };

  static final RegExp _disallowedChars = RegExp(r'[\s/:?#@\\*]');
  static final RegExp _ipv4Like = RegExp(r'^\d+(?:\.\d+)*$');
  static final RegExp _validLabel = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  );
  static final RegExp _hasLetter = RegExp(r'[a-z]');

  /// Normalizes [raw] to lowercase without surrounding whitespace or a single
  /// trailing DNS root dot.
  static String normalize(String raw) {
    final lower = raw.trim().toLowerCase();
    return lower.endsWith('.') ? lower.substring(0, lower.length - 1) : lower;
  }

  /// Returns an inline validation message when [raw] is not a valid CNAME
  /// subdomain, or null when valid.
  ///
  /// Matches the backend's `settingsutil.ValidateCustomDomain` rules:
  /// requires a subdomain (at least 3 labels), and rejects apex domains,
  /// single labels, IP addresses, `localhost`, `.local`, `.ts.net`, schemes,
  /// ports, paths, wildcards, and malformed DNS labels.
  static String? validateSubdomain(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return 'Enter a subdomain such as home.example.com';
    }
    if (trimmed.contains('://')) {
      return 'Omit http:// or https:// and enter only the hostname';
    }
    if (_disallowedChars.hasMatch(trimmed)) {
      return 'Enter a bare hostname with no port, path, or wildcard';
    }

    final host = normalize(trimmed);
    if (host.isEmpty || host.length > 253) {
      return 'Hostname must be 253 characters or fewer';
    }
    if (_ipv4Like.hasMatch(host)) {
      return 'IP addresses cannot be used as a custom domain';
    }
    if (host == 'localhost' || host.endsWith('.localhost')) {
      return 'localhost cannot be used as a custom domain';
    }
    if (host == 'local' || host.endsWith('.local')) {
      return '.local hostnames cannot be used as a custom domain';
    }
    if (host == 'ts.net' || host.endsWith('.ts.net')) {
      return '.ts.net hostnames are reserved for remote access';
    }

    final labels = host.split('.');
    if (labels.length < 3) {
      return 'Use a subdomain such as home.example.com (root domains cannot use CNAME)';
    }
    for (final label in labels) {
      if (!_validLabel.hasMatch(label)) {
        return 'Each label may only use letters, digits, and hyphens';
      }
    }

    final tld = labels.last;
    if (tld.length < 2 || !_hasLetter.hasMatch(tld)) {
      return 'Enter a valid top-level domain';
    }
    return null;
  }

  /// Whether [raw] is a valid subdomain for CNAME remote access.
  static bool isValidSubdomain(String raw) => validateSubdomain(raw) == null;
}
