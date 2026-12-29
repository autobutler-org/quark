import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private let project = FlutterDartProject()
  private var flutterViewController: FlutterViewController?
  private var computerBackup: ComputerBackupChannel?
  private var localAlerts: LocalAlertsChannel?
  private(set) var push: PushChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController(project: project)
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.flutterViewController = flutterViewController

    RegisterGeneratedPlugins(registry: flutterViewController)
    computerBackup = ComputerBackupChannel(
      messenger: flutterViewController.engine.binaryMessenger, window: self)
    localAlerts = LocalAlertsChannel(messenger: flutterViewController.engine.binaryMessenger)
    push = PushChannel(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  /// Runs the app with no window on the screen. Showing one is what starts it otherwise.
  func startWithoutWindow(argument: String) {
    let given = project.dartEntrypointArguments ?? []
    if !given.contains(argument) { project.dartEntrypointArguments = given + [argument] }
    _ = flutterViewController?.engine.run(withEntrypoint: nil)
  }

  @objc func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let app = NSApp.delegate as? AppDelegate else { return true }
    app.closeWindow()
    return false
  }
}
