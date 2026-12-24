// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#if os(iOS)
import Flutter
import UIKit
import UniformTypeIdentifiers
#else
import Cocoa
import FlutterMacOS
#endif

/// The folder the user chose for their saves, on the `ezcore/savefolder`
/// channel. It is often in iCloud Drive or another provider's storage, so
/// every access is coordinated with that provider, and a file that is still
/// downloading is reported as not there yet.
///
/// The app reaches the folder through a security-scoped bookmark of the user's
/// own choice. It needs no iCloud capability of its own.
final class EzcoreSaveFolder: NSObject {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "ezcore.savefolder", qos: .utility)
  /// Folders opened by their bookmark, for as long as the app runs. Only used
  /// on `queue`.
  private var roots: [String: URL] = [:]
  private var picking: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "ezcore/savefolder", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      if call.method == "pick" {
        self.pick(result)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let grant = args["grant"] as? String,
            let path = args["path"] as? String else {
        result(FlutterError(code: "folder", message: "Missing folder or path", details: nil))
        return
      }
      let bytes = (args["bytes"] as? FlutterStandardTypedData)?.data
      self.queue.async {
        let answer: Any?
        do {
          answer = try self.answer(call.method, grant: grant, path: path, bytes: bytes)
        } catch {
          answer = FlutterError(code: "folder", message: error.localizedDescription, details: nil)
        }
        DispatchQueue.main.async { result(answer) }
      }
    }
  }

  private func answer(_ method: String, grant: String, path: String, bytes: Data?) throws -> Any? {
    let root = try open(grant)
    // Without this an unreachable folder would look like an empty one.
    _ = try root.checkResourceIsReachable()
    let url = root.appendingPathComponent(path)
    switch method {
    case "list": return try list(url)
    case "read": return try read(url).map { FlutterStandardTypedData(bytes: $0) }
    case "write":
      guard let bytes = bytes else { throw CocoaError(.fileWriteUnknown) }
      try write(url, bytes)
      return nil
    case "delete":
      try delete(url)
      return nil
    default: return FlutterMethodNotImplemented
    }
  }

  // MARK: Files

  private func list(_ url: URL) throws -> [String] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    return try coordinate(reading: url) { folder in
      try FileManager.default.contentsOfDirectory(atPath: folder.path).map { name in
        // Older systems show a file that is not downloaded as ".name.icloud".
        name.hasPrefix(".") && name.hasSuffix(".icloud")
          ? String(name.dropFirst().dropLast(".icloud".count)) : name
      }
    }
  }

  /// Nil while the file is not there, or not here yet.
  private func read(_ url: URL) throws -> Data? {
    let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
    if let values = try? url.resourceValues(forKeys: keys),
       values.isUbiquitousItem == true,
       values.ubiquitousItemDownloadingStatus != .current {
      try? FileManager.default.startDownloadingUbiquitousItem(at: url)
      return nil
    }
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try coordinate(reading: url) { try Data(contentsOf: $0) }
  }

  private func write(_ url: URL, _ bytes: Data) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try coordinate(writing: url, .forReplacing) { try bytes.write(to: $0, options: .atomic) }
  }

  private func delete(_ url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try coordinate(writing: url, .forDeleting) { try FileManager.default.removeItem(at: $0) }
  }

  private func coordinate<T>(reading url: URL, _ body: (URL) throws -> T) throws -> T {
    var failure: NSError?
    var outcome: Result<T, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { actual in
      outcome = Result { try body(actual) }
    }
    if let failure = failure { throw failure }
    guard let done = outcome else { throw CocoaError(.fileReadUnknown) }
    return try done.get()
  }

  private func coordinate(writing url: URL, _ options: NSFileCoordinator.WritingOptions,
                          _ body: (URL) throws -> Void) throws {
    var failure: NSError?
    var outcome: Result<Void, Error>?
    NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &failure) { actual in
      outcome = Result { try body(actual) }
    }
    if let failure = failure { throw failure }
    guard let done = outcome else { throw CocoaError(.fileWriteUnknown) }
    try done.get()
  }

  // MARK: The user's choice

  private func open(_ grant: String) throws -> URL {
    if let root = roots[grant] { return root }
    guard let bookmark = Data(base64Encoded: grant) else { throw CocoaError(.fileNoSuchFile) }
    var stale = false
    #if os(iOS)
    let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                      bookmarkDataIsStale: &stale)
    #else
    let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                      relativeTo: nil, bookmarkDataIsStale: &stale)
    #endif
    guard url.startAccessingSecurityScopedResource() else {
      throw CocoaError(.fileReadNoPermission)
    }
    roots[grant] = url
    return url
  }

  /// Answers Dart with the folder's bookmark and name, or nil when the user
  /// chose none.
  private func finish(_ url: URL?) {
    let result = picking
    picking = nil
    guard let url = url else { result?(nil); return }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      #if os(iOS)
      let bookmark = try url.bookmarkData()
      #else
      let bookmark = try url.bookmarkData(options: .withSecurityScope)
      #endif
      let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
      result?(["grant": bookmark.base64EncodedString(), "name": name ?? url.lastPathComponent])
    } catch {
      result?(FlutterError(code: "folder", message: error.localizedDescription, details: nil))
    }
  }

  private func pick(_ result: @escaping FlutterResult) {
    picking?(nil)
    picking = result
    #if os(iOS)
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    guard var top = window?.rootViewController else { finish(nil); return }
    while let next = top.presentedViewController { top = next }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.delegate = self
    top.present(picker, animated: true)
    #else
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "Use this folder"
    panel.begin { [weak self] response in
      self?.finish(response == .OK ? panel.url : nil)
    }
    #endif
  }
}

#if os(iOS)
extension EzcoreSaveFolder: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController,
                      didPickDocumentsAt urls: [URL]) {
    finish(urls.first)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(nil)
  }
}
#endif
