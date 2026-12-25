import Cocoa
import FlutterMacOS

final class LuminaFileOpener {
  static let shared = LuminaFileOpener()

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: [String] = []

  private init() {}

  func attach(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "lumina/open_file", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "getInitialFile" {
        self.ready = true
        result(nil)
        self.flush()
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = ch
  }

  func enqueue(_ paths: [String]) {
    let pdfs = paths.filter { $0.lowercased().hasSuffix(".pdf") }
    guard !pdfs.isEmpty else { return }
    pending.append(contentsOf: pdfs)
    flush()
  }

  private func flush() {
    guard ready, let channel = channel, !pending.isEmpty else { return }
    let batch = pending
    pending.removeAll()
    channel.invokeMethod("openFiles", arguments: batch)
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  override func application(_ sender: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    LuminaFileOpener.shared.enqueue(paths)
  }

  override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
    guard filename.lowercased().hasSuffix(".pdf") else { return false }
    LuminaFileOpener.shared.enqueue([filename])
    return true
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
