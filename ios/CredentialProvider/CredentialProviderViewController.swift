import AuthenticationServices
import UIKit

/// Principal view controller for the Quark iOS AutoFill Credential Provider
/// extension (#3598).
///
/// Security and UX invariants (#3633):
/// - Never returns any credential without biometric verification.
/// - Delegates all decryption, Keychain access, and host matching to
///   `ios/Shared/VaultAutofillReader.swift` (#3597); never duplicates crypto,
///   never runs Argon2id, and never contacts the Quark server.
/// - Keeps the extension's memory footprint minimal by decrypting only entry
///   headers for the list and decrypting a single item's password on tap.
/// - Leaves opt-in QuickType identity population to #3599 while handling
///   `provideCredentialWithoutUserInteraction` and
///   `prepareInterfaceToProvideCredential` cleanly for when it is enabled.
@objc(CredentialProviderViewController)
final class CredentialProviderViewController: ASCredentialProviderViewController {
  private enum RequestMode {
    case credentialList([ASCredentialServiceIdentifier])
    case quickTypeIdentity(ASPasswordCredentialIdentity)
  }

  private enum PrimaryAction {
    case none
    case biometricUnlock
    case openQuark
  }

  private let session = CredentialVaultSession()
  private let listController = CredentialListViewController()
  private let biometryKind = CredentialProviderCopy.BiometryKind.current()

  private var requestMode: RequestMode = .credentialList([])
  private var requestedSiteHost: String?
  private var primaryAction: PrimaryAction = .none
  private var hasAttemptedAutoPrompt = false
  private var isViewVisible = false
  private var pendingAutoPrompt = false
  private var idleTimer: Timer?

  // MARK: - Views

  private let navigationBar: UINavigationBar = {
    let bar = UINavigationBar()
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.isTranslucent = false
    return bar
  }()

  private let contentContainer: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let statusContainer: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  private let statusSymbolView: UIImageView = {
    let view = UIImageView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.contentMode = .scaleAspectFit
    view.tintColor = .tintColor
    view.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
      pointSize: 48,
      weight: .regular
    )
    return view
  }()

  private let statusTitleLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .title2)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .label
    label.textAlignment = .center
    label.numberOfLines = 0
    return label
  }()

  private let statusSubtitleLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 0
    return label
  }()

  private let primaryButton: UIButton = {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .large
    config.buttonSize = .large
    button.configuration = config
    button.translatesAutoresizingMaskIntoConstraints = false
    return button
  }()

  private let secondaryButton: UIButton = {
    let button = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.buttonSize = .large
    button.configuration = config
    button.translatesAutoresizingMaskIntoConstraints = false
    return button
  }()

  private let openFallbackLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .callout)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 0
    label.isHidden = true
    label.text = CredentialProviderCopy.openQuarkFallbackNotice
    return label
  }()

  private let loadingContainer: UIView = {
    let view = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.isHidden = true
    return view
  }()

  private let loadingSpinner: UIActivityIndicatorView = {
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.hidesWhenStopped = true
    return spinner
  }()

  private let loadingLabel: UILabel = {
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 0
    label.text = CredentialProviderCopy.loadingMessage
    return label
  }()

  // MARK: - Lifecycle

  deinit {
    idleTimer?.invalidate()
    session.lock()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    configureNavigationBar()
    configureStatusView()
    configureLoadingView()
    configureListController()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    isViewVisible = true
    if pendingAutoPrompt && !hasAttemptedAutoPrompt {
      pendingAutoPrompt = false
      hasAttemptedAutoPrompt = true
      triggerBiometricUnlock()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    isViewVisible = false
    stopIdleTimer()
    session.lock()
  }

  // MARK: - ASCredentialProviderViewController

  override func prepareCredentialList(
    for serviceIdentifiers: [ASCredentialServiceIdentifier]
  ) {
    requestMode = .credentialList(serviceIdentifiers)
    requestedSiteHost = CredentialSearch.displayHost(for: serviceIdentifiers)
    hasAttemptedAutoPrompt = false
    loadViewIfNeeded()
    beginPreparation()
  }

  override func provideCredentialWithoutUserInteraction(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    // Biometric authentication is required on every fill (#3633 Decision 2);
    // never return a credential silently without user interaction.
    cancelRequest(code: .userInteractionRequired)
  }

  override func prepareInterfaceToProvideCredential(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    prepareInterfaceForPasswordIdentity(credentialIdentity)
  }

  @available(iOS 17.0, *)
  override func provideCredentialWithoutUserInteraction(
    for credentialRequest: ASCredentialRequest
  ) {
    guard credentialRequest.type == .password else {
      cancelRequest(code: .credentialIdentityNotFound)
      return
    }
    cancelRequest(code: .userInteractionRequired)
  }

  @available(iOS 17.0, *)
  override func prepareInterfaceToProvideCredential(
    for credentialRequest: ASCredentialRequest
  ) {
    guard credentialRequest.type == .password,
      let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity
    else {
      cancelRequest(code: .credentialIdentityNotFound)
      return
    }
    prepareInterfaceForPasswordIdentity(identity)
  }

  // MARK: - Preparation & Unlock Flow

  private func prepareInterfaceForPasswordIdentity(_ identity: ASPasswordCredentialIdentity) {
    requestMode = .quickTypeIdentity(identity)
    requestedSiteHost = CredentialSearch.displayHost(for: [identity.serviceIdentifier])
    hasAttemptedAutoPrompt = false
    loadViewIfNeeded()
    beginPreparation()
  }

  private func beginPreparation() {
    showLoading()
    session.checkAvailability { [weak self] availability in
      guard let self = self else { return }
      switch availability {
      case .ready:
        self.showUnlockPrompt(
          title: CredentialProviderCopy.unlockTitle(forSite: self.requestedSiteHost),
          subtitle: CredentialProviderCopy.unlockSubtitle(biometry: self.biometryKind)
        )
        if !self.hasAttemptedAutoPrompt {
          if self.isViewVisible {
            self.hasAttemptedAutoPrompt = true
            self.triggerBiometricUnlock()
          } else {
            self.pendingAutoPrompt = true
          }
        }
      case .needsUnlockInApp:
        self.showNeedsAppAction(
          symbolName: "lock.shield.fill",
          title: CredentialProviderCopy.lockedNeedsSetupTitle,
          subtitle: CredentialProviderCopy.lockedNeedsSetupSubtitle(biometry: self.biometryKind)
        )
      case .needsRefreshInApp:
        self.showNeedsAppAction(
          symbolName: "arrow.triangle.2.circlepath",
          title: CredentialProviderCopy.needsRefreshTitle,
          subtitle: CredentialProviderCopy.needsRefreshSubtitle
        )
      case .needsIntegrityCheckInApp:
        self.showNeedsAppAction(
          symbolName: "exclamationmark.shield.fill",
          title: CredentialProviderCopy.checkVaultTitle,
          subtitle: CredentialProviderCopy.checkVaultSubtitle
        )
      }
    }
  }

  private func triggerBiometricUnlock() {
    let reason = CredentialProviderCopy.biometricPromptReason(forSite: requestedSiteHost)
    showLoading()

    switch requestMode {
    case let .credentialList(serviceIdentifiers):
      session.unlockAndLoadEntries(for: serviceIdentifiers, reason: reason) { [weak self] result in
        guard let self = self else { return }
        switch result {
        case let .success(unlocked):
          self.showCredentialList(unlocked)
        case let .failure(error):
          self.handleUnlockError(error)
        }
      }

    case let .quickTypeIdentity(identity):
      session.unlockAndResolveIdentity(identity, reason: reason) { [weak self] result in
        guard let self = self else { return }
        switch result {
        case let .success(.credential(credential)):
          self.completeWithCredential(credential)
        case let .success(.fallbackList(unlocked)):
          // The QuickType entry no longer matches the current vault; show the
          // already-unlocked credential list without prompting a second time.
          self.requestMode = .credentialList([identity.serviceIdentifier])
          self.showCredentialList(unlocked)
        case let .failure(error):
          self.handleUnlockError(error)
        }
      }
    }
  }

  private func handleUnlockError(_ error: VaultAutofillError) {
    switch error {
    case .canceled:
      // Canceling biometrics is never an error (#3633 Failure UX #5).
      showUnlockPrompt(
        title: CredentialProviderCopy.unlockTitle(forSite: requestedSiteHost),
        subtitle: CredentialProviderCopy.unlockSubtitle(biometry: biometryKind)
      )
    case .invalidated:
      showNeedsAppAction(
        symbolName: "exclamationmark.shield.fill",
        title: CredentialProviderCopy.biometryChangedTitle,
        subtitle: CredentialProviderCopy.biometryChangedSubtitle
      )
    case .fingerprintMismatch, .malformedCache:
      showNeedsAppAction(
        symbolName: "arrow.triangle.2.circlepath",
        title: CredentialProviderCopy.needsRefreshTitle,
        subtitle: CredentialProviderCopy.needsRefreshSubtitle
      )
    case .integrityFailed:
      showNeedsAppAction(
        symbolName: "exclamationmark.shield.fill",
        title: CredentialProviderCopy.checkVaultTitle,
        subtitle: CredentialProviderCopy.checkVaultSubtitle
      )
    case .unavailable:
      showNeedsAppAction(
        symbolName: "lock.shield.fill",
        title: CredentialProviderCopy.lockedNeedsSetupTitle,
        subtitle: CredentialProviderCopy.lockedNeedsSetupSubtitle(biometry: biometryKind)
      )
    case .failed:
      showUnlockPrompt(
        title: CredentialProviderCopy.unlockTitle(forSite: requestedSiteHost),
        subtitle: CredentialProviderCopy.unlockSubtitle(biometry: biometryKind)
      )
    }
  }

  private func handleSelectEntry(_ entry: CredentialListEntry) {
    resetIdleTimer()
    let site = entry.urlHost.isEmpty ? requestedSiteHost : entry.urlHost
    let reason = CredentialProviderCopy.biometricPromptReason(forSite: site)

    session.resolvePasswordCredential(for: entry, reason: reason) { [weak self] result in
      guard let self = self else { return }
      switch result {
      case let .success(credential):
        self.completeWithCredential(credential)
      case .failure(.canceled):
        self.listController.setSelectionEnabled(true)
      case .failure(.invalidated):
        self.lockAndClearList()
        self.showNeedsAppAction(
          symbolName: "exclamationmark.shield.fill",
          title: CredentialProviderCopy.biometryChangedTitle,
          subtitle: CredentialProviderCopy.biometryChangedSubtitle
        )
      case .failure(.fingerprintMismatch), .failure(.malformedCache):
        self.lockAndClearList()
        self.showNeedsAppAction(
          symbolName: "arrow.triangle.2.circlepath",
          title: CredentialProviderCopy.needsRefreshTitle,
          subtitle: CredentialProviderCopy.needsRefreshSubtitle
        )
      case .failure(.integrityFailed):
        self.lockAndClearList()
        self.showNeedsAppAction(
          symbolName: "exclamationmark.shield.fill",
          title: CredentialProviderCopy.checkVaultTitle,
          subtitle: CredentialProviderCopy.checkVaultSubtitle
        )
      case .failure(.unavailable), .failure(.failed):
        self.lockAndClearList()
        self.showNeedsAppAction(
          symbolName: "lock.shield.fill",
          title: CredentialProviderCopy.fillFailedTitle,
          subtitle: CredentialProviderCopy.fillFailedSubtitle
        )
      }
    }
  }

  private func completeWithCredential(_ credential: ASPasswordCredential) {
    stopIdleTimer()
    session.lock()
    listController.clearEntries()
    extensionContext.completeRequest(
      withSelectedCredential: credential,
      completionHandler: nil
    )
  }

  private func cancelRequest(code: ASExtensionError.Code) {
    stopIdleTimer()
    session.lock()
    listController.clearEntries()
    let error = NSError(
      domain: ASExtensionErrorDomain,
      code: code.rawValue,
      userInfo: nil
    )
    extensionContext.cancelRequest(withError: error)
  }

  private func openQuarkApp() {
    extensionContext.open(CredentialProviderConfig.openVaultURL) { [weak self] opened in
      DispatchQueue.main.async {
        guard let self = self else { return }
        if opened {
          self.cancelRequest(code: .userCanceled)
        } else {
          // iOS may disallow opening the containing app from a credential
          // provider extension (#3633 Failure UX #3). Replace the button with
          // plain-language guidance so there is never a dead button.
          self.showOpenQuarkFallback()
        }
      }
    }
  }

  // MARK: - Idle Lock

  private func resetIdleTimer() {
    idleTimer?.invalidate()
    idleTimer = Timer.scheduledTimer(
      withTimeInterval: CredentialProviderConfig.idleLockInterval,
      repeats: false
    ) { [weak self] _ in
      guard let self = self else { return }
      self.lockAndClearList()
      self.showUnlockPrompt(
        title: CredentialProviderCopy.idleLockedTitle,
        subtitle: CredentialProviderCopy.idleLockedSubtitle(biometry: self.biometryKind)
      )
    }
  }

  private func stopIdleTimer() {
    idleTimer?.invalidate()
    idleTimer = nil
  }

  private func lockAndClearList() {
    stopIdleTimer()
    session.lock()
    listController.clearEntries()
  }

  // MARK: - UI State Transitions

  private func showLoading() {
    listController.view.isHidden = true
    statusContainer.isHidden = true
    loadingContainer.isHidden = false
    loadingSpinner.startAnimating()
  }

  private func showUnlockPrompt(title: String, subtitle: String) {
    loadingSpinner.stopAnimating()
    loadingContainer.isHidden = true
    listController.view.isHidden = true
    statusContainer.isHidden = false
    openFallbackLabel.isHidden = true

    statusSymbolView.image = UIImage(systemName: biometryKind.symbolName)
    statusTitleLabel.text = title
    statusSubtitleLabel.text = subtitle

    primaryAction = .biometricUnlock
    var primaryConfig = primaryButton.configuration ?? UIButton.Configuration.filled()
    primaryConfig.title = CredentialProviderCopy.unlockButtonTitle(biometry: biometryKind)
    primaryButton.configuration = primaryConfig
    primaryButton.isHidden = false

    var secondaryConfig = secondaryButton.configuration ?? UIButton.Configuration.plain()
    secondaryConfig.title = CredentialProviderCopy.openQuarkButton
    secondaryButton.configuration = secondaryConfig
    secondaryButton.isHidden = false
  }

  private func showNeedsAppAction(symbolName: String, title: String, subtitle: String) {
    loadingSpinner.stopAnimating()
    loadingContainer.isHidden = true
    listController.view.isHidden = true
    statusContainer.isHidden = false
    openFallbackLabel.isHidden = true

    statusSymbolView.image = UIImage(systemName: symbolName)
    statusTitleLabel.text = title
    statusSubtitleLabel.text = subtitle

    primaryAction = .openQuark
    var primaryConfig = primaryButton.configuration ?? UIButton.Configuration.filled()
    primaryConfig.title = CredentialProviderCopy.openQuarkButton
    primaryButton.configuration = primaryConfig
    primaryButton.isHidden = false

    secondaryButton.isHidden = true
  }

  private func showOpenQuarkFallback() {
    if listController.view.isHidden {
      if primaryAction == .openQuark {
        primaryButton.isHidden = true
      }
      secondaryButton.isHidden = true
      openFallbackLabel.isHidden = false
    } else {
      let alert = UIAlertController(
        title: CredentialProviderCopy.openQuarkButton,
        message: CredentialProviderCopy.openQuarkFallbackNotice,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: "OK", style: .default))
      present(alert, animated: true)
    }
  }

  private func showCredentialList(_ unlocked: CredentialVaultSession.UnlockedVault) {
    loadingSpinner.stopAnimating()
    loadingContainer.isHidden = true
    statusContainer.isHidden = true
    listController.view.isHidden = false
    listController.update(
      entries: unlocked.entries,
      requestedSiteHost: requestedSiteHost,
      hasMultipleAccounts: unlocked.hasMultipleAccounts,
      oldestStaleDate: unlocked.oldestStaleDate
    )
    resetIdleTimer()
  }

  // MARK: - View Setup

  private func configureNavigationBar() {
    let navItem = UINavigationItem(title: CredentialProviderCopy.navigationTitle)
    navItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel,
      target: self,
      action: #selector(handleCancelTapped)
    )
    navigationBar.setItems([navItem], animated: false)

    view.addSubview(navigationBar)
    view.addSubview(contentContainer)

    NSLayoutConstraint.activate([
      navigationBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      navigationBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      navigationBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      contentContainer.topAnchor.constraint(equalTo: navigationBar.bottomAnchor),
      contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      contentContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  private func configureStatusView() {
    primaryButton.addTarget(
      self,
      action: #selector(handlePrimaryButtonTapped),
      for: .touchUpInside
    )
    secondaryButton.addTarget(
      self,
      action: #selector(handleSecondaryButtonTapped),
      for: .touchUpInside
    )

    let stack = UIStackView(arrangedSubviews: [
      statusSymbolView,
      statusTitleLabel,
      statusSubtitleLabel,
      primaryButton,
      secondaryButton,
      openFallbackLabel,
    ])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.setCustomSpacing(24, after: statusSubtitleLabel)

    statusContainer.addSubview(stack)
    contentContainer.addSubview(statusContainer)

    NSLayoutConstraint.activate([
      statusContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
      statusContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
      statusContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
      statusContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

      stack.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor, constant: -24),
      stack.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 28),
      stack.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -28),

      primaryButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
      primaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
    ])
  }

  private func configureLoadingView() {
    let stack = UIStackView(arrangedSubviews: [loadingSpinner, loadingLabel])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 14

    loadingContainer.addSubview(stack)
    contentContainer.addSubview(loadingContainer)

    NSLayoutConstraint.activate([
      loadingContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
      loadingContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
      loadingContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
      loadingContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

      stack.centerXAnchor.constraint(equalTo: loadingContainer.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: loadingContainer.centerYAnchor, constant: -20),
      stack.leadingAnchor.constraint(
        greaterThanOrEqualTo: loadingContainer.leadingAnchor,
        constant: 28
      ),
      stack.trailingAnchor.constraint(
        lessThanOrEqualTo: loadingContainer.trailingAnchor,
        constant: -28
      ),
    ])
  }

  private func configureListController() {
    addChild(listController)
    listController.view.translatesAutoresizingMaskIntoConstraints = false
    listController.view.isHidden = true
    contentContainer.addSubview(listController.view)
    NSLayoutConstraint.activate([
      listController.view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
      listController.view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
      listController.view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
      listController.view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
    ])
    listController.didMove(toParent: self)

    listController.onSelectEntry = { [weak self] entry in
      self?.handleSelectEntry(entry)
    }
    listController.onOpenQuark = { [weak self] in
      self?.openQuarkApp()
    }
    listController.onUserActivity = { [weak self] in
      self?.resetIdleTimer()
    }
  }

  // MARK: - Actions

  @objc private func handleCancelTapped() {
    cancelRequest(code: .userCanceled)
  }

  @objc private func handlePrimaryButtonTapped() {
    switch primaryAction {
    case .biometricUnlock:
      triggerBiometricUnlock()
    case .openQuark:
      openQuarkApp()
    case .none:
      break
    }
  }

  @objc private func handleSecondaryButtonTapped() {
    openQuarkApp()
  }
}
