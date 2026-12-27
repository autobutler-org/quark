import BackgroundTasks
import CryptoKit
import Flutter
import UIKit

/// Phone backup while Quark is closed (#4164): the background tasks that wake
/// the app to run the same backup it runs while open, and the background
/// upload session that keeps sending a large video after iOS suspends the app.
///
/// A wake goes to whichever Dart side has said it is ready on the
/// `org.autobutler.quark/phone_backup` channel: the app's own engine when it
/// is alive, or else an engine with no view started for the wake, running
/// `phoneBackupBackgroundMain`. Dart answers a wake once its run is over.
final class PhoneBackupBackground: NSObject {
  static let shared = PhoneBackupBackground()

  /// The long task, which iOS starts when the phone is idle. Dart may connect
  /// over remote access for it, and only for it (#5567).
  static let processingTask = "org.autobutler.quark.phone-backup"
  /// The short app refresh, for the newest few photos.
  static let refreshTask = "org.autobutler.quark.phone-backup-refresh"

  private static let channelName = "org.autobutler.quark/phone_backup"
  private static let scheduleKey = "phoneBackup.background.schedule"

  /// The channel whose Dart side said it is ready, the app's own first.
  private var ready: FlutterMethodChannel?
  private var readyIsApp = false
  /// The channel of the engine started for a wake, while it runs.
  private var headlessChannel: FlutterMethodChannel?
  private var headless: FlutterEngine?
  /// Wakes iOS has handed over and Dart has not finished.
  private var wakes: [Wake] = []
  /// Wakes not yet sent, waiting for Dart to say it is ready.
  private var queued: [Wake] = []

  /// One background task, completed exactly once.
  private final class Wake {
    let task: BGTask
    let kind: String
    private var done = false

    init(task: BGTask, kind: String) {
      self.task = task
      self.kind = kind
    }

    func complete(_ success: Bool) {
      if done { return }
      done = true
      task.setTaskCompleted(success: success)
    }

    var isDone: Bool { done }
  }

  /// Registers both tasks. Must run before launch finishes, as iOS requires.
  func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingTask, using: .main) {
      self.handle($0, kind: "processing")
    }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: .main) {
      self.handle($0, kind: "refresh")
    }
    // Delegate events of uploads that finished while the app was gone
    // arrive only once the session exists again.
    PhoneBackupUploads.shared.reconnect()
  }

  /// Listens on [messenger]'s channel. [isApp] is the app's own engine.
  func attach(messenger: FlutterBinaryMessenger, isApp: Bool) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result, channel: channel, isApp: isApp)
    }
  }

  private func handle(
    _ call: FlutterMethodCall, result: @escaping FlutterResult,
    channel: FlutterMethodChannel, isApp: Bool
  ) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "ready":
      if isApp {
        // The app is open: it runs backup itself, so the engine a wake
        // started stops before its next file and goes away.
        if !readyIsApp { headlessChannel?.invokeMethod("stop", arguments: nil) }
        ready = channel
        readyIsApp = true
      } else if !readyIsApp {
        ready = channel
      }
      result(nil)
      flush()
    case "schedule":
      let enabled = args["enabled"] as? Bool ?? false
      let chargingOnly = args["chargingOnly"] as? Bool ?? false
      UserDefaults.standard.set(
        ["enabled": enabled, "chargingOnly": chargingOnly], forKey: Self.scheduleKey)
      schedule()
      result(nil)
    case "handOff":
      PhoneBackupUploads.shared.handOff(args) { result($0) }
    case "takeHandOffs":
      PhoneBackupUploads.shared.take { result($0) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Asks iOS for the next wakes, as the last `schedule` call set them.
  private func schedule() {
    let stored = UserDefaults.standard.dictionary(forKey: Self.scheduleKey) ?? [:]
    let scheduler = BGTaskScheduler.shared
    guard stored["enabled"] as? Bool ?? false else {
      scheduler.cancel(taskRequestWithIdentifier: Self.processingTask)
      scheduler.cancel(taskRequestWithIdentifier: Self.refreshTask)
      return
    }
    let processing = BGProcessingTaskRequest(identifier: Self.processingTask)
    processing.requiresNetworkConnectivity = true
    processing.requiresExternalPower = stored["chargingOnly"] as? Bool ?? false
    let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
    refresh.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    for request in [processing, refresh] as [BGTaskRequest] {
      do {
        try scheduler.submit(request)
      } catch {
        // The simulator, and a phone with Background App Refresh off,
        // refuse; opening the app still backs up.
        NSLog("[PhoneBackupBackground] Cannot schedule \(request.identifier): \(error)")
      }
    }
  }

  private func handle(_ task: BGTask, kind: String) {
    let wake = Wake(task: task, kind: kind)
    wakes.append(wake)
    task.expirationHandler = { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if let index = self.queued.firstIndex(where: { $0 === wake }) {
          // Dart never got it.
          self.queued.remove(at: index)
          self.finished(wake, success: false)
        } else {
          // Dart closes its remote connection, wraps up before its next file
          // and then answers the wake, within a few seconds.
          self.ready?.invokeMethod("stop", arguments: nil)
        }
      }
    }
    queued.append(wake)
    if ready == nil && headless == nil { startHeadless() }
    flush()
  }

  /// Sends the queued wakes to the Dart side that is ready.
  private func flush() {
    guard let channel = ready else { return }
    let sending = queued
    queued = []
    for wake in sending {
      channel.invokeMethod("wake", arguments: wake.kind) { [weak self] answer in
        self?.finished(wake, success: answer as? Bool ?? false)
      }
    }
  }

  private func finished(_ wake: Wake, success: Bool) {
    wake.complete(success)
    wakes.removeAll { $0.isDone }
    // Asked again after every run, so a wake is always waiting.
    schedule()
    if wakes.isEmpty, let engine = headless {
      if !readyIsApp { ready = nil }
      headless = nil
      headlessChannel = nil
      engine.destroyContext()
    }
  }

  /// Starts an engine with no view for a wake that came while the app's own
  /// engine is not running.
  private func startHeadless() {
    let engine = FlutterEngine(name: "phone_backup", project: nil, allowHeadlessExecution: true)
    guard engine.run(withEntrypoint: "phoneBackupBackgroundMain") else {
      NSLog("[PhoneBackupBackground] The background engine did not start")
      for wake in queued { finished(wake, success: false) }
      queued = []
      return
    }
    GeneratedPluginRegistrant.register(with: engine)
    AppChannels.register(messenger: engine.binaryMessenger)
    // A finished run moves the backup reminder (#5572).
    LocalAlerts.shared.attach(messenger: engine.binaryMessenger)
    let channel = FlutterMethodChannel(
      name: Self.channelName, binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result, channel: channel, isApp: false)
    }
    headless = engine
    headlessChannel = channel
  }
}

/// The background upload session phone backup hands files to: large ones
/// (#4164), and ordinary photos while Quark is open (#5568).
///
/// Each file is one PUT of every byte the Quark does not hold yet, sent from
/// a copy in the app's own container, so it carries on while the app is
/// suspended and even after iOS ends it. What the Quark answers is kept on
/// disk until Dart takes it, so the ledger records a file only once the Quark
/// has confirmed its checksum. Nothing here touches the photo library.
///
/// A copy is a hard link where the phone allows it, but it still keeps the
/// file's bytes on the phone until they are sent. Dart bounds how many there
/// are, and `minFreeBytes` how full they may leave the phone.
final class PhoneBackupUploads: NSObject, URLSessionDataDelegate {
  static let shared = PhoneBackupUploads()
  static let sessionIdentifier = "org.autobutler.quark.phone-backup.uploads"

  /// iOS's completion for the events it relaunched the app to deliver.
  var eventsCompletion: (() -> Void)?

  /// Guards [records] and the files beside them.
  private let queue = DispatchQueue(label: "org.autobutler.quark.phone-backup.uploads")
  private lazy var session: URLSession = {
    let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
    configuration.sessionSendsLaunchEvents = true
    configuration.isDiscretionary = false
    return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }()

  /// One handed-off file, by its id.
  private struct Record: Codable {
    var file: String
    var pin: String?
    var tag: String
    var status: Int?
    var body: String
    var done: Bool
  }

  private lazy var directory: URL = {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let directory = support.appendingPathComponent("PhoneBackupUploads", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var excluded = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? excluded.setResourceValues(values)
    return directory
  }()

  private var recordsURL: URL { directory.appendingPathComponent("uploads.json") }

  private lazy var records: [String: Record] = {
    guard let data = try? Data(contentsOf: recordsURL),
      let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
    else { return [:] }
    return decoded
  }()

  /// The records whose upload iOS no longer knew at the last `take`.
  private var missing: Set<String> = []

  private func save() {
    guard let data = try? JSONEncoder().encode(records) else { return }
    try? data.write(to: recordsURL, options: .atomic)
  }

  /// Creates the session again, which delivers events of uploads that
  /// finished while the app was gone.
  func reconnect() {
    _ = session
  }

  /// Starts one upload. Answers on the main queue whether it started.
  func handOff(_ args: [String: Any], done: @escaping (Bool) -> Void) {
    guard let id = args["id"] as? String,
      let urlText = args["url"] as? String, let url = URL(string: urlText),
      let headers = args["headers"] as? [String: String],
      let path = args["path"] as? String,
      let offset = (args["offset"] as? NSNumber)?.int64Value,
      let tag = args["tag"] as? String
    else {
      done(false)
      return
    }
    let wifiOnly = args["wifiOnly"] as? Bool ?? true
    let minFreeBytes = (args["minFreeBytes"] as? NSNumber)?.int64Value ?? 0
    let pin = args["pin"] as? String
    queue.async {
      let started = self.start(
        id: id, url: url, headers: headers, path: path, offset: offset,
        wifiOnly: wifiOnly, minFreeBytes: minFreeBytes, pin: pin, tag: tag)
      DispatchQueue.main.async { done(started) }
    }
  }

  private func start(
    id: String, url: URL, headers: [String: String], path: String, offset: Int64,
    wifiOnly: Bool, minFreeBytes: Int64, pin: String?, tag: String
  ) -> Bool {
    if let existing = records[id], !existing.done { return true }
    guard hasSpace(leaving: minFreeBytes) else { return false }
    let copy = directory.appendingPathComponent(UUID().uuidString)
    do {
      try copyBytes(from: URL(fileURLWithPath: path), offset: offset, to: copy)
    } catch {
      NSLog("[PhoneBackupUploads] Cannot stage \(id): \(error)")
      try? FileManager.default.removeItem(at: copy)
      return false
    }
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    request.allowsCellularAccess = !wifiOnly
    request.allowsExpensiveNetworkAccess = !wifiOnly
    let task = session.uploadTask(with: request, fromFile: copy)
    task.taskDescription = id
    records[id] = Record(file: copy.path, pin: pin, tag: tag, status: nil, body: "", done: false)
    save()
    task.resume()
    return true
  }

  /// Whether the phone has [bytes] free, or none are asked for. A phone that
  /// does not say counts as having them.
  private func hasSpace(leaving bytes: Int64) -> Bool {
    if bytes <= 0 { return true }
    // A URL keeps the values it has read, so ask a new one each time.
    let values = try? URL(fileURLWithPath: directory.path).resourceValues(
      forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
    return free >= bytes
  }

  /// Puts the bytes of [source] from [offset] at [destination]: a hard link
  /// when the whole file goes, which costs no space, else a copy of the tail.
  /// [source] is only ever read.
  private func copyBytes(from source: URL, offset: Int64, to destination: URL) throws {
    let manager = FileManager.default
    if offset == 0 {
      do {
        try manager.linkItem(at: source, to: destination)
        return
      } catch {
        try manager.copyItem(at: source, to: destination)
        return
      }
    }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    guard manager.createFile(atPath: destination.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    try input.seek(toOffset: UInt64(offset))
    while true {
      let chunk = try autoreleasepool { try input.read(upToCount: 1 << 20) } ?? Data()
      if chunk.isEmpty { break }
      try output.write(contentsOf: chunk)
    }
  }

  /// The ids still uploading, and those finished since the last call, which
  /// are then forgotten. Answers on the main queue.
  ///
  /// iOS can lose an upload without a word, for example when the phone dies
  /// between the record and the start. A record without one at two calls in a
  /// row is given back as an upload that got no answer, so its photo is not
  /// skipped forever. Dart asks the Quark for the hash before it sends again.
  func take(done: @escaping ([String: Any]) -> Void) {
    queue.async {
      // Read before the uploads are listed: each of these had one by now.
      let waiting = Set(self.records.filter { !$0.value.done }.keys)
      self.session.getAllTasks { tasks in
        let known = Set(tasks.compactMap { $0.taskDescription })
        self.queue.async {
          let gone = waiting.subtracting(known)
          for id in gone.intersection(self.missing) {
            guard var record = self.records[id], !record.done else { continue }
            try? FileManager.default.removeItem(atPath: record.file)
            record.status = 0
            record.done = true
            self.records[id] = record
          }
          self.missing = gone
          let answer = self.takeRecords()
          DispatchQueue.main.async { done(answer) }
        }
      }
    }
  }

  /// [take]'s answer. Runs on [queue].
  private func takeRecords() -> [String: Any] {
    var inFlight: [String] = []
    var finished: [[String: Any]] = []
    for (id, record) in records {
      if record.done {
        finished.append([
          "id": id, "tag": record.tag, "status": record.status ?? 0, "body": record.body,
        ])
      } else {
        inFlight.append(id)
      }
    }
    if !finished.isEmpty {
      records = records.filter { !$0.value.done }
      save()
    }
    return ["inFlight": inFlight, "finished": finished]
  }

  // MARK: URLSessionDataDelegate

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard let id = dataTask.taskDescription else { return }
    queue.async {
      guard var record = self.records[id], record.body.utf8.count < 64 * 1024 else { return }
      record.body += String(decoding: data, as: UTF8.self)
      self.records[id] = record
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let id = task.taskDescription else { return }
    let status = error == nil ? (task.response as? HTTPURLResponse)?.statusCode ?? 0 : 0
    queue.async {
      guard var record = self.records[id] else { return }
      try? FileManager.default.removeItem(atPath: record.file)
      record.status = status
      record.done = true
      self.records[id] = record
      self.save()
    }
  }

  /// A Quark's self-signed certificate is accepted only when it is the one
  /// the app pinned for that Quark; a certificate the system trusts always is.
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    if SecTrustEvaluateWithError(trust, nil) {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    let pin = task.taskDescription.flatMap { id in queue.sync { records[id]?.pin } }
    guard let pin,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let leaf = chain.first
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    let der = SecCertificateCopyData(leaf) as Data
    let presented = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    if presented == pin.lowercased() {
      completionHandler(.useCredential, URLCredential(trust: trust))
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    DispatchQueue.main.async {
      self.eventsCompletion?()
      self.eventsCompletion = nil
    }
  }
}
