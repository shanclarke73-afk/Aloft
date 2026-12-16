import Flutter
import UIKit
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    keepRecordsOutOfBackups()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Keeps the database and progress photos (everything in Application Support) out of iCloud
  /// Backup and computer backups: App Store guideline 5.1.3 says apps "may not store personal
  /// health information in iCloud". Set on every launch, since the flag can be lost if the
  /// folder is ever recreated. Backup files the person saves themselves live in Documents and
  /// are theirs to keep or delete.
  private func keepRecordsOutOfBackups() {
    let files = FileManager.default
    guard var folder = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FlutterMethodChannel(name: "aloft/text", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "read" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let path = (call.arguments as? [String: Any])?["path"] as? String,
          let image = UIImage(contentsOfFile: path), let cgImage = image.cgImage
        else {
          result(FlutterError(code: "unreadable", message: "The photo couldn't be opened.", details: nil))
          return
        }
        let upright = AppDelegate.orientation(of: image)
        DispatchQueue.global(qos: .userInitiated).async {
          let texts = [0, 1, 3].map { AppDelegate.readText(cgImage, orientation: AppDelegate.turned(upright, by: $0)) }
          DispatchQueue.main.async { result(texts) }
        }
      }
  }

  /// Reads the text on a vial label photo with Apple's Vision, on the phone. Labels are often
  /// photographed sideways, so the photo is read upright and turned both ways; the app keeps
  /// whichever reading finds the most.
  private static func readText(_ image: CGImage, orientation: CGImagePropertyOrientation) -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // Correction "fixes" drug names and lot numbers into ordinary words.
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
    do {
      try handler.perform([request])
    } catch {
      return ""
    }
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
  }

  private static func orientation(of image: UIImage) -> CGImagePropertyOrientation {
    switch image.imageOrientation {
    case .up: return .up
    case .down: return .down
    case .left: return .left
    case .right: return .right
    case .upMirrored: return .upMirrored
    case .downMirrored: return .downMirrored
    case .leftMirrored: return .leftMirrored
    case .rightMirrored: return .rightMirrored
    @unknown default: return .up
    }
  }

  /// [orientation] turned a quarter clockwise [quarters] times. Mirrored photos are left as they are.
  private static func turned(_ orientation: CGImagePropertyOrientation, by quarters: Int) -> CGImagePropertyOrientation {
    let cycle: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
    guard let index = cycle.firstIndex(of: orientation) else { return orientation }
    return cycle[(index + quarters) % 4]
  }
}
