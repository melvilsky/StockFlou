import Cocoa
import Darwin
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    // Detached stdout/stderr must report a broken pipe without terminating the app.
    signal(SIGPIPE, SIG_IGN)
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let trashChannel = FlutterMethodChannel(
      name: "stock_flow/trash",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    trashChannel.setMethodCallHandler { call, result in
      guard call.method == "trashItem" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        !path.isEmpty
      else {
        result(
          FlutterError(
            code: "bad_args",
            message: "Не указан путь файла. Файл не был удалён.",
            details: nil
          )
        )
        return
      }
      var trashed: NSURL?
      do {
        try FileManager.default.trashItem(
          at: URL(fileURLWithPath: path),
          resultingItemURL: &trashed
        )
        result(nil)
      } catch {
        result(
          FlutterError(
            code: "trash_unavailable",
            message:
              "Системная корзина недоступна для данного носителя. Файл не был удалён.",
            details: nil
          )
        )
      }
    }

    super.awakeFromNib()
  }
}
