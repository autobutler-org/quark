/// Models for folder backup from a computer (#5574): the settings, one file a
/// scan found, the record of what the Quark holds, what was passed over and
/// why, and how a run went. `docs/design/computer-backup.md` is the design.
library;

/// One folder the person chose to back up.
class ComputerBackupFolder {
  /// Creates a folder.
  const ComputerBackupFolder({
    required this.path,
    required this.name,
    this.confirmed = false,
  });

  /// Reads what [toJson] wrote, or null when [json] is not a folder.
  static ComputerBackupFolder? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final path = json['path'];
    final name = json['name'];
    if (path is! String || path.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    return ComputerBackupFolder(
      path: path,
      name: name,
      confirmed: json['confirmed'] == true,
    );
  }

  /// Where the folder is on the computer, with every link resolved.
  final String path;

  /// The folder's name on the Quark, fixed when it is added.
  final String name;

  /// Whether the person has seen how much this folder copies and agreed.
  /// Nothing is sent from a folder before that.
  final bool confirmed;

  /// A copy with [confirmed] replaced.
  ComputerBackupFolder withConfirmed(bool confirmed) =>
      ComputerBackupFolder(path: path, name: name, confirmed: confirmed);

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'confirmed': confirmed,
  };
}

/// What the person chose under Settings > This device > Back up folders from
/// this computer, kept on the computer for one Quark and one account.
class ComputerBackupSettings {
  /// Creates the settings. The defaults are a backup that is off.
  const ComputerBackupSettings({
    this.enabled = false,
    this.serial,
    this.computerName = '',
    this.folders = const [],
    this.folderNames = const {},
    this.claimed,
    this.leftOutOfPhotos = const {},
  });

  /// Reads what [toJson] wrote. Anything missing or mistyped takes its
  /// default.
  factory ComputerBackupSettings.fromJson(Map<String, dynamic> json) {
    final serial = json['serial'];
    final computerName = json['computerName'];
    final folders = json['folders'];
    final folderNames = json['folderNames'];
    final claimed = json['claimed'];
    final leftOutOfPhotos = json['leftOutOfPhotos'];
    return ComputerBackupSettings(
      enabled: json['enabled'] == true,
      serial: serial is String ? serial : null,
      computerName: computerName is String ? computerName : '',
      folders: [
        if (folders is List)
          for (final folder in folders) ?ComputerBackupFolder.fromJson(folder),
      ],
      folderNames: {
        if (folderNames is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in folderNames.entries)
            if (value is String) key: value,
      },
      claimed: claimed is String ? claimed : null,
      leftOutOfPhotos: {
        if (leftOutOfPhotos is List)
          for (final serial in leftOutOfPhotos)
            if (serial is String) serial,
      },
    );
  }

  /// Whether backup is on. Off on a new install.
  final bool enabled;

  /// The storage device the backup goes to: `''` for built-in storage, null
  /// before one is chosen.
  final String? serial;

  /// The folder this computer backs up to, under `Computer backup`.
  final String computerName;

  /// The folders being backed up, in the order they were added.
  final List<ComputerBackupFolder> folders;

  /// The name on the Quark every folder ever added took, by its path. A
  /// folder removed and added again takes its old name, and no other folder
  /// is given it.
  final Map<String, String> folderNames;

  /// The computer folder on the Quark known to be this computer's, as
  /// [claimOf] names it. A folder that was already there needs the person's
  /// word first.
  final String? claimed;

  /// The devices whose `Computer backup` folder was added to **Folders in
  /// Photos**. It is added once, so a person who removes it is not overruled.
  final Set<String> leftOutOfPhotos;

  /// The value of [claimed] for the folder [root] on the device [serial].
  static String claimOf(String serial, String root) => '$serial|$root';

  /// A copy with the given fields replaced.
  ComputerBackupSettings copyWith({
    bool? enabled,
    String? serial,
    String? computerName,
    List<ComputerBackupFolder>? folders,
    Map<String, String>? folderNames,
    String? claimed,
    Set<String>? leftOutOfPhotos,
  }) => ComputerBackupSettings(
    enabled: enabled ?? this.enabled,
    serial: serial ?? this.serial,
    computerName: computerName ?? this.computerName,
    folders: folders ?? this.folders,
    folderNames: folderNames ?? this.folderNames,
    claimed: claimed ?? this.claimed,
    leftOutOfPhotos: leftOutOfPhotos ?? this.leftOutOfPhotos,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'serial': ?serial,
    'computerName': computerName,
    'folders': [for (final folder in folders) folder.toJson()],
    'folderNames': folderNames,
    'claimed': ?claimed,
    'leftOutOfPhotos': leftOutOfPhotos.toList(),
  };
}

/// Why a folder can't be added.
enum ComputerFolderRefusal {
  /// It is not there, or is not a folder.
  missing,

  /// The person's whole home folder, or one that holds it.
  home,

  /// A folder of the system's, or the whole computer.
  system,

  /// A hidden folder, or one inside a hidden folder: settings, keys, caches.
  hidden,

  /// Already added, inside one already added, or holding one.
  overlaps,

  /// Where a Quark on this computer keeps its own data.
  quarkData,

  /// A network drive, which may be the Quark itself.
  networkDrive,
}

/// Why a file or folder was not copied.
enum ComputerBackupSkip {
  /// A folder that a tool makes again, such as `node_modules`. Counted.
  rebuildable(listed: false),

  /// A link, which is never followed. Counted.
  link(listed: false),

  /// An empty file. Counted.
  empty(listed: false),

  /// A network drive mounted inside an added folder. Counted.
  networkDrive(listed: false),

  /// Over `ComputerBackupConfig.maxFileBytes`. Listed by name.
  tooLarge(listed: true),

  /// Could not be opened. Listed by name and tried again by the next run.
  unreadable(listed: true),

  /// Changed while it was being sent. Listed, and tried again.
  changed(listed: true),

  /// The Quark did not accept it. Listed, and tried again.
  refused(listed: true),

  /// Its upload was canceled from the Jobs page. Listed, and tried again.
  canceled(listed: true);

  const ComputerBackupSkip({required this.listed});

  /// Whether each one is listed by name rather than only counted.
  final bool listed;
}

/// One thing that was not copied, by name.
class ComputerBackupSkipped {
  /// Creates one.
  const ComputerBackupSkipped({required this.path, required this.reason});

  /// Reads what [toJson] wrote, or null when [json] is not one.
  static ComputerBackupSkipped? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final path = json['path'];
    final reason = ComputerBackupSkip.values.asNameMap()[json['reason']];
    return path is String && reason != null
        ? ComputerBackupSkipped(path: path, reason: reason)
        : null;
  }

  /// Where it is on the computer.
  final String path;

  /// Why it was not copied.
  final ComputerBackupSkip reason;

  /// The stored form.
  Map<String, dynamic> toJson() => {'path': path, 'reason': reason.name};
}

/// Everything a scan or a run did not copy: how many for each reason, and
/// the first `ComputerBackupConfig.maxListedSkips` that are listed by name.
class ComputerBackupSkips {
  /// How many, by reason.
  final Map<ComputerBackupSkip, int> counts = {};

  /// The ones listed by name.
  final List<ComputerBackupSkipped> listed = [];

  /// Counts [path], and lists it when its reason is one that is listed and
  /// fewer than [limit] are.
  void add(String path, ComputerBackupSkip reason, {required int limit}) {
    counts[reason] = (counts[reason] ?? 0) + 1;
    if (reason.listed && listed.length < limit) {
      listed.add(ComputerBackupSkipped(path: path, reason: reason));
    }
  }
}

/// One file a scan found, not opened yet.
class ComputerFile {
  /// Creates a file.
  const ComputerFile({
    required this.folder,
    required this.relativePath,
    required this.size,
    required this.modified,
  });

  /// The path of the added folder it is in.
  final String folder;

  /// Where it is inside [folder], with `/` between names.
  final String relativePath;

  /// Its size in bytes.
  final int size;

  /// When it last changed, in microseconds since 1970.
  final int modified;

  /// Where it is on the computer.
  String get path => '$folder/$relativePath';
}

/// Whether an added folder could be read.
enum ComputerFolderState {
  /// It was read.
  read,

  /// It is not there, such as one on a drive that is not plugged in.
  missing,

  /// It could not be opened.
  unreadable,
}

/// What a scan found in one added folder.
class ComputerFolderScan {
  /// Creates a result.
  const ComputerFolderScan({
    required this.path,
    required this.state,
    this.leftOut = 0,
    this.unreadable = const {},
  });

  /// The added folder.
  final String path;

  /// Whether it could be read.
  final ComputerFolderState state;

  /// How many files were over the limit for one computer.
  final int leftOut;

  /// The files and folders inside it, relative to it, that could not be
  /// opened.
  final Set<String> unreadable;

  /// Whether a recorded file at [relativePath] that the scan did not find is
  /// really gone. A folder that was missing, unreadable or not read to the
  /// end says nothing about its files.
  bool provesGone(String relativePath) =>
      state == ComputerFolderState.read &&
      leftOut == 0 &&
      !unreadable.any(
        (path) => relativePath == path || relativePath.startsWith('$path/'),
      );
}

/// What a scan of every added folder found.
class ComputerBackupScan {
  /// Creates a result.
  const ComputerBackupScan({
    required this.files,
    required this.folders,
    required this.skips,
  });

  /// The files to back up, at most `ComputerBackupConfig.maxFiles`.
  final List<ComputerFile> files;

  /// How each added folder went, in the order asked for.
  final List<ComputerFolderScan> folders;

  /// What was passed over.
  final ComputerBackupSkips skips;
}

/// The record that the Quark holds one file as it was when it was sent.
class ComputerBackupEntry {
  /// Creates an entry.
  const ComputerBackupEntry({
    required this.folder,
    required this.relativePath,
    required this.size,
    required this.modified,
    required this.sha256,
    required this.quarkPath,
    required this.serial,
    this.dated = false,
  });

  /// Reads what [toJson] wrote, or null when [json] is not an entry.
  static ComputerBackupEntry? fromJson(Map<String, dynamic> json) {
    final folder = json['folder'];
    final relativePath = json['path'];
    final size = json['size'];
    final modified = json['modified'];
    final sha256 = json['sha256'];
    final quarkPath = json['on'];
    final serial = json['serial'];
    if (folder is! String ||
        relativePath is! String ||
        size is! int ||
        modified is! int ||
        sha256 is! String ||
        quarkPath is! String) {
      return null;
    }
    return ComputerBackupEntry(
      folder: folder,
      relativePath: relativePath,
      size: size,
      modified: modified,
      sha256: sha256,
      quarkPath: quarkPath,
      serial: serial is String ? serial : '',
      dated: json['dated'] == true,
    );
  }

  /// The path of the added folder it is in.
  final String folder;

  /// Where it is inside [folder].
  final String relativePath;

  /// Its size in bytes when it was sent.
  final int size;

  /// When it had last changed, in microseconds since 1970.
  final int modified;

  /// Its SHA-256, lowercase hex: the copy the Quark was sent last.
  final String sha256;

  /// Where the Quark put it, relative to its files.
  final String quarkPath;

  /// The storage device it is on, `''` for built-in storage.
  final String serial;

  /// Whether the Quark's copy was given the file's own modified date.
  final bool dated;

  /// Whether [file] still has the size and time this entry was made from.
  bool matches(ComputerFile file) =>
      size == file.size && modified == file.modified;

  /// A copy with the given fields replaced.
  ComputerBackupEntry copyWith({
    String? folder,
    String? relativePath,
    int? modified,
    String? quarkPath,
    String? serial,
    bool? dated,
  }) => ComputerBackupEntry(
    folder: folder ?? this.folder,
    relativePath: relativePath ?? this.relativePath,
    size: size,
    modified: modified ?? this.modified,
    sha256: sha256,
    quarkPath: quarkPath ?? this.quarkPath,
    serial: serial ?? this.serial,
    dated: dated ?? this.dated,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'folder': folder,
    'path': relativePath,
    'size': size,
    'modified': modified,
    'sha256': sha256,
    'on': quarkPath,
    if (serial.isNotEmpty) 'serial': serial,
    if (dated) 'dated': true,
  };
}

/// How a run through every added folder ended.
class ComputerBackupRun {
  /// Creates a run.
  const ComputerBackupRun({
    required this.at,
    required this.finished,
    required this.total,
    required this.backedUp,
    this.counts = const {},
    this.listed = const [],
  });

  /// Reads what [toJson] wrote, or null when [json] is not a run.
  static ComputerBackupRun? fromJson(Map<String, dynamic> json) {
    final at = json['at'];
    final total = json['total'];
    final backedUp = json['backedUp'];
    final counts = json['counts'];
    final listed = json['listed'];
    if (at is! int || total is! int || backedUp is! int) return null;
    final reasons = ComputerBackupSkip.values.asNameMap();
    return ComputerBackupRun(
      at: DateTime.fromMillisecondsSinceEpoch(at),
      finished: json['finished'] == true,
      total: total,
      backedUp: backedUp,
      counts: {
        if (counts is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in counts.entries)
            if (value is int) ?reasons[key]: value,
      },
      listed: [
        if (listed is List)
          for (final item in listed) ?ComputerBackupSkipped.fromJson(item),
      ],
    );
  }

  /// The `kind` of a stored run.
  static const String kind = 'run';

  /// When it ended.
  final DateTime at;

  /// Whether it got through every file, copied or passed over.
  final bool finished;

  /// How many files there were to back up.
  final int total;

  /// How many of them the Quark holds.
  final int backedUp;

  /// How many were passed over, by reason.
  final Map<ComputerBackupSkip, int> counts;

  /// The files listed by name.
  final List<ComputerBackupSkipped> listed;

  /// How many files the person would expect on the Quark that are not: every
  /// reason that is listed by name.
  int get notCopied => counts.entries.fold(
    0,
    (sum, entry) => entry.key.listed ? sum + entry.value : sum,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'at': at.millisecondsSinceEpoch,
    'finished': finished,
    'total': total,
    'backedUp': backedUp,
    'counts': {for (final e in counts.entries) e.key.name: e.value},
    'listed': [for (final skipped in listed) skipped.toJson()],
  };
}

/// What a copy would take, shown before the first one from a folder.
class ComputerBackupEstimate {
  /// Creates an estimate.
  const ComputerBackupEstimate({
    required this.files,
    required this.bytes,
    required this.folders,
    this.freeBytes,
    this.fits = true,
  });

  /// How many files would be sent.
  final int files;

  /// Their size together.
  final int bytes;

  /// The paths of the folders that were counted, which agreeing covers.
  final Set<String> folders;

  /// The free space on the Quark's drive, null when the Quark did not say.
  final int? freeBytes;

  /// Whether they fit and leave the drive the room a run never uses.
  final bool fits;
}

/// What a backup is doing, or what stopped it.
enum ComputerBackupPhase {
  /// Nothing has run since the app opened.
  idle,

  /// Reading which files the folders hold.
  counting,

  /// Sending files.
  running,

  /// The last run got through every file.
  finished,

  /// The person stopped it.
  stopped,

  /// The Quark could not be reached.
  interrupted,

  /// The Quark's drive has too little free space.
  quarkFull,

  /// The chosen storage device is not connected or not enabled.
  needsDevice,

  /// Waits for the person to agree to [ComputerBackupStatus.estimate].
  confirmCopy,

  /// Waits for the person to say whether a folder already on the Quark under
  /// this computer's name is this computer's.
  nameTaken,

  /// The computer's whole folder is gone from the Quark. Waits for the
  /// person to say whether to back everything up again.
  copyMissing,
}

/// Where a backup stands.
class ComputerBackupStatus {
  /// Creates a status.
  const ComputerBackupStatus({
    this.phase = ComputerBackupPhase.idle,
    this.total = 0,
    this.backedUp = 0,
    this.estimate,
    this.lastRun,
  });

  /// What it is doing, or what stopped it.
  final ComputerBackupPhase phase;

  /// How many files the folders hold to back up.
  final int total;

  /// How many of them the Quark holds.
  final int backedUp;

  /// What a first copy would take, in [ComputerBackupPhase.confirmCopy].
  final ComputerBackupEstimate? estimate;

  /// How the last run ended, null before one has.
  final ComputerBackupRun? lastRun;

  /// Whether a run is going.
  bool get isBusy =>
      phase == ComputerBackupPhase.counting ||
      phase == ComputerBackupPhase.running;
}
