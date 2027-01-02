import AVFoundation
import Flutter
import UIKit

/// Device PCM sink for the `ezcore/audio` channel (AVAudioEngine, stereo).
/// Mirrors the macOS sink: bounded 150 ms queue, generation-guarded
/// completion accounting, main-queue confinement.
final class PcmAudioSink {
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var format: AVAudioFormat?
  private var queued = 0
  private var generation = 0

  /// Plugging or unplugging headphones stops the engine, and so does a call or
  /// an alarm on iPhone. Nothing starts it again by itself.
  init() {
    let center = NotificationCenter.default
    center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil,
                       queue: .main) { [weak self] _ in self?.restart() }
    center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                       queue: .main) { [weak self] note in
      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      if raw == AVAudioSession.InterruptionType.ended.rawValue { self?.restart() }
    }
    center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                       queue: .main) { [weak self] _ in self?.restart() }
  }

  private func restart() {
    guard let engine = engine, let format = format,
          !engine.isRunning || !(player?.isPlaying ?? false) else { return }
    try? start(rate: format.sampleRate)
  }

  func start(rate: Double) throws {
    stop()
    guard rate.isFinite, rate >= 8000, rate <= 192000,
          let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
      throw NSError(domain: "ezcore.audio", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid sample rate"])
    }
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    try AVAudioSession.sharedInstance().setActive(true)
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    try engine.start()
    player.play()
    self.engine = engine
    self.player = player
    self.format = format
  }

  func write(_ data: Data) throws {
    guard let player = player, let format = format,
          data.count % 4 == 0, data.count <= 262144 else {
      throw NSError(domain: "ezcore.audio", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid PCM or output not started"])
    }
    if data.isEmpty { return }
    let frames = data.count / 4
    guard queued + frames <= Int(format.sampleRate * 0.15) else { return }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frames)), let channels = buffer.floatChannelData else { return }
    buffer.frameLength = AVAudioFrameCount(frames)
    data.withUnsafeBytes { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      for f in 0..<frames {
        for c in 0..<2 {
          let i = f * 4 + c * 2
          let sample = Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i+1]) << 8)
          channels[c][f] = Float(sample) / 32768.0
        }
      }
    }
    queued += frames
    let current = generation
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self = self, self.generation == current else { return }
        self.queued = max(0, self.queued - frames)
      }
    }
  }

  func stop() {
    generation += 1
    player?.stop()
    engine?.stop()
    player = nil; engine = nil; format = nil; queued = 0
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let audio = PcmAudioSink()
  private var gamepad: GamepadBridge?
  private var saveFolder: EzcoreSaveFolder?
  private var video: EzcoreVideoTextureBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // One Swift bridge serves both Apple targets. The runner only supplies
    // the registry calls; the IOSurface pool and channel live in the shared
    // source so iOS and macOS cannot present different frames.
    let registrar = engineBridge.applicationRegistrar
    let textures = registrar.textures()
    video = EzcoreVideoTextureBridge(
      messenger: registrar.messenger(),
      register: { texture in textures.registerTexture(texture) },
      frameAvailable: { id in textures.textureFrameAvailable(id) },
      unregister: { id in textures.unregisterTexture(id) }
    )

    let channel = FlutterMethodChannel(name: "ezcore/audio",
                                       binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      do {
        switch call.method {
        case "start":
          guard let args = call.arguments as? [String: Any],
                let rate = args["sampleRate"] as? Double else {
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
      } catch {
        result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
      }
    }
    // Where scripts/ios_copy_cores.sh put the cores and the runtime.
    let native = FlutterMethodChannel(name: "ezcore/native",
                                      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    native.setMethodCallHandler { call, result in
      switch call.method {
      case "bundledCoresDir":
        // Cores ship as framework bundles in Frameworks/ (App Store bundle
        // rules), and so does the runtime.
        result(Bundle.main.bundlePath + "/Frameworks")
      case "runtimeRef":
        result(["kind": "path", "path": Bundle.main.bundlePath + "/Frameworks/ezcore_runtime.framework/libezcore_runtime.dylib"])
      default: result(FlutterMethodNotImplemented)
      }
    }
    // The display stays on while a game runs.
    let window = FlutterMethodChannel(name: "ezcore/window",
                                      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    window.setMethodCallHandler { call, result in
      switch call.method {
      case "keepAwake":
        UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool ?? false
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    saveFolder = EzcoreSaveFolder(messenger: engineBridge.applicationRegistrar.messenger())
    let padChannel = FlutterMethodChannel(name: "ezcore/gamepad",
                                          binaryMessenger: engineBridge.applicationRegistrar.messenger())
    gamepad = GamepadBridge(channel: padChannel)
  }
}
