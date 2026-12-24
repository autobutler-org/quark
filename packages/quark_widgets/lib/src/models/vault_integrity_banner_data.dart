/// Visual tone of a [VaultIntegrityBanner] (#3617, #3703).
enum VaultIntegrityBannerSeverity {
  /// Amber warning tone for a vault that looks older than it was, was
  /// replaced, or has a same-version mismatch.
  warning,

  /// Destructive tone for entries that do not match what was saved.
  destructive,

  /// Calm informational tone for inline notices such as unopenable items.
  info,
}
