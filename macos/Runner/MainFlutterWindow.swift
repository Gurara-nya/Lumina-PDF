import Cocoa
import FlutterMacOS
import ObjectiveC.runtime

/// Guards against flutter/flutter#185394 on macOS 3.50.x: prevents
/// `FlutterBackBufferCache` from returning an idle Metal surface whose size no
/// longer matches the requested size during rapid window-edge resizing.
private enum BackBufferSizeGuard {
  typealias RemoveSurfaceFn = @convention(c) (AnyObject, Selector, NSSize) -> AnyObject?
  static var originalIMP: IMP?

  static func install() {
    guard originalIMP == nil,
          let cls = NSClassFromString("FlutterBackBufferCache") else {
      return
    }
    let sel = NSSelectorFromString("removeSurfaceForSize:")
    guard let method = class_getInstanceMethod(cls, sel) else {
      return
    }
    let block: @convention(block) (AnyObject, NSSize) -> AnyObject? = { cache, requested in
      guard let imp = BackBufferSizeGuard.originalIMP else { return nil }
      let fn = unsafeBitCast(imp, to: RemoveSurfaceFn.self)
      guard let surface = fn(cache, sel, requested) else { return nil }
      if let obj = surface as? NSObject,
         let val = obj.value(forKey: "size") as? NSValue,
         val.sizeValue == requested {
        return surface
      }
      return nil
    }
    originalIMP = method_setImplementation(method, imp_implementationWithBlock(block))
  }
}

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    BackBufferSizeGuard.install()

    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.title = "Lumina PDF"
    self.minSize = NSSize(width: 420, height: 520)
    if windowFrame.width < 960 || windowFrame.height < 640 {
      self.setContentSize(NSSize(width: 1240, height: 820))
      self.center()
    } else {
      self.setFrame(windowFrame, display: true)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    LuminaFileOpener.shared.attach(messenger: flutterViewController.engine.binaryMessenger)
    self.registerForDraggedTypes([.fileURL])

    super.awakeFromNib()
  }

  private func extractDraggedPdfPaths(_ sender: NSDraggingInfo) -> [String] {
    guard let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] else {
      return []
    }
    return urls.map(\.path).filter { $0.lowercased().hasSuffix(".pdf") }
  }

  @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return extractDraggedPdfPaths(sender).isEmpty ? [] : .copy
  }

  @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let paths = extractDraggedPdfPaths(sender)
    guard !paths.isEmpty else { return false }
    LuminaFileOpener.shared.enqueue(paths)
    return true
  }
}
