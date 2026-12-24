import Cocoa
import FlutterMacOS

/// Security-scoped bookmarks for user ROM files outside the sandbox.
/// Imported paths are bookmarked at import time; the player holds access
/// only for the duration of a session open. Saves, states, covers and
/// staged cores live inside the sandbox and never need bookmarks.
final class BookmarkStore {
  private var active: [String: URL] = [:]
  private let defaults = UserDefaults.standard
  private func key(for path: String) -> String { "ezcore.bookmark." + path }

  @discardableResult
  func saveBookmark(path: String) -> Bool {
    let url = URL(fileURLWithPath: path)
    guard let data = try? url.bookmarkData(options: .withSecurityScope,
                                           includingResourceValuesForKeys: nil,
                                           relativeTo: nil) else { return false }
    defaults.set(data, forKey: key(for: path))
    return true
  }

  func startAccess(path: String) -> Bool {
    if active[path] != nil { return true }
    guard let data = defaults.data(forKey: key(for: path)) else { return false }
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                             relativeTo: nil, bookmarkDataIsStale: &stale),
          url.startAccessingSecurityScopedResource() else { return false }
    if stale {
      if let fresh = try? url.bookmarkData(options: .withSecurityScope,
                                           includingResourceValuesForKeys: nil,
                                           relativeTo: nil) {
        defaults.set(fresh, forKey: key(for: path))
      }
    }
    active[path] = url
    return true
  }

  func stopAccess(path: String) {
    active[path]?.stopAccessingSecurityScopedResource()
    active.removeValue(forKey: path)
  }
}

class MainFlutterWindow: NSWindow {
  private let audio = PcmAudio()
  private let bookmarks = BookmarkStore()
  private var video: EzcoreVideoTextureBridge?
  private var audioChannel: FlutterMethodChannel?
  private var gamepad: GamepadBridge?
  private var awake: NSObjectProtocol?

  /// The display stays on while a game runs.
  private func keepAwake(_ on: Bool) {
    if on, awake == nil {
      awake = ProcessInfo.processInfo.beginActivity(
        options: [.idleDisplaySleepDisabled, .userInitiated], reason: "A game is running")
    } else if !on, let activity = awake {
      ProcessInfo.processInfo.endActivity(activity)
      awake = nil
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // Below 480x360 the library has no layout left to give.
    self.contentMinSize = NSSize(width: 480, height: 360)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // The shared Swift bridge supplies the texture pool; this runner supplies
    // the macOS registry calls. Frame layout and channel names stay identical
    // to iOS because both targets compile the same source file.
    let registrar = flutterViewController.registrar(forPlugin: "ezcore.video")
    let textures = registrar.textures
    video = EzcoreVideoTextureBridge(
      messenger: flutterViewController.engine.binaryMessenger,
      register: { texture in textures.registerTexture(texture) },
      frameAvailable: { id in textures.textureFrameAvailable(id) },
      unregister: { id in textures.unregisterTexture(id) }
    )

    let channel = FlutterMethodChannel(name: "ezcore/audio", binaryMessenger: flutterViewController.engine.binaryMessenger)
    audioChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      do {
        switch call.method {
        case "start":
          guard let args = call.arguments as? [String: Any], let rate = args["sampleRate"] as? Double else {
            result(FlutterError(code: "audio", message: "Missing sample rate", details: nil)); return
          }
          try self.audio.start(rate: rate)
        case "write":
          guard let data = call.arguments as? FlutterStandardTypedData else {
            result(FlutterError(code: "audio", message: "Missing PCM", details: nil)); return
          }
          try self.audio.write(data.data)
        case "stop": self.audio.stop()
        default: result(FlutterMethodNotImplemented); return
        }
        result(nil)
      } catch { result(FlutterError(code: "audio", message: error.localizedDescription, details: nil)) }
    }

    let files = FlutterMethodChannel(name: "ezcore/files", binaryMessenger: flutterViewController.engine.binaryMessenger)
    files.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String else {
        result(FlutterError(code: "files", message: "Missing path", details: nil)); return
      }
      switch call.method {
      case "saveBookmark": result(self.bookmarks.saveBookmark(path: path))
      case "startAccess": result(self.bookmarks.startAccess(path: path))
      case "stopAccess": self.bookmarks.stopAccess(path: path); result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }

    let window = FlutterMethodChannel(name: "ezcore/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    window.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "keepAwake":
        self.keepAwake(call.arguments as? Bool ?? false)
        result(nil)
      case "isFullScreen": result(self.styleMask.contains(.fullScreen))
      case "setFullScreen":
        if let on = call.arguments as? Bool, on != self.styleMask.contains(.fullScreen) {
          self.toggleFullScreen(nil)
        }
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }

    // Save backups use the app's iCloud Documents folder so saves survive
    // deleting the app. Without a container the locator reports the fallback
    // as best effort instead of promising a path that will not be kept.
    let backup = FlutterMethodChannel(name: "ezcore/backup", binaryMessenger: flutterViewController.engine.binaryMessenger)
    backup.setMethodCallHandler { call, result in
      switch call.method {
      case "icloudContainer":
        // Returns nil until the iCloud capability is enabled for the bundle id.
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
          result(nil); return
        }
        let folder = container.appendingPathComponent("Documents/ezCORE Backup")
        do {
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          result(folder.path)
        } catch {
          result(nil)
        }
      case "probeFolder":
        guard let args = call.arguments as? [String: Any],
              let folder = args["folder"] as? String else {
          result(false); return
        }
        let probe = URL(fileURLWithPath: folder).appendingPathComponent(".ezcore_backup_probe")
        do {
          try "ok".write(to: probe, atomically: true, encoding: .utf8)
          let bytes = try String(contentsOf: probe, encoding: .utf8)
          try FileManager.default.removeItem(at: probe)
          result(!bytes.isEmpty)
        } catch {
          // Clear a probe left behind by a partial failure before answering.
          try? FileManager.default.removeItem(at: probe)
          result(false)
        }
      case "pickTree":
        result(nil) // macOS has no Storage Access Framework folder picker.
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let padChannel = FlutterMethodChannel(name: "ezcore/gamepad", binaryMessenger: flutterViewController.engine.binaryMessenger)
    gamepad = GamepadBridge(channel: padChannel)

    super.awakeFromNib()
  }
}
