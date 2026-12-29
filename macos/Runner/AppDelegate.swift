import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// What starts Quark without a window: `ComputerBackground.argument` on the Dart side.
  private static let background = "--background"

  /// Whether the app was last asked to end because its window was closed, rather than with Quit.
  /// Folder backup may go on without a window (#5683), and only the first asks for that.
  private(set) var isClosingWindow = false
  private var isWindowAsking = false

  /// The window is not shown at launch by itself, since a start at login has none.
  override func applicationDidFinishLaunching(_ notification: Notification) {
    guard let window = mainFlutterWindow as? MainFlutterWindow else { return }
    if LoginItem.isStarting || CommandLine.arguments.contains(Self.background) {
      window.startWithoutWindow(argument: Self.background)
    } else {
      window.makeKeyAndOrderFront(nil)
    }
  }

  /// Apple's answer to `PushChannel` asking for this Mac's device token.
  override func application(
    _ application: NSApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    (mainFlutterWindow as? MainFlutterWindow)?.push?.didRegister(deviceToken: deviceToken)
  }

  /// Closing the window asks the app to end instead, and the window goes when the app says so.
  func closeWindow() {
    isWindowAsking = true
    NSApp.terminate(nil)
    isWindowAsking = false
  }

  func showWindow() {
    NSApp.activate(ignoringOtherApps: true)
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
  }

  override func applicationShouldTerminate(_ sender: NSApplication)
    -> NSApplication.TerminateReply
  {
    isClosingWindow = isWindowAsking
    return super.applicationShouldTerminate(sender)
  }

  /// The Dock icon, or opening Quark again.
  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag { showWindow() }
    return true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
