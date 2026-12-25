import EventKit
import Flutter
import Foundation
import UIKit

/// The phone's own calendar, as far as Quark's one calendar in it (#4890), on
/// the `org.autobutler.quark/phone_calendar` channel: `access`,
/// `requestAccess`, `calendar`, `createCalendar`, `deleteCalendar`, `events`,
/// `saveEvent`, `deleteEvent` and `acknowledge`, and `changed` sent back when
/// the phone's calendars change. `lib/services/phone_calendar.dart` says what
/// each one means. This is the bridge only: what to sync and which side wins
/// is decided in Dart.
///
/// Only a calendar this channel made is ever opened: their identifiers are
/// kept in `UserDefaults`, and an identifier that is not among them is
/// treated as a calendar that is not there.
///
/// The calendar goes in the phone's own storage when the iPhone has no
/// iCloud calendar account. With one, iOS hides calendars kept on the phone,
/// so making the calendar is refused with `needs_cloud` unless the caller
/// allows iCloud, and the calendar's `store` then says `cloud`.
///
/// An all-day event crosses the channel as midnight UTC to the midnight UTC
/// after its last day; EventKit keeps it as local days, so both directions
/// convert by calendar date. EventKit has no list of a series's removed
/// occurrences and no change flags: `events` reports the occurrences a series
/// still has inside the window asked for, and `acknowledge` does nothing.
final class PhoneCalendarChannel: NSObject {
  static let shared = PhoneCalendarChannel()

  private static let ownedKey = "org.autobutler.quark.phone_calendar.calendars"
  private static let day: TimeInterval = 24 * 60 * 60

  private let store = EKEventStore()
  private var channel: FlutterMethodChannel?
  private var watching = false

  /// A call the Dart side got wrong, or something that is not there.
  private struct Refused: Error {
    let code: String
    let message: String
  }

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "org.autobutler.quark/phone_calendar", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    if !watching {
      watching = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(storeChanged), name: .EKEventStoreChanged, object: store)
    }
  }

  // Fires for the app's own saves too, and from any thread.
  @objc private func storeChanged() {
    DispatchQueue.main.async { self.channel?.invokeMethod("changed", arguments: nil) }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "access":
      result(access())
    case "requestAccess":
      requestAccess(result)
    case "calendar", "createCalendar", "deleteCalendar", "events", "saveEvent", "deleteEvent",
      "acknowledge":
      do {
        result(try answer(call.method, args))
      } catch let refused as Refused {
        result(FlutterError(code: refused.code, message: refused.message, details: nil))
      } catch {
        result(
          FlutterError(
            code: "phone_calendar_failed", message: error.localizedDescription, details: nil))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func answer(_ method: String, _ args: [String: Any]) throws -> Any? {
    guard access() == "allowed" else {
      throw Refused(code: "no_access", message: "The phone does not allow calendar access.")
    }
    switch method {
    case "calendar":
      return ownedCalendar(args["id"] as? String).map { ref($0) }
    case "createCalendar":
      return try createCalendar(
        title: args["title"] as? String ?? "Quark",
        allowCloud: args["allowCloud"] as? Bool ?? false)
    case "deleteCalendar":
      if let calendar = ownedCalendar(args["id"] as? String) {
        try store.removeCalendar(calendar, commit: true)
      }
      if let id = args["id"] as? String {
        owned = owned.filter { $0 != id }
      }
      return nil
    case "acknowledge":
      return nil
    default:
      guard let calendar = ownedCalendar(args["calendarId"] as? String) else {
        throw Refused(code: "no_calendar", message: "The Quark calendar is not on this phone.")
      }
      switch method {
      case "events":
        guard let from = date(args["from"]), let to = date(args["to"]) else {
          throw Refused(code: "bad_event", message: "A window to list is required.")
        }
        return events(calendar, from: from, to: to)
      case "saveEvent":
        return try saveEvent(calendar, args)
      default:
        try deleteEvent(calendar, args)
        return nil
      }
    }
  }

  // MARK: Access

  private func access() -> String {
    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, *) {
      switch status {
      case .fullAccess: return "allowed"
      case .writeOnly: return "writeOnly"
      case .notDetermined: return "notAsked"
      default: return "denied"
      }
    }
    switch status {
    case .authorized: return "allowed"
    case .notDetermined: return "notAsked"
    default: return "denied"
    }
  }

  // iOS asks once; after that it answers at once with what the person chose.
  private func requestAccess(_ result: @escaping FlutterResult) {
    let done: (Bool, Error?) -> Void = { [weak self] _, _ in
      DispatchQueue.main.async { result(self?.access() ?? "denied") }
    }
    if #available(iOS 17.0, *) {
      store.requestFullAccessToEvents(completion: done)
    } else {
      store.requestAccess(to: .event, completion: done)
    }
  }

  // MARK: The calendar

  private var owned: [String] {
    get { UserDefaults.standard.stringArray(forKey: Self.ownedKey) ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: Self.ownedKey) }
  }

  private func ownedCalendar(_ id: String?) -> EKCalendar? {
    guard let id = id, owned.contains(id) else { return nil }
    return store.calendar(withIdentifier: id)
  }

  private func ref(_ calendar: EKCalendar) -> [String: Any] {
    [
      "id": calendar.calendarIdentifier,
      "store": calendar.source?.sourceType == .local ? "device" : "cloud",
    ]
  }

  private func createCalendar(title: String, allowCloud: Bool) throws -> [String: Any] {
    let local = store.sources.first { $0.sourceType == .local }
    let iCloud = store.sources.first {
      $0.sourceType == .calDAV && $0.title.caseInsensitiveCompare("iCloud") == .orderedSame
    }
    let source: EKSource
    if let local = local, iCloud == nil {
      source = local
    } else if !allowCloud {
      throw Refused(code: "needs_cloud", message: "This iPhone keeps its calendars in iCloud.")
    } else if let cloud = iCloud ?? store.defaultCalendarForNewEvents?.source {
      source = cloud
    } else {
      throw Refused(code: "phone_calendar_failed", message: "The phone has nowhere to keep it.")
    }
    let calendar = EKCalendar(for: .event, eventStore: store)
    calendar.title = title
    calendar.source = source
    calendar.cgColor = UIColor(red: 0.23, green: 0.44, blue: 0.83, alpha: 1).cgColor
    do {
      try store.saveCalendar(calendar, commit: true)
    } catch {
      store.reset()
      throw error
    }
    owned = owned + [calendar.calendarIdentifier]
    return ref(calendar)
  }

  // MARK: Events

  private func events(_ calendar: EKCalendar, from: Date, to: Date) -> [[String: Any]] {
    let found = store.events(
      matching: store.predicateForEvents(withStart: from, end: to, calendars: [calendar]))
    var rows: [[String: Any]] = []
    var seriesRow: [String: Int] = [:]
    var seriesId: [String: String] = [:]
    for event in found where !event.isDetached {
      guard let id = event.eventIdentifier else { continue }
      guard event.hasRecurrenceRules else {
        rows.append(row(event))
        continue
      }
      // One row for the series, from its first occurrence, and the
      // occurrences it still has in the window.
      let index: Int
      if let known = seriesRow[id] {
        index = known
      } else {
        index = rows.count
        seriesRow[id] = index
        seriesId[event.calendarItemExternalIdentifier] = id
        var first = row(store.event(withIdentifier: id) ?? event)
        first["occurrenceStarts"] = [Int64]()
        rows.append(first)
      }
      var starts = rows[index]["occurrenceStarts"] as? [Int64] ?? []
      starts.append(millis(channelStart(event.occurrenceDate, allDay: event.isAllDay)))
      rows[index]["occurrenceStarts"] = starts
    }
    for event in found where event.isDetached {
      var exception = row(event)
      exception["repeat"] = nil
      let known = seriesId[event.calendarItemExternalIdentifier]
      let original = known.flatMap { store.event(withIdentifier: $0) } ?? series(of: event)
      exception["originalId"] = known ?? original?.eventIdentifier
      // The occurrence it replaces was a day of the series, whatever the
      // exception itself was changed to.
      let seriesAllDay = original?.isAllDay ?? event.isAllDay
      exception["originalStart"] = millis(channelStart(event.occurrenceDate, allDay: seriesAllDay))
      rows.append(exception)
    }
    return rows
  }

  private func row(_ event: EKEvent) -> [String: Any] {
    let allDay = event.isAllDay
    var row: [String: Any] = [
      "id": event.eventIdentifier ?? "",
      "title": event.title ?? "",
      "location": event.location ?? "",
      "notes": event.notes ?? "",
      "start": millis(channelStart(event.startDate, allDay: allDay)),
      "end": millis(allDay ? utcDay(event.endDate, addingDays: 1) : event.endDate),
      "allDay": allDay,
      "timeZone": allDay ? "" : (event.timeZone?.identifier ?? ""),
    ]
    if let modified = event.lastModifiedDate {
      row["modified"] = millis(modified)
    }
    if let alarm = event.alarms?.first(where: { $0.absoluteDate == nil }) {
      row["reminderMinutes"] = max(0, Int((-alarm.relativeOffset / 60).rounded()))
    }
    if let rules = event.recurrenceRules, let rule = rules.first {
      row["repeat"] = repeatParts(rule, alone: rules.count == 1)
    }
    return row
  }

  /// The rule's parts as `PhoneCalendarRepeat` holds them; `supported` is
  /// false when the rule says something those parts cannot carry.
  private func repeatParts(_ rule: EKRecurrenceRule, alone: Bool) -> [String: Any] {
    var supported =
      alone && (rule.recurrenceEnd?.occurrenceCount ?? 0) == 0
      && (rule.daysOfTheYear ?? []).isEmpty && (rule.weeksOfTheYear ?? []).isEmpty
    let frequency: String
    switch rule.frequency {
    case .daily: frequency = "daily"
    case .weekly: frequency = "weekly"
    case .monthly: frequency = "monthly"
    case .yearly: frequency = "yearly"
    @unknown default:
      frequency = "daily"
      supported = false
    }
    let days = rule.daysOfTheWeek ?? []
    let ordinals = Set(days.map { $0.weekNumber }).subtracting([0])
    let positions = (rule.setPositions ?? []).map { $0.intValue }
    var parts: [String: Any] = [
      "frequency": frequency,
      "interval": rule.interval,
      // EventKit counts Sunday as 1; the channel counts Monday as 1.
      "weekdays": days.map { ($0.dayOfTheWeek.rawValue + 5) % 7 + 1 }.sorted(),
      "monthDays": (rule.daysOfTheMonth ?? []).map { $0.intValue },
      "months": (rule.monthsOfTheYear ?? []).map { $0.intValue },
    ]
    // "The second Tuesday" is either a week number on the day or a set
    // position beside it.
    if ordinals.count > 1 || (ordinals.count == 1 && days.contains { $0.weekNumber == 0 }) {
      supported = false
    } else if let ordinal = ordinals.first {
      parts["weekOrdinal"] = ordinal
      supported = supported && positions.isEmpty
    } else if positions.count == 1 && !days.isEmpty {
      parts["weekOrdinal"] = positions[0]
    } else if !positions.isEmpty {
      supported = false
    }
    if let until = rule.recurrenceEnd?.endDate {
      parts["until"] = millis(until)
    }
    parts["supported"] = supported
    return parts
  }

  private func rule(from parts: [String: Any]) throws -> EKRecurrenceRule {
    let frequency: EKRecurrenceFrequency
    switch parts["frequency"] as? String {
    case "daily": frequency = .daily
    case "weekly": frequency = .weekly
    case "monthly": frequency = .monthly
    case "yearly": frequency = .yearly
    default: throw Refused(code: "bad_event", message: "The repeat rule has no frequency.")
    }
    let ordinal = parts["weekOrdinal"] as? Int ?? 0
    let days = (parts["weekdays"] as? [Int] ?? []).compactMap {
      (weekday: Int) -> EKRecurrenceDayOfWeek? in
      // The channel counts Monday as 1; EventKit counts Sunday as 1.
      guard let day = EKWeekday(rawValue: weekday % 7 + 1) else { return nil }
      return EKRecurrenceDayOfWeek(dayOfTheWeek: day, weekNumber: ordinal)
    }
    return EKRecurrenceRule(
      recurrenceWith: frequency,
      interval: max(1, parts["interval"] as? Int ?? 1),
      daysOfTheWeek: days.isEmpty ? nil : days,
      daysOfTheMonth: numbers(parts["monthDays"]),
      monthsOfTheYear: numbers(parts["months"]),
      weeksOfTheYear: nil,
      daysOfTheYear: nil,
      setPositions: nil,
      end: date(parts["until"]).map { EKRecurrenceEnd(end: $0) })
  }

  private func saveEvent(_ calendar: EKCalendar, _ args: [String: Any]) throws -> String {
    let originalStart = date(args["originalStart"])
    let event: EKEvent
    if let id = args["id"] as? String {
      let found =
        originalStart.flatMap {
          exception(calendar, seriesId: args["originalId"] as? String ?? id, originalStart: $0)
        } ?? (originalStart == nil ? ownedEvent(calendar, id) : nil)
      guard let found = found else {
        throw Refused(code: "no_event", message: "That event is not in the Quark calendar.")
      }
      event = found
    } else {
      guard originalStart == nil else {
        throw Refused(code: "bad_event", message: "An exception can be changed but not made here.")
      }
      event = EKEvent(eventStore: store)
      event.calendar = calendar
    }
    guard let start = date(args["start"]), let end = date(args["end"]) else {
      throw Refused(code: "bad_event", message: "An event needs a start and an end.")
    }

    let allDay = args["allDay"] as? Bool ?? false
    event.title = args["title"] as? String ?? ""
    event.location = (args["location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    event.notes = (args["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    event.isAllDay = allDay
    event.startDate = allDay ? localDay(start) : start
    // EventKit's all-day event ends on its last day, not the day after.
    event.endDate = allDay ? localDay(end.addingTimeInterval(-Self.day)) : end
    if allDay {
      event.timeZone = nil
    } else {
      let named = (args["timeZone"] as? String).flatMap { TimeZone(identifier: $0) }
      event.timeZone = named ?? TimeZone.current
    }
    event.alarms = (args["reminderMinutes"] as? Int).map {
      [EKAlarm(relativeOffset: -Double($0) * 60)]
    }
    let repeats = args["repeat"] as? [String: Any]
    if !event.isDetached {
      event.recurrenceRules = try repeats.map { [try rule(from: $0)] }
    }
    // The event found by its identifier is the series's first occurrence, so
    // "this and later" is the whole series.
    try store.save(event, span: event.isDetached ? .thisEvent : .futureEvents, commit: true)
    guard let id = event.eventIdentifier else {
      throw Refused(code: "phone_calendar_failed", message: "The phone did not save the event.")
    }

    if repeats != nil {
      var removed = false
      for excluded in (args["excludedStarts"] as? [Any] ?? []).compactMap({ date($0) }) {
        let want = allDay ? localDay(excluded) : excluded
        let occurrence = occurrences(calendar, around: want, within: Self.day).first {
          $0.eventIdentifier == id && !$0.isDetached && isSame($0.occurrenceDate, want)
        }
        if let occurrence = occurrence {
          try store.remove(occurrence, span: .thisEvent, commit: false)
          removed = true
        }
      }
      if removed {
        try store.commit()
      }
    }
    return id
  }

  private func deleteEvent(_ calendar: EKCalendar, _ args: [String: Any]) throws {
    guard let id = args["id"] as? String else { return }
    if let originalStart = date(args["originalStart"]) {
      let seriesId = args["originalId"] as? String ?? id
      if let found = exception(calendar, seriesId: seriesId, originalStart: originalStart) {
        try store.remove(found, span: .thisEvent, commit: true)
      }
    } else if let found = ownedEvent(calendar, id) {
      try store.remove(found, span: .futureEvents, commit: true)
    }
  }

  private func ownedEvent(_ calendar: EKCalendar, _ id: String) -> EKEvent? {
    guard let event = store.event(withIdentifier: id),
      event.calendar?.calendarIdentifier == calendar.calendarIdentifier
    else { return nil }
    return event
  }

  private func occurrences(_ calendar: EKCalendar, around date: Date, within: TimeInterval)
    -> [EKEvent]
  {
    store.events(
      matching: store.predicateForEvents(
        withStart: date.addingTimeInterval(-within), end: date.addingTimeInterval(within),
        calendars: [calendar]))
  }

  /// The series a changed occurrence belongs to, when the window listed did
  /// not hold one of its ordinary occurrences.
  private func series(of exception: EKEvent) -> EKEvent? {
    store.calendarItems(withExternalIdentifier: exception.calendarItemExternalIdentifier)
      .compactMap { $0 as? EKEvent }
      .first { !$0.isDetached }
  }

  /// The changed occurrence of the series [seriesId] that replaces the one at
  /// [originalStart]. It may have been moved, so the search is a year wide.
  private func exception(_ calendar: EKCalendar, seriesId: String, originalStart: Date) -> EKEvent?
  {
    guard let series = ownedEvent(calendar, seriesId) else { return nil }
    let want = series.isAllDay ? localDay(originalStart) : originalStart
    return occurrences(calendar, around: want, within: 366 * Self.day).first {
      $0.isDetached
        && $0.calendarItemExternalIdentifier == series.calendarItemExternalIdentifier
        && isSame($0.occurrenceDate, want)
    }
  }

  // MARK: Times

  private func isSame(_ a: Date, _ b: Date) -> Bool {
    abs(a.timeIntervalSince(b)) < 1
  }

  private func millis(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  private func date(_ millis: Any?) -> Date? {
    (millis as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
  }

  private func numbers(_ list: Any?) -> [NSNumber]? {
    let numbers = list as? [NSNumber] ?? []
    return numbers.isEmpty ? nil : numbers
  }

  private func channelStart(_ date: Date, allDay: Bool) -> Date {
    allDay ? utcDay(date) : date
  }

  private func gregorian(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  /// Midnight UTC on the day [date] falls on here, [addingDays] later.
  private func utcDay(_ date: Date, addingDays: Int = 0) -> Date {
    let utc = gregorian(TimeZone(secondsFromGMT: 0)!)
    let day = gregorian(.current).dateComponents([.year, .month, .day], from: date)
    let midnight = utc.date(from: day) ?? date
    return utc.date(byAdding: .day, value: addingDays, to: midnight) ?? midnight
  }

  /// Midnight here on the day the UTC midnight [date] stands for.
  private func localDay(_ date: Date) -> Date {
    let day = gregorian(TimeZone(secondsFromGMT: 0)!).dateComponents(
      [.year, .month, .day], from: date)
    return gregorian(.current).date(from: day) ?? date
  }
}
