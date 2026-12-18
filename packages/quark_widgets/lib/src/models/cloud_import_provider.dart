import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show IconData;
import 'package:quark_icons/quark_icons.dart';

/// Supported cloud providers for the guided cloud import wizard (#904).
enum CloudImportProviderId {
  /// Google Takeout exports (especially Google Photos with JSON sidecars).
  googleTakeout,

  /// Apple iCloud Data & Privacy / iCloud Photos downloads.
  appleICloud,

  /// Amazon Photos exports.
  amazonPhotos,

  /// Microsoft OneDrive exports.
  oneDrive,

  /// Dropbox data exports.
  dropbox,

  /// Any other `.zip` archive from another service or backup.
  otherZip,
}

/// Static metadata, export instructions, and handling disclosures for one
/// cloud provider in `QuarkCloudImportWizard` (#904).
///
/// The package owns this immutable catalog so both the app and the widget
/// gallery render the exact same copy and provider list without importing app
/// services.
@immutable
class CloudImportProvider {
  /// Creates a cloud provider definition.
  const CloudImportProvider({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.defaultFolderPrefix,
    required this.steps,
    required this.cleanupDisclosure,
    this.exportUrl,
    this.exportLinkLabel,
    this.multiZipTip,
  });

  /// Stable provider identifier.
  final CloudImportProviderId id;

  /// Human-readable provider name shown on the card and headers.
  final String title;

  /// Short description of the data typically exported by this provider.
  final String subtitle;

  /// Icon from [QuarkIcons] representing this provider.
  final IconData icon;

  /// Default prefix used to build the dated destination folder name, e.g.
  /// `Google Takeout 2026-12-17`.
  final String defaultFolderPrefix;

  /// Numbered step-by-step instructions for exporting data from this provider.
  final List<String> steps;

  /// Upfront disclosure shown before **Start import** describing how Quark
  /// cleans up, deduplicates, or organizes this provider's archives.
  final String cleanupDisclosure;

  /// External URL where the user requests their data export, or null for
  /// generic archives.
  final String? exportUrl;

  /// Label for the button that opens [exportUrl], or null when [exportUrl] is
  /// null.
  final String? exportLinkLabel;

  /// Optional tip or warning about multi-zip exports for this provider.
  final String? multiZipTip;

  /// Every built-in provider in display order.
  static const List<CloudImportProvider> builtIn = [
    CloudImportProvider(
      id: CloudImportProviderId.googleTakeout,
      title: 'Google Takeout',
      subtitle: 'Photos, albums, and videos from Google Photos',
      icon: QuarkIcons.photo_library,
      defaultFolderPrefix: 'Google Takeout',
      exportUrl: 'https://takeout.google.com',
      exportLinkLabel: 'Open Google Takeout',
      steps: [
        'Sign in at takeout.google.com and tap Deselect all.',
        'Scroll down and check Google Photos (and any other data you want).',
        'Tap Next step, choose Send download link via email, select .zip format, and pick a file size (2 GB or 10 GB is easiest to upload).',
        'Tap Create export and wait for Google to email your download links.',
        'Download all parts of the export to this device without unzipping them.',
      ],
      multiZipTip:
          'Large Google Photos libraries are split across multiple files '
          '(takeout-…-001.zip, -002.zip, and so on). Select and upload every '
          'part together so Quark can match albums and sidecar dates across '
          'all archives.',
      cleanupDisclosure:
          'Quark reads each photo\'s original capture date (photoTakenTime) '
          'from Google\'s JSON sidecars, strips the sidecar files so they do '
          'not clutter your library, deduplicates photos across multi-zip '
          'exports, and recreates your Google Photos albums.',
    ),
    CloudImportProvider(
      id: CloudImportProviderId.appleICloud,
      title: 'Apple iCloud',
      subtitle: 'Photos, Live Photos, HEIC originals, and iCloud Drive',
      icon: QuarkIcons.cloud,
      defaultFolderPrefix: 'Apple iCloud',
      exportUrl: 'https://privacy.apple.com',
      exportLinkLabel: 'Open Apple Data & Privacy',
      steps: [
        'Sign in at privacy.apple.com with your Apple Account.',
        'Choose Request a copy of your data.',
        'Select iCloud Photos and iCloud Drive (or other items you want to bring over), then tap Continue.',
        'Choose a maximum file size and submit your request. Apple will email you when the .zip archives are ready.',
        'Download all .zip archives to this device.',
      ],
      multiZipTip:
          'If Apple splits your library into several .zip archives, select all '
          'of them in the next step so everything extracts into one folder.',
      cleanupDisclosure:
          'Quark extracts your archives into the destination folder, keeping '
          'original HEIC photos and paired Live Photos (JPG + MOV) intact and '
          'ready to browse in Photos and Files.',
    ),
    CloudImportProvider(
      id: CloudImportProviderId.amazonPhotos,
      title: 'Amazon Photos',
      subtitle: 'Photos and videos exported from Amazon Photos',
      icon: QuarkIcons.photo_album_outlined,
      defaultFolderPrefix: 'Amazon Photos',
      exportUrl: 'https://www.amazon.com/photos',
      exportLinkLabel: 'Open Amazon Photos',
      steps: [
        'Sign in at amazon.com/photos on a computer or browser.',
        'Open Albums or your library, select the folders or photos you want to move, and choose Download.',
        'Wait for Amazon Photos to prepare the .zip archive and save it to this device.',
        'Repeat for any remaining folders if you downloaded them in batches.',
      ],
      multiZipTip:
          'You can select multiple downloaded .zip batches at once; Quark '
          'extracts each archive in order into your destination folder.',
      cleanupDisclosure:
          'Quark extracts each Amazon Photos archive into your destination '
          'folder while preserving the folder layout and original photo files.',
    ),
    CloudImportProvider(
      id: CloudImportProviderId.oneDrive,
      title: 'Microsoft OneDrive',
      subtitle: 'Documents, photos, and folders from OneDrive',
      icon: QuarkIcons.cloud_sync_outlined,
      defaultFolderPrefix: 'OneDrive',
      exportUrl: 'https://onedrive.live.com',
      exportLinkLabel: 'Open Microsoft OneDrive',
      steps: [
        'Sign in at onedrive.live.com.',
        'Select the folders or files you want to move (or go to Settings > Privacy > Export to create an account export).',
        'Tap Download to save the selected items as a .zip archive on this device.',
        'For large libraries, download top-level folders as separate .zip files.',
      ],
      multiZipTip:
          'If you downloaded several folders as separate .zip files, add all '
          'of them together on the next step.',
      cleanupDisclosure:
          'Quark extracts your OneDrive archives directly into the destination '
          'folder, preserving your existing folder hierarchy and file names.',
    ),
    CloudImportProvider(
      id: CloudImportProviderId.dropbox,
      title: 'Dropbox',
      subtitle: 'Folders, documents, and media exported from Dropbox',
      icon: QuarkIcons.folder_open,
      defaultFolderPrefix: 'Dropbox',
      exportUrl: 'https://www.dropbox.com/account/general',
      exportLinkLabel: 'Open Dropbox Settings',
      steps: [
        'Sign in to Dropbox in your browser.',
        'Select the folders you want to migrate and choose Download, or request an export from Account Settings.',
        'Save the downloaded .zip archive(s) to this device.',
      ],
      multiZipTip:
          'Dropbox limits single folder downloads by size; you can download '
          'folders in multiple .zip archives and upload them all together.',
      cleanupDisclosure:
          'Quark extracts your Dropbox archives into the destination folder, '
          'keeping your original Dropbox folder structure intact.',
    ),
    CloudImportProvider(
      id: CloudImportProviderId.otherZip,
      title: 'Other .zip archive',
      subtitle: 'Import any standard .zip backup or cloud export',
      icon: QuarkIcons.archive_outlined,
      defaultFolderPrefix: 'Cloud Import',
      steps: [
        'Export or download your files as one or more .zip archives from your current cloud provider.',
        'Keep the archives compressed as .zip files on this device.',
        'Continue to the next step to pick a destination drive, upload the archives, and extract them on your Quark.',
      ],
      cleanupDisclosure:
          'Quark uploads your .zip archives and extracts them in order while '
          'preserving their folder structure. If a Google Takeout structure is '
          'detected inside a .zip, Quark automatically runs the Google Takeout '
          'importer to preserve capture dates, strip JSON sidecars, and create '
          'albums.',
    ),
  ];

  /// Returns the built-in provider matching [id].
  static CloudImportProvider byId(CloudImportProviderId id) =>
      builtIn.firstWhere((provider) => provider.id == id);
}
