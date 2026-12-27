import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// How every `FlutterSecureStorage` in the app stores its items on macOS: in
/// the login keychain, which encrypts them with the Mac account's password and
/// lets only the app that wrote an item read it without asking.
///
/// The plugin's default, the data protection keychain, needs an entitlement
/// only a provisioning profile grants. The app is signed without one until its
/// store release (#5680), and there every read and write fails with
/// `errSecMissingEntitlement`.
const MacOsOptions macKeychain = MacOsOptions(
  accessibility: KeychainAccessibility.first_unlock_this_device,
  usesDataProtectionKeychain: false,
);
