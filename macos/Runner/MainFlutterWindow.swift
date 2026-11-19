import AVFoundation
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var audioPlayer: AVAudioPlayer?
  private let speechSynthesizer = AVSpeechSynthesizer()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "com.storypals/narration",
      binaryMessenger: flutterViewController.engine.binaryMessenger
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
          self.audioPlayer = try? AVAudioPlayer(data: typedData.data)
          self.audioPlayer?.play()
        }
        result(nil)
      case "speakFallback":
        if let args = call.arguments as? [String: Any],
           let text = args["text"] as? String {
          let utterance = AVSpeechUtterance(string: text)
          utterance.rate = 0.48
          self.speechSynthesizer.speak(utterance)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
