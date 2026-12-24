import AuthenticationServices
import Foundation

/// Password-free summary of one unlocked vault login shown in the extension's
/// credential list (#3598).
///
/// Never holds a password, notes, TOTP secret, or custom fields. The chosen
/// item's password is decrypted on demand only after the user taps a row.
/// `description` and `debugDescription` redact user fields so logs cannot leak
/// vault metadata.
struct CredentialListEntry: Equatable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  let accountKey: String
  let accountLabel: String
  let itemId: Int64
  let name: String
  let username: String
  let url: String
  let urlHost: String
  let matchesRequestedService: Bool
  let isExactHostMatch: Bool

  /// Primary text shown in the list row: entry name, falling back to host or a
  /// plain-language placeholder.
  var displayTitle: String {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedName.isEmpty {
      return trimmedName
    }
    if !urlHost.isEmpty {
      return urlHost
    }
    return CredentialProviderCopy.fallbackEntryTitle
  }

  /// Secondary text shown beneath the title: username, with host or account
  /// label appended only when it adds clarity.
  func displaySubtitle(showAccountLabel: Bool) -> String {
    var parts: [String] = []
    let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedUser.isEmpty {
      parts.append(trimmedUser)
    }
    if !urlHost.isEmpty,
      urlHost.caseInsensitiveCompare(displayTitle) != .orderedSame
    {
      parts.append(urlHost)
    }
    if showAccountLabel {
      let trimmedAccount = accountLabel.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedAccount.isEmpty {
        parts.append(trimmedAccount)
      }
    }
    return parts.joined(separator: " \u{00B7} ")
  }

  var description: String {
    "CredentialListEntry(itemId: \(itemId), match: \(matchesRequestedService), redacted)"
  }

  var debugDescription: String { description }
}

/// One visual section in the unlocked credential list.
struct CredentialListSection: Equatable {
  enum Kind: Equatable {
    case suggested
    case allLogins
    case searchResults
  }

  let kind: Kind
  let title: String
  let entries: [CredentialListEntry]
}

/// Plain-words search and section ranking for the AutoFill credential list.
///
/// Designed for older users: ignores case and accents, splits multi-word
/// queries so words can appear in any order across website name, domain, or
/// username, and ranks direct site matches and prefix matches first.
enum CredentialSearch {
  /// Extracts the lowercased host of the first valid service identifier for
  /// user-facing headings (for example `"Suggested for bank.example"`).
  static func displayHost(for serviceIdentifiers: [ASCredentialServiceIdentifier]) -> String? {
    for serviceIdentifier in serviceIdentifiers {
      let host = VaultHosts.hostOf(serviceIdentifier.identifier)
      if !host.isEmpty {
        return host
      }
    }
    return nil
  }

  /// Whether `item` matches any of `serviceIdentifiers` using the shared
  /// host-matching rules in `VaultHosts` (#3597).
  static func matchKind(
    for item: VaultItemData,
    serviceIdentifiers: [ASCredentialServiceIdentifier]
  ) -> (matches: Bool, isExactHost: Bool) {
    guard !serviceIdentifiers.isEmpty else { return (false, false) }
    var matched = false
    var exact = false
    let itemHost = item.urlHost
    for serviceIdentifier in serviceIdentifiers {
      if VaultHosts.matches(url: serviceIdentifier.identifier, item: item) {
        matched = true
        let requestedHost = VaultHosts.hostOf(serviceIdentifier.identifier)
        if !requestedHost.isEmpty && requestedHost == itemHost {
          exact = true
          break
        }
      }
    }
    return (matched, exact)
  }

  /// Returns `true` when every whitespace-separated word in `query` appears in
  /// at least one searchable plain-language field of `entry`.
  static func matches(entry: CredentialListEntry, query: String) -> Bool {
    let tokens = queryTokens(query)
    guard !tokens.isEmpty else { return true }
    let haystack = [
      entry.name,
      entry.urlHost,
      entry.url,
      entry.username,
      entry.accountLabel,
    ].map(normalize)

    return tokens.allSatisfy { token in
      haystack.contains { $0.contains(token) }
    }
  }

  /// Builds the ordered table sections for `entries` and the user's current
  /// search `query`.
  static func sections(
    entries: [CredentialListEntry],
    query: String,
    requestedSiteHost: String?
  ) -> [CredentialListSection] {
    let tokens = queryTokens(query)
    if !tokens.isEmpty {
      let filtered = entries
        .filter { matches(entry: $0, query: query) }
        .sorted { lhs, rhs in
          let lhsScore = searchRank(entry: lhs, tokens: tokens)
          let rhsScore = searchRank(entry: rhs, tokens: tokens)
          if lhsScore != rhsScore {
            return lhsScore < rhsScore
          }
          return defaultOrder(lhs, rhs)
        }
      guard !filtered.isEmpty else { return [] }
      return [
        CredentialListSection(
          kind: .searchResults,
          title: CredentialProviderCopy.searchResultsSectionTitle,
          entries: filtered
        )
      ]
    }

    let suggested = entries
      .filter(\.matchesRequestedService)
      .sorted { lhs, rhs in
        if lhs.isExactHostMatch != rhs.isExactHostMatch {
          return lhs.isExactHostMatch
        }
        return defaultOrder(lhs, rhs)
      }

    let others = entries
      .filter { !$0.matchesRequestedService }
      .sorted(by: defaultOrder)

    var result: [CredentialListSection] = []
    if !suggested.isEmpty {
      result.append(
        CredentialListSection(
          kind: .suggested,
          title: CredentialProviderCopy.suggestedSectionTitle(forSite: requestedSiteHost),
          entries: suggested
        )
      )
    }
    if !others.isEmpty {
      result.append(
        CredentialListSection(
          kind: .allLogins,
          title: CredentialProviderCopy.allLoginsSectionTitle,
          entries: others
        )
      )
    }
    return result
  }

  private static func queryTokens(_ query: String) -> [String] {
    normalize(query)
      .split(whereSeparator: { $0.isWhitespace })
      .map(String.init)
  }

  private static func normalize(_ value: String) -> String {
    value
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
  }

  private static func searchRank(entry: CredentialListEntry, tokens: [String]) -> Int {
    let nameNorm = normalize(entry.name)
    let hostNorm = normalize(entry.urlHost)
    let firstToken = tokens[0]
    let startsWithTitleOrHost =
      nameNorm.hasPrefix(firstToken) || hostNorm.hasPrefix(firstToken)

    if entry.matchesRequestedService && startsWithTitleOrHost { return 0 }
    if entry.matchesRequestedService { return 1 }
    if startsWithTitleOrHost { return 2 }
    return 3
  }

  private static func defaultOrder(
    _ lhs: CredentialListEntry,
    _ rhs: CredentialListEntry
  ) -> Bool {
    let titleOrder = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
    if titleOrder != .orderedSame {
      return titleOrder == .orderedAscending
    }
    let userOrder = lhs.username.localizedCaseInsensitiveCompare(rhs.username)
    if userOrder != .orderedSame {
      return userOrder == .orderedAscending
    }
    return lhs.itemId < rhs.itemId
  }
}
