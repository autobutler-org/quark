import UIKit

/// Displays the unlocked credential list with a plain-words search bar
/// tailored for older, non-technical users (#3598).
///
/// Uses pure UIKit (`UITableView` + `UISearchBar`) for predictable cell reuse
/// and low memory overhead with 1,000+ vault items. Never receives or holds
/// plaintext passwords.
final class CredentialListViewController: UIViewController {
  var onSelectEntry: ((CredentialListEntry) -> Void)?
  var onOpenQuark: (() -> Void)?
  var onUserActivity: (() -> Void)?

  private var allEntries: [CredentialListEntry] = []
  private var requestedSiteHost: String?
  private var hasMultipleAccounts = false
  private var oldestStaleDate: Date?
  private var sections: [CredentialListSection] = []
  private var selectionLocked = false

  private let searchBar: UISearchBar = {
    let bar = UISearchBar()
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.searchBarStyle = .minimal
    bar.placeholder = CredentialProviderCopy.searchPlaceholder
    bar.accessibilityLabel = CredentialProviderCopy.searchAccessibilityLabel
    bar.autocapitalizationType = .none
    bar.autocorrectionType = .no
    bar.spellCheckingType = .no
    bar.returnKeyType = .search
    bar.enablesReturnKeyAutomatically = false
    return bar
  }()

  private let tableView: UITableView = {
    let table = UITableView(frame: .zero, style: .insetGrouped)
    table.translatesAutoresizingMaskIntoConstraints = false
    table.keyboardDismissMode = .onDrag
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 68
    return table
  }()

  private let emptyStateView = UIView()
  private let emptyTitleLabel = UILabel()
  private let emptySubtitleLabel = UILabel()
  private let emptyActionButton = UIButton(type: .system)
  private var emptyActionMode: EmptyActionMode = .openQuark

  private enum EmptyActionMode {
    case openQuark
    case clearSearch
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground

    searchBar.delegate = self
    tableView.dataSource = self
    tableView.delegate = self
    tableView.register(
      CredentialEntryCell.self,
      forCellReuseIdentifier: CredentialEntryCell.reuseIdentifier
    )

    configureEmptyStateView()

    view.addSubview(searchBar)
    view.addSubview(tableView)
    view.addSubview(emptyStateView)

    NSLayoutConstraint.activate([
      searchBar.topAnchor.constraint(equalTo: view.topAnchor),
      searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),

      tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      emptyStateView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
      emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      emptyStateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  /// Replaces the displayed vault entries after biometric unlock.
  func update(
    entries: [CredentialListEntry],
    requestedSiteHost: String?,
    hasMultipleAccounts: Bool,
    oldestStaleDate: Date?
  ) {
    self.allEntries = entries
    self.requestedSiteHost = requestedSiteHost
    self.hasMultipleAccounts = hasMultipleAccounts
    self.oldestStaleDate = oldestStaleDate
    self.selectionLocked = false
    self.searchBar.text = ""
    self.searchBar.isHidden = entries.isEmpty
    rebuildSections()
  }

  /// Re-enables row selection if resolving a credential was canceled or failed.
  func setSelectionEnabled(_ enabled: Bool) {
    selectionLocked = !enabled
    tableView.allowsSelection = enabled
  }

  /// Clears all displayed metadata when the extension locks or dismisses.
  func clearEntries() {
    allEntries = []
    sections = []
    searchBar.text = ""
    tableView.tableHeaderView = nil
    tableView.tableFooterView = nil
    tableView.reloadData()
  }

  private func configureEmptyStateView() {
    emptyStateView.translatesAutoresizingMaskIntoConstraints = false
    emptyStateView.isHidden = true

    emptyTitleLabel.font = .preferredFont(forTextStyle: .title3)
    emptyTitleLabel.adjustsFontForContentSizeCategory = true
    emptyTitleLabel.textColor = .label
    emptyTitleLabel.textAlignment = .center
    emptyTitleLabel.numberOfLines = 0

    emptySubtitleLabel.font = .preferredFont(forTextStyle: .body)
    emptySubtitleLabel.adjustsFontForContentSizeCategory = true
    emptySubtitleLabel.textColor = .secondaryLabel
    emptySubtitleLabel.textAlignment = .center
    emptySubtitleLabel.numberOfLines = 0

    var buttonConfig = UIButton.Configuration.tinted()
    buttonConfig.cornerStyle = .large
    buttonConfig.buttonSize = .large
    emptyActionButton.configuration = buttonConfig
    emptyActionButton.addTarget(self, action: #selector(handleEmptyAction), for: .touchUpInside)

    let stack = UIStackView(arrangedSubviews: [
      emptyTitleLabel,
      emptySubtitleLabel,
      emptyActionButton,
    ])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.setCustomSpacing(20, after: emptySubtitleLabel)

    emptyStateView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor, constant: -24),
      stack.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor, constant: 28),
      stack.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor, constant: -28),
    ])
  }

  private func rebuildSections() {
    let query = searchBar.text ?? ""
    sections = CredentialSearch.sections(
      entries: allEntries,
      query: query,
      requestedSiteHost: requestedSiteHost
    )

    updateHeaderBanner(query: query)
    updateStaleFooter()
    updateEmptyState(query: query)
    tableView.reloadData()
  }

  private func updateHeaderBanner(query: String) {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasSuggested = sections.contains { $0.kind == .suggested }
    guard trimmedQuery.isEmpty,
      let site = requestedSiteHost, !site.isEmpty,
      !hasSuggested,
      !allEntries.isEmpty
    else {
      tableView.tableHeaderView = nil
      return
    }

    let banner = makeNoMatchBanner(site: site)
    let width = max(view.bounds.width, 320)
    let size = banner.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    banner.frame = CGRect(origin: .zero, size: size)
    tableView.tableHeaderView = banner
  }

  private func makeNoMatchBanner(site: String) -> UIView {
    let container = UIView()

    let card = UIView()
    card.translatesAutoresizingMaskIntoConstraints = false
    card.backgroundColor = .secondarySystemGroupedBackground
    card.layer.cornerRadius = 12

    let titleLabel = UILabel()
    titleLabel.font = .preferredFont(forTextStyle: .headline)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label
    titleLabel.numberOfLines = 0
    titleLabel.text = CredentialProviderCopy.noMatchTitle(forSite: site)

    let subtitleLabel = UILabel()
    subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = .secondaryLabel
    subtitleLabel.numberOfLines = 0
    subtitleLabel.text = CredentialProviderCopy.noMatchSubtitle

    let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.spacing = 4

    card.addSubview(stack)
    container.addSubview(card)

    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
      card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
      card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
      card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),

      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
    ])

    return container
  }

  private func updateStaleFooter() {
    guard let staleDate = oldestStaleDate, !sections.isEmpty else {
      tableView.tableFooterView = nil
      return
    }

    let container = UIView()
    let label = UILabel()
    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = .preferredFont(forTextStyle: .footnote)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 0
    label.text = CredentialProviderCopy.staleFooter(lastSyncedAt: staleDate)

    container.addSubview(label)
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
      label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
      label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
      label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
    ])

    let width = max(view.bounds.width, 320)
    let size = container.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    container.frame = CGRect(origin: .zero, size: size)
    tableView.tableFooterView = container
  }

  private func updateEmptyState(query: String) {
    let isEmpty = sections.isEmpty
    tableView.isHidden = isEmpty
    emptyStateView.isHidden = !isEmpty
    guard isEmpty else { return }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var config = emptyActionButton.configuration ?? UIButton.Configuration.tinted()
    if allEntries.isEmpty {
      emptyActionMode = .openQuark
      if let site = requestedSiteHost, !site.isEmpty {
        emptyTitleLabel.text = CredentialProviderCopy.noMatchTitle(forSite: site)
      } else {
        emptyTitleLabel.text = CredentialProviderCopy.emptyVaultTitle
      }
      emptySubtitleLabel.text = CredentialProviderCopy.emptyVaultSubtitle
      config.title = CredentialProviderCopy.openQuarkButton
    } else {
      emptyActionMode = .clearSearch
      emptyTitleLabel.text = CredentialProviderCopy.noSearchResultsTitle(query: trimmedQuery)
      emptySubtitleLabel.text = CredentialProviderCopy.noSearchResultsSubtitle
      config.title = CredentialProviderCopy.clearSearchButton
    }
    emptyActionButton.configuration = config
  }

  @objc private func handleEmptyAction() {
    onUserActivity?()
    switch emptyActionMode {
    case .openQuark:
      onOpenQuark?()
    case .clearSearch:
      searchBar.text = ""
      searchBar.resignFirstResponder()
      rebuildSections()
    }
  }
}

// MARK: - UISearchBarDelegate

extension CredentialListViewController: UISearchBarDelegate {
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    onUserActivity?()
    rebuildSections()
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    onUserActivity?()
    searchBar.resignFirstResponder()
  }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension CredentialListViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int {
    sections.count
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].entries.count
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard
      let cell = tableView.dequeueReusableCell(
        withIdentifier: CredentialEntryCell.reuseIdentifier,
        for: indexPath
      ) as? CredentialEntryCell
    else {
      return UITableViewCell()
    }
    let entry = sections[indexPath.section].entries[indexPath.row]
    cell.configure(entry: entry, showAccountLabel: hasMultipleAccounts)
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    onUserActivity?()
    guard !selectionLocked else { return }
    selectionLocked = true
    let entry = sections[indexPath.section].entries[indexPath.row]
    onSelectEntry?(entry)
  }

  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    onUserActivity?()
  }
}

// MARK: - CredentialEntryCell

/// Accessible, Dynamic-Type-friendly table cell for one password-free vault
/// login entry.
private final class CredentialEntryCell: UITableViewCell {
  static let reuseIdentifier = "CredentialEntryCell"

  private let badgeView: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.backgroundColor = .tertiarySystemFill
    view.layer.cornerRadius = 10
    return view
  }()

  private let iconView: UIImageView = {
    let view = UIImageView(image: UIImage(systemName: "key.fill"))
    view.translatesAutoresizingMaskIntoConstraints = false
    view.contentMode = .scaleAspectFit
    view.tintColor = .tintColor
    view.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
      textStyle: .body,
      scale: .medium
    )
    return view
  }()

  private let titleLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .headline)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .label
    label.numberOfLines = 0
    return label
  }()

  private let subtitleLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .subheadline)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.numberOfLines = 0
    return label
  }()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    accessoryType = .disclosureIndicator

    badgeView.addSubview(iconView)

    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.translatesAutoresizingMaskIntoConstraints = false
    textStack.axis = .vertical
    textStack.spacing = 3

    contentView.addSubview(badgeView)
    contentView.addSubview(textStack)

    NSLayoutConstraint.activate([
      badgeView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      badgeView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      badgeView.widthAnchor.constraint(equalToConstant: 40),
      badgeView.heightAnchor.constraint(equalToConstant: 40),

      iconView.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),
      iconView.widthAnchor.constraint(lessThanOrEqualToConstant: 22),
      iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 22),

      textStack.leadingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: 14),
      textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
      textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
      textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
      contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func configure(entry: CredentialListEntry, showAccountLabel: Bool) {
    titleLabel.text = entry.displayTitle
    let subtitle = entry.displaySubtitle(showAccountLabel: showAccountLabel)
    subtitleLabel.text = subtitle
    subtitleLabel.isHidden = subtitle.isEmpty
    accessibilityLabel = subtitle.isEmpty ? entry.displayTitle : "\(entry.displayTitle), \(subtitle)"
  }
}
