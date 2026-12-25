import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/services/app_settings.dart' show normalizeHostAddress;
import 'package:quark_widgets/quark_widgets.dart';

/// Canonicalizes [host] so equivalent host strings (such as trailing slashes or
/// uppercase hostnames) share one ledger scope while distinct hosts never
/// collide (#5484).
String normalizePhoneCalendarHost(String host) {
  var normalized = normalizeHostAddress(host).trim();
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  if (normalized.isEmpty) return '';
  final parsed = Uri.tryParse(normalized);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    return normalized.toLowerCase();
  }
  return parsed
      .replace(
        scheme: parsed.scheme.toLowerCase(),
        host: parsed.host.toLowerCase(),
      )
      .toString();
}

/// Canonicalizes [accountKey] for scoping a [PhoneCalendarSyncLedger].
String normalizePhoneCalendarAccountKey(String accountKey) => accountKey.trim();

/// Deterministic collision-free storage identifier for `(host, accountKey)`.
String phoneCalendarScopeStorageId({
  required String host,
  required String accountKey,
}) {
  final normalizedHost = normalizePhoneCalendarHost(host);
  final normalizedAccount = normalizePhoneCalendarAccountKey(accountKey);
  final bytes = utf8.encode('$normalizedHost\u0000$normalizedAccount');
  return sha256.convert(bytes).toString();
}

/// Last-synced field snapshot (`base`) for one mapped calendar event, enabling
/// field-level three-way diffing and preservation of Quark-only metadata across
/// phone edits (#4890, #5484).
@immutable
class PhoneCalendarSyncSnapshot {
  /// Creates a base snapshot of a synced event.
  const PhoneCalendarSyncSnapshot({
    required this.title,
    this.location = '',
    this.notes = '',
    required this.start,
    required this.end,
    this.allDay = false,
    this.timeZone = '',
    this.repeat = CalendarRepeat.none,
    this.repeatInterval = 1,
    this.repeatWeekdays = const [],
    this.repeatMonthlyBy = CalendarMonthlyBy.date,
    this.repeatUntil,
    this.excludedStarts = const [],
    this.reminderMinutes,
    this.usesNoYearSentinel = false,
    this.projectedStartYear,
    this.people = const [],
    this.household = false,
    this.colorIndex,
    this.autoColor = true,
    this.kind = CalendarEventKind.event,
    this.isPrivate = false,
    this.owner = '',
    this.mine = true,
    this.forMe = true,
    this.updatedAt,
  });

  /// Builds a snapshot from a live Quark [CalendarEvent] and the
  /// [projectedStartYear] used on the phone when [event] uses sentinel year
  /// `1604`.
  factory PhoneCalendarSyncSnapshot.fromCalendarEvent(
    CalendarEvent event, {
    int? projectedStartYear,
  }) {
    final is1604 =
        event.allDay &&
        event.repeat == CalendarRepeat.yearly &&
        event.start.year == CalendarEventKind.noYear;
    return PhoneCalendarSyncSnapshot(
      title: event.title,
      location: event.location,
      notes: event.notes,
      start: event.start.toUtc(),
      end: event.end.toUtc(),
      allDay: event.allDay,
      timeZone: event.timeZone,
      repeat: event.repeat,
      repeatInterval: event.repeatInterval,
      repeatWeekdays: CalendarEventDraft.canonicalWeekdays(
        event.repeatWeekdays,
      ),
      repeatMonthlyBy: event.repeatMonthlyBy,
      repeatUntil: event.repeatUntil?.toUtc(),
      excludedStarts: [for (final s in event.excludedStarts) s.toUtc()],
      reminderMinutes: event.reminderMinutes,
      usesNoYearSentinel: is1604,
      projectedStartYear: is1604 ? projectedStartYear : null,
      people: List<String>.unmodifiable(event.people),
      household: event.household,
      colorIndex: event.colorIndex,
      autoColor: event.autoColor,
      kind: event.kind,
      isPrivate: event.isPrivate,
      owner: event.owner,
      mine: event.mine,
      forMe: event.forMe,
      updatedAt: event.updatedAt?.toUtc(),
    );
  }

  /// Parses a stored JSON snapshot.
  factory PhoneCalendarSyncSnapshot.fromJson(
    Map<String, dynamic> json,
  ) => PhoneCalendarSyncSnapshot(
    title: json['title'] as String? ?? '',
    location: json['location'] as String? ?? '',
    notes: json['notes'] as String? ?? '',
    start: DateTime.parse(json['start'] as String).toUtc(),
    end: DateTime.parse(json['end'] as String).toUtc(),
    allDay: json['allDay'] as bool? ?? false,
    timeZone: json['timeZone'] as String? ?? '',
    repeat: CalendarEvent.repeatFromWire(json['repeat'] as String?),
    repeatInterval: (json['repeatInterval'] as num?)?.toInt() ?? 1,
    repeatWeekdays: CalendarEventDraft.canonicalWeekdays([
      for (final raw in json['repeatWeekdays'] as List<dynamic>? ?? const [])
        (raw as num).toInt(),
    ]),
    repeatMonthlyBy:
        CalendarEvent.monthlyByFromWire(json['repeatMonthlyBy'] as String?) ??
        CalendarMonthlyBy.date,
    repeatUntil: switch (json['repeatUntil']) {
      final String raw => DateTime.parse(raw).toUtc(),
      _ => null,
    },
    excludedStarts: [
      for (final raw in json['excludedStarts'] as List<dynamic>? ?? const [])
        DateTime.parse(raw as String).toUtc(),
    ],
    reminderMinutes: (json['reminderMinutes'] as num?)?.toInt(),
    usesNoYearSentinel: json['usesNoYearSentinel'] as bool? ?? false,
    projectedStartYear: (json['projectedStartYear'] as num?)?.toInt(),
    people: [
      for (final raw in json['people'] as List<dynamic>? ?? const [])
        raw as String,
    ],
    household: json['household'] as bool? ?? false,
    colorIndex: (json['colorIndex'] as num?)?.toInt(),
    autoColor: json['autoColor'] as bool? ?? true,
    kind: CalendarEvent.kindFromWire(json['kind'] as String?),
    isPrivate: json['isPrivate'] as bool? ?? false,
    owner: json['owner'] as String? ?? '',
    mine: json['mine'] as bool? ?? true,
    forMe: json['forMe'] as bool? ?? true,
    updatedAt: switch (json['updatedAt']) {
      final String raw => DateTime.tryParse(raw)?.toUtc(),
      _ => null,
    },
  );

  final String title;
  final String location;
  final String notes;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String timeZone;
  final CalendarRepeat repeat;
  final int repeatInterval;
  final List<int> repeatWeekdays;
  final CalendarMonthlyBy repeatMonthlyBy;
  final DateTime? repeatUntil;
  final List<DateTime> excludedStarts;
  final int? reminderMinutes;
  final bool usesNoYearSentinel;
  final int? projectedStartYear;
  final List<String> people;
  final bool household;
  final int? colorIndex;
  final bool autoColor;
  final CalendarEventKind kind;
  final bool isPrivate;
  final String owner;
  final bool mine;
  final bool forMe;
  final DateTime? updatedAt;

  /// Reconstructs a [CalendarEvent] carrying this snapshot's synced fields and
  /// Quark-only metadata.
  CalendarEvent toCalendarEvent({required int id, int syncVersion = 0}) =>
      CalendarEvent(
        id: id,
        title: title,
        location: location,
        notes: notes,
        start: start,
        end: end,
        allDay: allDay,
        timeZone: timeZone,
        repeat: repeat,
        repeatInterval: repeatInterval,
        repeatWeekdays: repeatWeekdays,
        repeatMonthlyBy: repeatMonthlyBy,
        repeatUntil: repeatUntil,
        excludedStarts: excludedStarts,
        reminderMinutes: reminderMinutes,
        colorIndex: colorIndex,
        autoColor: autoColor,
        owner: owner,
        mine: mine,
        people: people,
        household: household,
        forMe: forMe,
        kind: kind,
        isPrivate: isPrivate,
        syncVersion: syncVersion,
        updatedAt: updatedAt,
      );

  /// Serializes this snapshot to JSON.
  Map<String, dynamic> toJson() => {
    'title': title,
    'location': location,
    'notes': notes,
    'start': start.toUtc().toIso8601String(),
    'end': end.toUtc().toIso8601String(),
    'allDay': allDay,
    'timeZone': timeZone,
    'repeat': repeat == CalendarRepeat.unknown ? 'none' : repeat.name,
    'repeatInterval': repeatInterval,
    'repeatWeekdays': repeatWeekdays,
    'repeatMonthlyBy': CalendarEvent.monthlyByToWire(repeatMonthlyBy),
    'repeatUntil': repeatUntil?.toUtc().toIso8601String(),
    'excludedStarts': [
      for (final s in excludedStarts) s.toUtc().toIso8601String(),
    ],
    'reminderMinutes': reminderMinutes,
    'usesNoYearSentinel': usesNoYearSentinel,
    'projectedStartYear': projectedStartYear,
    'people': people,
    'household': household,
    'colorIndex': colorIndex,
    'autoColor': autoColor,
    'kind': CalendarEvent.kindToWire(kind),
    'isPrivate': isPrivate,
    'owner': owner,
    'mine': mine,
    'forMe': forMe,
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
  };
}

/// One mapped event pair in [PhoneCalendarSyncLedger] linking a Quark household
/// event to its native event inside the phone's `Quark` calendar (#5484).
@immutable
class PhoneCalendarLedgerEntry {
  /// Creates a mapped ledger entry.
  const PhoneCalendarLedgerEntry({
    required this.quarkId,
    required this.nativeEventId,
    required this.syncVersion,
    required this.remoteFingerprint,
    required this.nativeFingerprint,
    this.isPrivate = false,
    this.clientUid,
    this.lastTitle = '',
    this.nativeModifiedAt,
    this.snapshot,
  });

  /// Parses an entry from stored JSON.
  factory PhoneCalendarLedgerEntry.fromJson(Map<String, dynamic> json) =>
      PhoneCalendarLedgerEntry(
        quarkId: (json['quarkId'] as num).toInt(),
        nativeEventId: json['nativeEventId'] as String,
        syncVersion: (json['syncVersion'] as num?)?.toInt() ?? 0,
        remoteFingerprint: json['remoteFingerprint'] as String? ?? '',
        nativeFingerprint: json['nativeFingerprint'] as String? ?? '',
        isPrivate: json['isPrivate'] as bool? ?? false,
        clientUid: json['clientUid'] as String?,
        lastTitle: json['lastTitle'] as String? ?? '',
        nativeModifiedAt: switch (json['nativeModifiedAt']) {
          final String raw => DateTime.tryParse(raw)?.toUtc(),
          _ => null,
        },
        snapshot: switch (json['snapshot']) {
          final Map<String, dynamic> raw => PhoneCalendarSyncSnapshot.fromJson(
            raw,
          ),
          _ => null,
        },
      );

  /// Quark's `calendar_events.id`.
  final int quarkId;

  /// The phone's event identifier inside the dedicated Quark container.
  final String nativeEventId;

  /// Quark's `syncVersion` at the last completed sync for this event.
  final int syncVersion;

  /// Canonical fingerprint of the synced fields on Quark at last sync.
  final String remoteFingerprint;

  /// Canonical fingerprint of the synced fields on the phone at last sync.
  final String nativeFingerprint;

  /// Whether this event was marked private (`Only I can see this`) at last
  /// sync.
  final bool isPrivate;

  /// Optional idempotency key used when this event originated on the phone.
  final String? clientUid;

  /// Last synced event title, kept for bulk-removal warnings and diagnostics.
  final String lastTitle;

  /// Last seen native `modified` timestamp on iOS, when reported.
  final DateTime? nativeModifiedAt;

  /// Full last-synced snapshot (`base`) for three-way merge and Quark metadata
  /// preservation.
  final PhoneCalendarSyncSnapshot? snapshot;

  /// Returns a copy with the specified fields updated.
  PhoneCalendarLedgerEntry copyWith({
    int? quarkId,
    String? nativeEventId,
    int? syncVersion,
    String? remoteFingerprint,
    String? nativeFingerprint,
    bool? isPrivate,
    String? clientUid,
    String? lastTitle,
    DateTime? nativeModifiedAt,
    PhoneCalendarSyncSnapshot? snapshot,
  }) => PhoneCalendarLedgerEntry(
    quarkId: quarkId ?? this.quarkId,
    nativeEventId: nativeEventId ?? this.nativeEventId,
    syncVersion: syncVersion ?? this.syncVersion,
    remoteFingerprint: remoteFingerprint ?? this.remoteFingerprint,
    nativeFingerprint: nativeFingerprint ?? this.nativeFingerprint,
    isPrivate: isPrivate ?? this.isPrivate,
    clientUid: clientUid ?? this.clientUid,
    lastTitle: lastTitle ?? this.lastTitle,
    nativeModifiedAt: nativeModifiedAt ?? this.nativeModifiedAt,
    snapshot: snapshot ?? this.snapshot,
  );

  /// Serializes this entry to JSON.
  Map<String, dynamic> toJson() => {
    'quarkId': quarkId,
    'nativeEventId': nativeEventId,
    'syncVersion': syncVersion,
    'remoteFingerprint': remoteFingerprint,
    'nativeFingerprint': nativeFingerprint,
    'isPrivate': isPrivate,
    'clientUid': ?clientUid,
    'lastTitle': lastTitle,
    'nativeModifiedAt': ?nativeModifiedAt?.toUtc().toIso8601String(),
    'snapshot': ?snapshot?.toJson(),
  };
}

/// One event held back by the bulk-wipe circuit breaker when a mass native
/// deletion is detected while the container still exists (#5484).
@immutable
class PendingBulkRemovedItem {
  /// Creates a pending bulk-removed item record.
  const PendingBulkRemovedItem({
    required this.quarkId,
    required this.nativeEventId,
    required this.syncVersion,
    this.lastTitle = '',
    this.isPrivate = false,
  });

  /// Parses from JSON.
  factory PendingBulkRemovedItem.fromJson(Map<String, dynamic> json) =>
      PendingBulkRemovedItem(
        quarkId: (json['quarkId'] as num).toInt(),
        nativeEventId: json['nativeEventId'] as String? ?? '',
        syncVersion: (json['syncVersion'] as num?)?.toInt() ?? 0,
        lastTitle: json['lastTitle'] as String? ?? '',
        isPrivate: json['isPrivate'] as bool? ?? false,
      );

  final int quarkId;
  final String nativeEventId;
  final int syncVersion;
  final String lastTitle;
  final bool isPrivate;

  Map<String, dynamic> toJson() => {
    'quarkId': quarkId,
    'nativeEventId': nativeEventId,
    'syncVersion': syncVersion,
    'lastTitle': lastTitle,
    'isPrivate': isPrivate,
  };
}

/// Circuit-breaker state recorded when `> 5` and `>= 50%` of mapped native
/// events disappear in a single sync pass while the native container still
/// exists (#5484).
@immutable
class PendingBulkRemoval {
  /// Creates a pending bulk-removal prompt state.
  const PendingBulkRemoval({required this.detectedAt, required this.items});

  /// Parses from JSON.
  factory PendingBulkRemoval.fromJson(Map<String, dynamic> json) =>
      PendingBulkRemoval(
        detectedAt: DateTime.parse(json['detectedAt'] as String).toUtc(),
        items: [
          for (final raw in json['items'] as List<dynamic>? ?? const [])
            PendingBulkRemovedItem.fromJson(raw as Map<String, dynamic>),
        ],
      );

  /// When the bulk disappearance was detected, in UTC.
  final DateTime detectedAt;

  /// The events held back from Quark deletion until the user chooses
  /// **Delete from Quark** or **Restore to phone**.
  final List<PendingBulkRemovedItem> items;

  /// Number of events held back.
  int get count => items.length;

  /// Set of held-back Quark event IDs.
  Set<int> get quarkIds => {for (final item in items) item.quarkId};

  Map<String, dynamic> toJson() => {
    'detectedAt': detectedAt.toUtc().toIso8601String(),
    'items': [for (final item in items) item.toJson()],
  };
}

/// A native phone event whose recurrence rule cannot be represented in Quark
/// yet, kept untouched on the phone and reported quietly in Sync (#4890, #5484).
@immutable
class PhoneCalendarSkippedEvent {
  /// Creates a skipped native event summary.
  const PhoneCalendarSkippedEvent({
    required this.nativeEventId,
    required this.title,
    required this.start,
    this.allDay = false,
  });

  /// Parses from JSON.
  factory PhoneCalendarSkippedEvent.fromJson(Map<String, dynamic> json) =>
      PhoneCalendarSkippedEvent(
        nativeEventId: json['nativeEventId'] as String? ?? '',
        title: json['title'] as String? ?? '',
        start: DateTime.parse(json['start'] as String).toUtc(),
        allDay: json['allDay'] as bool? ?? false,
      );

  final String nativeEventId;
  final String title;
  final DateTime start;
  final bool allDay;

  Map<String, dynamic> toJson() => {
    'nativeEventId': nativeEventId,
    'title': title,
    'start': start.toUtc().toIso8601String(),
    'allDay': allDay,
  };
}

/// Per-`(normalizedHost, accountKey)` local sync ledger for two-way phone
/// calendar sync (#4890, #5484).
///
/// Multiple hosts and multiple accounts on the same phone each hold an
/// isolated ledger and can never overwrite or read each other's mappings.
@immutable
class PhoneCalendarSyncLedger {
  /// Creates a ledger scoped to `(host, accountKey)`.
  ///
  /// [includeHouseholdEvents] defaults to `true`. [includePrivateEvents]
  /// defaults to `false` when [isCloudContainer] is `true` (e.g. iCloud) and
  /// `true` when local, and [effectiveIncludePrivateEvents] enforces that a
  /// cloud container never syncs private events unless [cloudPrivateOptIn] was
  /// explicitly granted.
  factory PhoneCalendarSyncLedger({
    required String host,
    required String accountKey,
    bool enabled = false,
    String? containerId,
    String? containerAccountType,
    String? containerAccountName,
    bool isCloudContainer = false,
    bool includeHouseholdEvents = true,
    bool? includePrivateEvents,
    bool cloudPrivateOptIn = false,
    String? sinceCursor,
    int lastSyncVersion = 0,
    DateTime? lastSyncedAt,
    PendingBulkRemoval? pendingBulkRemoval,
    List<PhoneCalendarSkippedEvent> skippedNativeEvents = const [],
    int lastConflictCopiesCreated = 0,
    Iterable<PhoneCalendarLedgerEntry> entries = const [],
  }) {
    final resolvedPrivate =
        includePrivateEvents ?? (isCloudContainer ? false : true);
    final byQuarkId = <int, PhoneCalendarLedgerEntry>{
      for (final entry in entries) entry.quarkId: entry,
    };
    return PhoneCalendarSyncLedger._(
      normalizedHost: normalizePhoneCalendarHost(host),
      accountKey: normalizePhoneCalendarAccountKey(accountKey),
      enabled: enabled,
      containerId: containerId,
      containerAccountType: containerAccountType,
      containerAccountName: containerAccountName,
      isCloudContainer: isCloudContainer,
      includeHouseholdEvents: includeHouseholdEvents,
      includePrivateEvents: isCloudContainer && !cloudPrivateOptIn
          ? false
          : resolvedPrivate,
      cloudPrivateOptIn: cloudPrivateOptIn,
      sinceCursor: sinceCursor,
      lastSyncVersion: lastSyncVersion,
      lastSyncedAt: lastSyncedAt?.toUtc(),
      pendingBulkRemoval: pendingBulkRemoval,
      skippedNativeEvents: List<PhoneCalendarSkippedEvent>.unmodifiable(
        skippedNativeEvents,
      ),
      lastConflictCopiesCreated: lastConflictCopiesCreated,
      entriesByQuarkId: Map<int, PhoneCalendarLedgerEntry>.unmodifiable(
        byQuarkId,
      ),
    );
  }

  const PhoneCalendarSyncLedger._({
    required this.normalizedHost,
    required this.accountKey,
    required this.enabled,
    required this.containerId,
    required this.containerAccountType,
    required this.containerAccountName,
    required this.isCloudContainer,
    required this.includeHouseholdEvents,
    required this.includePrivateEvents,
    required this.cloudPrivateOptIn,
    required this.sinceCursor,
    required this.lastSyncVersion,
    required this.lastSyncedAt,
    required this.pendingBulkRemoval,
    required this.skippedNativeEvents,
    required this.lastConflictCopiesCreated,
    required this.entriesByQuarkId,
  });

  /// Parses a stored ledger from JSON.
  factory PhoneCalendarSyncLedger.fromJson(Map<String, dynamic> json) {
    final isCloud = json['isCloudContainer'] as bool? ?? false;
    final optIn = json['cloudPrivateOptIn'] as bool? ?? false;
    return PhoneCalendarSyncLedger(
      host: json['normalizedHost'] as String? ?? '',
      accountKey: json['accountKey'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? false,
      containerId: json['containerId'] as String?,
      containerAccountType: json['containerAccountType'] as String?,
      containerAccountName: json['containerAccountName'] as String?,
      isCloudContainer: isCloud,
      includeHouseholdEvents: json['includeHouseholdEvents'] as bool? ?? true,
      includePrivateEvents: json['includePrivateEvents'] as bool?,
      cloudPrivateOptIn: optIn,
      sinceCursor: json['sinceCursor'] as String?,
      lastSyncVersion: (json['lastSyncVersion'] as num?)?.toInt() ?? 0,
      lastSyncedAt: switch (json['lastSyncedAt']) {
        final String raw => DateTime.tryParse(raw)?.toUtc(),
        _ => null,
      },
      pendingBulkRemoval: switch (json['pendingBulkRemoval']) {
        final Map<String, dynamic> raw => PendingBulkRemoval.fromJson(raw),
        _ => null,
      },
      skippedNativeEvents: [
        for (final raw
            in json['skippedNativeEvents'] as List<dynamic>? ?? const [])
          PhoneCalendarSkippedEvent.fromJson(raw as Map<String, dynamic>),
      ],
      lastConflictCopiesCreated:
          (json['lastConflictCopiesCreated'] as num?)?.toInt() ?? 0,
      entries: [
        for (final raw in json['entries'] as List<dynamic>? ?? const [])
          PhoneCalendarLedgerEntry.fromJson(raw as Map<String, dynamic>),
      ],
    );
  }

  /// Normalized Quark host address.
  final String normalizedHost;

  /// Scoped account identifier on [normalizedHost].
  final String accountKey;

  /// Whether two-way phone calendar sync is enabled for `(normalizedHost, accountKey)`.
  final bool enabled;

  /// Native calendar container identifier created on the phone.
  final String? containerId;

  /// Native account type reported or associated with [containerId] (for example
  /// `LOCAL` or `iCloud`).
  final String? containerAccountType;

  /// Native account name associated with [containerId].
  final String? containerAccountName;

  /// True when [containerId] is backed by a cloud store such as iCloud.
  final bool isCloudContainer;

  /// Whether household events for other members are synced onto this phone.
  final bool includeHouseholdEvents;

  /// Whether the user wants private events (`Only I can see this`) synced onto
  /// this phone. Always `false` on a cloud container unless
  /// [cloudPrivateOptIn] is also `true`.
  final bool includePrivateEvents;

  /// Explicit user opt-in acknowledging that [containerId] syncs through a
  /// cloud calendar store (such as iCloud) when enabling private-event sync.
  final bool cloudPrivateOptIn;

  /// Effective private-event sync permission after enforcing the cloud guard.
  bool get effectiveIncludePrivateEvents => isCloudContainer
      ? (cloudPrivateOptIn && includePrivateEvents)
      : includePrivateEvents;

  /// Opaque cursor returned by the last `GET /api/v0/calendar/sync` call.
  final String? sinceCursor;

  /// Highest `syncVersion` observed from Quark as of the last sync pass.
  final int lastSyncVersion;

  /// Timestamp of the last completed sync pass, in UTC.
  final DateTime? lastSyncedAt;

  /// Active bulk-removal circuit-breaker state waiting for user confirmation,
  /// or null when none is pending.
  final PendingBulkRemoval? pendingBulkRemoval;

  /// Native phone events skipped on the last sync pass due to unsupported
  /// recurrence rules.
  final List<PhoneCalendarSkippedEvent> skippedNativeEvents;

  /// Count of conflict copies created during the most recent sync pass that
  /// resolved a core conflict, or 0.
  final int lastConflictCopiesCreated;

  /// Mapped event entries indexed by Quark event ID.
  final Map<int, PhoneCalendarLedgerEntry> entriesByQuarkId;

  /// Every mapped event entry in deterministic `quarkId` order.
  List<PhoneCalendarLedgerEntry> get entries {
    final list = entriesByQuarkId.values.toList()
      ..sort((a, b) => a.quarkId.compareTo(b.quarkId));
    return list;
  }

  /// Finds the entry mapped to [nativeEventId], or null when unmapped.
  PhoneCalendarLedgerEntry? entryByNativeId(String? nativeEventId) {
    if (nativeEventId == null || nativeEventId.isEmpty) return null;
    for (final entry in entriesByQuarkId.values) {
      if (entry.nativeEventId == nativeEventId) return entry;
    }
    return null;
  }

  /// Deterministic storage ID for this ledger's `(normalizedHost, accountKey)`.
  String get storageId =>
      phoneCalendarScopeStorageId(host: normalizedHost, accountKey: accountKey);

  /// Returns a copy with updated fields.
  PhoneCalendarSyncLedger copyWith({
    bool? enabled,
    String? containerId,
    bool clearContainer = false,
    String? containerAccountType,
    String? containerAccountName,
    bool? isCloudContainer,
    bool? includeHouseholdEvents,
    bool? includePrivateEvents,
    bool? cloudPrivateOptIn,
    String? sinceCursor,
    bool clearCursor = false,
    int? lastSyncVersion,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    PendingBulkRemoval? pendingBulkRemoval,
    bool clearPendingBulkRemoval = false,
    List<PhoneCalendarSkippedEvent>? skippedNativeEvents,
    int? lastConflictCopiesCreated,
    Iterable<PhoneCalendarLedgerEntry>? entries,
  }) {
    final nextCloud = isCloudContainer ?? this.isCloudContainer;
    final nextOptIn = cloudPrivateOptIn ?? this.cloudPrivateOptIn;
    final requestedPrivate = includePrivateEvents ?? this.includePrivateEvents;
    return PhoneCalendarSyncLedger(
      host: normalizedHost,
      accountKey: accountKey,
      enabled: enabled ?? this.enabled,
      containerId: clearContainer ? null : (containerId ?? this.containerId),
      containerAccountType: clearContainer
          ? null
          : (containerAccountType ?? this.containerAccountType),
      containerAccountName: clearContainer
          ? null
          : (containerAccountName ?? this.containerAccountName),
      isCloudContainer: clearContainer ? false : nextCloud,
      includeHouseholdEvents:
          includeHouseholdEvents ?? this.includeHouseholdEvents,
      includePrivateEvents: nextCloud && !nextOptIn ? false : requestedPrivate,
      cloudPrivateOptIn: clearContainer ? false : nextOptIn,
      sinceCursor: clearCursor ? null : (sinceCursor ?? this.sinceCursor),
      lastSyncVersion: lastSyncVersion ?? this.lastSyncVersion,
      lastSyncedAt: clearLastSyncedAt
          ? null
          : (lastSyncedAt ?? this.lastSyncedAt),
      pendingBulkRemoval: clearPendingBulkRemoval
          ? null
          : (pendingBulkRemoval ?? this.pendingBulkRemoval),
      skippedNativeEvents: skippedNativeEvents ?? this.skippedNativeEvents,
      lastConflictCopiesCreated:
          lastConflictCopiesCreated ?? this.lastConflictCopiesCreated,
      entries: entries ?? entriesByQuarkId.values,
    );
  }

  /// Serializes this ledger to JSON.
  Map<String, dynamic> toJson() => {
    'version': 1,
    'normalizedHost': normalizedHost,
    'accountKey': accountKey,
    'enabled': enabled,
    'containerId': ?containerId,
    'containerAccountType': ?containerAccountType,
    'containerAccountName': ?containerAccountName,
    'isCloudContainer': isCloudContainer,
    'includeHouseholdEvents': includeHouseholdEvents,
    'includePrivateEvents': effectiveIncludePrivateEvents,
    'cloudPrivateOptIn': cloudPrivateOptIn,
    'sinceCursor': ?sinceCursor,
    'lastSyncVersion': lastSyncVersion,
    'lastSyncedAt': ?lastSyncedAt?.toUtc().toIso8601String(),
    'pendingBulkRemoval': ?pendingBulkRemoval?.toJson(),
    'skippedNativeEvents': [
      for (final skipped in skippedNativeEvents) skipped.toJson(),
    ],
    'lastConflictCopiesCreated': lastConflictCopiesCreated,
    'entries': [for (final entry in entries) entry.toJson()],
  };
}
