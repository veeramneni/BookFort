import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var audioPlayer: AVAudioPlayer?
  private let speechSynthesizer = AVSpeechSynthesizer()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "com.storypals/narration",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "stop":
        self.audioPlayer?.stop()
        self.speechSynthesizer.stopSpeaking(at: .immediate)
        result(nil)
      case "playWav":
        if let args = call.arguments as? [String: Any],
           let typedData = args["bytes"] as? FlutterStandardTypedData {
          do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            self.audioPlayer = try AVAudioPlayer(data: typedData.data)
            self.audioPlayer?.play()
          } catch {
            // Ignore playback failure on simulator without audio device.
          }
        }
        result(nil)
      case "speakFallback":
        if let args = call.arguments as? [String: Any],
           let text = args["text"] as? String {
          let utterance = AVSpeechUtterance(string: text)
          utterance.rate = 0.48
          utterance.pitchMultiplier = 1.08
          self.speechSynthesizer.speak(utterance)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
