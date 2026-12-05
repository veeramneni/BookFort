import AVFoundation
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  private var audioPlayer: AVAudioPlayer?
  private let speechSynthesizer = AVSpeechSynthesizer()
  private var activeUtterance: AVSpeechUtterance?
  private var narrationChannel: FlutterMethodChannel?

  private func stopPlayback() {
    audioPlayer?.stop()
    audioPlayer = nil
    activeUtterance = nil
    if speechSynthesizer.isSpeaking || speechSynthesizer.isPaused {
      speechSynthesizer.stopSpeaking(at: .immediate)
    }
  }

  private func notifyPlaybackComplete() {
    DispatchQueue.main.async { [weak self] in
      self?.narrationChannel?.invokeMethod("onPlaybackComplete", arguments: nil)
    }
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    if player === audioPlayer {
      audioPlayer = nil
      notifyPlaybackComplete()
    }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if player === audioPlayer {
      audioPlayer = nil
      notifyPlaybackComplete()
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didFinish utterance: AVSpeechUtterance
  ) {
    if utterance === activeUtterance {
      activeUtterance = nil
      notifyPlaybackComplete()
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didCancel utterance: AVSpeechUtterance
  ) {
    if utterance === activeUtterance {
      activeUtterance = nil
      notifyPlaybackComplete()
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    speechSynthesizer.delegate = self

    let channel = FlutterMethodChannel(
      name: "app.bookfort/narration",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    narrationChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "stop":
        self.stopPlayback()
        result(nil)
      case "playWav":
        guard let args = call.arguments as? [String: Any],
              let typedData = args["bytes"] as? FlutterStandardTypedData,
              !typedData.data.isEmpty else {
          result(FlutterError(
            code: "invalid_args",
            message: "Missing audio bytes for narration playback.",
            details: nil
          ))
          return
        }
        self.stopPlayback()
        let ext = (args["ext"] as? String)?.lowercased()
        let fileTypeHint: String? = ext == ".m4a"
          ? AVFileType.m4a.rawValue
          : (ext == ".wav" ? AVFileType.wav.rawValue : nil)
        do {
          let player: AVAudioPlayer
          if let hint = fileTypeHint {
            player = try AVAudioPlayer(data: typedData.data, fileTypeHint: hint)
          } else {
            player = try AVAudioPlayer(data: typedData.data)
          }
          player.delegate = self
          player.prepareToPlay()
          guard player.play() else {
            result(FlutterError(
              code: "playback_failed",
              message: "AVAudioPlayer failed to start playback.",
              details: nil
            ))
            return
          }
          self.audioPlayer = player
          result(nil)
        } catch {
          self.audioPlayer = nil
          result(FlutterError(
            code: "playback_failed",
            message: error.localizedDescription,
            details: nil
          ))
        }
      case "speakFallback":
        guard let args = call.arguments as? [String: Any],
              let rawText = args["text"] as? String else {
          result(FlutterError(
            code: "invalid_args",
            message: "Missing text for narration speech.",
            details: nil
          ))
          return
        }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
          result(nil)
          return
        }
        self.stopPlayback()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice =
          AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
          ?? AVSpeechSynthesisVoice(language: "en-US")
          ?? AVSpeechSynthesisVoice.speechVoices().first
        utterance.rate = 0.48
        self.activeUtterance = utterance
        self.speechSynthesizer.speak(utterance)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
