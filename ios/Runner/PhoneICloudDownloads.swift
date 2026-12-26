import Flutter
import ImageIO
import Photos

/// Downloads photo library originals that are only in iCloud, for phone
/// backup (#5570), on the `org.autobutler.quark/phone_icloud` channel:
/// `download` answers the path of a temporary file holding the whole
/// original, and `cancel` stops one. `lib/services/phone_icloud_downloads.dart`
/// is the other side.
///
/// A file exists only while its download runs and after it succeeds. Every
/// other ending deletes it: `canceled`, `no_space` when less than
/// `minFreeBytes` would be left on the phone, and `failed`.
final class PhoneICloudDownloads {
  static let shared = PhoneICloudDownloads()

  /// The downloads going now by request. Main queue only.
  private var active: [String: PhoneICloudDownload] = [:]

  /// Where the temporary files go. Emptied of what an app killed in the
  /// middle of a backup left, a day later so that no run can still hold it.
  private lazy var directory: URL = {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(
      "phone_icloud", isDirectory: true)
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let files =
      (try? manager.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for file in files {
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      if let modified = modified, modified.timeIntervalSinceNow < -24 * 60 * 60 {
        try? manager.removeItem(at: file)
      }
    }
    return directory
  }()

  func attach(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(
      name: "org.autobutler.quark/phone_icloud",
      binaryMessenger: messenger
    ).setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      guard let self = self, let request = args["request"] as? String else {
        result(FlutterError(code: "bad_args", message: "request", details: nil))
        return
      }
      switch call.method {
      case "download":
        self.download(request, args: args, result: result)
      case "cancel":
        self.active[request]?.cancel()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func download(_ request: String, args: [String: Any], result: @escaping FlutterResult) {
    guard let id = args["id"] as? String,
      let pairedVideo = args["pairedVideo"] as? Bool,
      let minFreeBytes = (args["minFreeBytes"] as? NSNumber)?.int64Value
    else {
      result(FlutterError(code: "bad_args", message: "id, pairedVideo, minFreeBytes", details: nil))
      return
    }
    guard
      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
      let resource = Self.resource(of: asset, pairedVideo: pairedVideo)
    else {
      result(FlutterError(code: "failed", message: "no such original", details: nil))
      return
    }
    let download = PhoneICloudDownload(
      asset: asset, resource: resource, directory: directory, minFreeBytes: minFreeBytes
    ) { [weak self] outcome in
      DispatchQueue.main.async {
        self?.active[request] = nil
        switch outcome {
        case .success(let file):
          result(file.path)
        case .failure(let failure):
          result(FlutterError(code: failure.code, message: failure.message, details: nil))
        }
      }
    }
    active[request] = download
    download.start()
  }

  /// The one resource phone backup sends for an asset already on the phone:
  /// the edited version when there is one, else what the camera wrote. There
  /// is no second choice, because an edited photo that failed to download
  /// must not be recorded as backed up by its unedited original.
  private static func resource(of asset: PHAsset, pairedVideo: Bool) -> PHAssetResource? {
    let wanted: [PHAssetResourceType]
    if pairedVideo {
      wanted = [.fullSizePairedVideo, .pairedVideo]
    } else if asset.mediaType == .video {
      wanted = [.fullSizeVideo, .video]
    } else {
      wanted = [.fullSizePhoto, .photo]
    }
    let resources = PHAssetResource.assetResources(for: asset)
    for type in wanted {
      if let resource = resources.first(where: { $0.type == type }) { return resource }
    }
    return nil
  }
}

/// Why a download ended without a file.
struct PhoneICloudFailure: Error {
  let code: String
  let message: String

  static let canceled = PhoneICloudFailure(code: "canceled", message: "canceled")
  static let noSpace = PhoneICloudFailure(code: "no_space", message: "low on space")
  static func failed(_ message: String) -> PhoneICloudFailure {
    PhoneICloudFailure(code: "failed", message: message)
  }
}

/// One original on its way from iCloud into a temporary file. Ends exactly
/// once, and anything Photos sends after that is dropped.
private final class PhoneICloudDownload {
  private let asset: PHAsset
  private let resource: PHAssetResource
  private let file: URL
  private let minFreeBytes: Int64
  private let done: (Result<URL, PhoneICloudFailure>) -> Void

  /// Guards everything below.
  private let queue = DispatchQueue(label: "org.autobutler.quark.phone-icloud")
  private var output: FileHandle?
  private var stopRequest: (() -> Void)?
  private var isDone = false
  private var bytesUntilSpaceCheck = 0

  /// How many bytes are written between two looks at the free space.
  private static let spaceCheckBytes = 16 * 1024 * 1024

  init(
    asset: PHAsset, resource: PHAssetResource, directory: URL, minFreeBytes: Int64,
    done: @escaping (Result<URL, PhoneICloudFailure>) -> Void
  ) {
    self.asset = asset
    self.resource = resource
    self.minFreeBytes = minFreeBytes
    self.done = done
    let name = UUID().uuidString
    let ext = (resource.originalFilename as NSString).pathExtension
    file = directory.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
  }

  func start() {
    queue.async {
      if self.isDone { return }
      guard self.hasSpace(for: 0) else {
        self.finish(.failure(.noSpace))
        return
      }
      guard FileManager.default.createFile(atPath: self.file.path, contents: nil),
        let output = try? FileHandle(forWritingTo: self.file)
      else {
        self.finish(.failure(.failed("cannot create a temporary file")))
        return
      }
      self.output = output
      if self.isPlainPhoto {
        self.requestPhoto()
      } else {
        self.requestResource()
      }
    }
  }

  func cancel() {
    queue.async { self.finish(.failure(.canceled)) }
  }

  /// An unedited JPEG, HEIC or PNG. With Optimize Storage on, the resource
  /// manager can answer for one of these with the reduced copy kept on the
  /// phone; the image manager, asked for high quality, does not. It returns
  /// the file's own bytes. A RAW photo has to come from the resource manager,
  /// since the image manager would convert it.
  private var isPlainPhoto: Bool {
    resource.type == .photo
      && [
        "public.jpeg", "public.heic", "public.heif", "public.heic-sequence",
        "public.heif-sequence", "public.png",
      ].contains(resource.uniformTypeIdentifier)
  }

  private func requestPhoto() {
    let options = PHImageRequestOptions()
    options.deliveryMode = .highQualityFormat
    options.isNetworkAccessAllowed = true
    options.version = .current
    // The image manager is only safe to call on the main queue.
    DispatchQueue.main.async {
      let manager = PHImageManager.default()
      let id = manager.requestImageDataAndOrientation(for: self.asset, options: options) {
        data, _, _, info in
        if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
        self.queue.async {
          guard let data = data else {
            let error = info?[PHImageErrorKey] as? Error
            self.finish(.failure(.failed(error?.localizedDescription ?? "no image data")))
            return
          }
          self.write(data)
          self.complete()
        }
      }
      let stop = { DispatchQueue.main.async { manager.cancelImageRequest(id) } }
      self.queue.async {
        // Canceled before Photos had said which request this is.
        if self.isDone { stop() } else { self.stopRequest = stop }
      }
    }
  }

  private func requestResource() {
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    let manager = PHAssetResourceManager.default()
    let id = manager.requestData(
      for: resource, options: options,
      // Waits for the write, so a video never piles up in memory.
      dataReceivedHandler: { data in self.queue.sync { self.write(data) } },
      completionHandler: { error in
        self.queue.async {
          if let error = error {
            self.finish(.failure(.failed(error.localizedDescription)))
          } else {
            self.complete()
          }
        }
      })
    stopRequest = { manager.cancelDataRequest(id) }
  }

  private func write(_ data: Data) {
    if isDone { return }
    bytesUntilSpaceCheck -= data.count
    if bytesUntilSpaceCheck <= 0 {
      bytesUntilSpaceCheck = Self.spaceCheckBytes
      guard hasSpace(for: Int64(data.count)) else {
        finish(.failure(.noSpace))
        return
      }
    }
    do {
      try output?.write(contentsOf: data)
    } catch {
      let isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
      finish(.failure(isFull ? .noSpace : .failed(error.localizedDescription)))
    }
  }

  /// Every byte has been written.
  private func complete() {
    if isDone { return }
    do {
      try output?.close()
      output = nil
    } catch {
      finish(.failure(.failed(error.localizedDescription)))
      return
    }
    guard isFullSize else {
      finish(.failure(.failed("iCloud gave a reduced copy")))
      return
    }
    finish(.success(file))
  }

  /// Whether a photo's file is as large in pixels as Photos says the photo
  /// is, so a reduced copy is never recorded as the original. RAW photos and
  /// videos are not checked: Photos counts their pixels another way.
  private var isFullSize: Bool {
    guard isPlainPhoto || resource.type == .fullSizePhoto else { return true }
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return true }
    return max(width, height) >= max(asset.pixelWidth, asset.pixelHeight)
  }

  private func finish(_ outcome: Result<URL, PhoneICloudFailure>) {
    if isDone { return }
    isDone = true
    try? output?.close()
    output = nil
    let stop = stopRequest
    stopRequest = nil
    if case .failure = outcome {
      try? FileManager.default.removeItem(at: file)
      // Off this queue: Photos may be waiting on it to hand over data.
      if let stop = stop { DispatchQueue.global().async(execute: stop) }
    }
    done(outcome)
  }

  private func hasSpace(for bytes: Int64) -> Bool {
    let values = try? file.deletingLastPathComponent().resourceValues(
      forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
    return free - bytes >= minFreeBytes
  }
}
