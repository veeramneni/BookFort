import AVFoundation
import Flutter
import Speech
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  private var audioPlayer: AVAudioPlayer?
  private let speechSynthesizer = AVSpeechSynthesizer()
  private var activeUtterance: AVSpeechUtterance?
  private var narrationChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func activatePlaybackSession() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playback,
      mode: .spokenAudio,
      options: [.duckOthers]
    )
    try session.setActive(true)
  }

  private func releaseAudioSession() {
    do {
      try AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    } catch {
      // Ignore if session is already inactive or in use by speech recognition.
    }
  }

  private func stopPlayback(deactivateSession: Bool) {
    let wasActive =
      audioPlayer != nil ||
      activeUtterance != nil ||
      speechSynthesizer.isSpeaking ||
      speechSynthesizer.isPaused
    audioPlayer?.stop()
    audioPlayer = nil
    activeUtterance = nil
    if speechSynthesizer.isSpeaking || speechSynthesizer.isPaused {
      speechSynthesizer.stopSpeaking(at: .immediate)
    }
    if deactivateSession && wasActive {
      releaseAudioSession()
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
      if activeUtterance == nil && !speechSynthesizer.isSpeaking {
        releaseAudioSession()
      }
      notifyPlaybackComplete()
    }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if player === audioPlayer {
      audioPlayer = nil
      if activeUtterance == nil && !speechSynthesizer.isSpeaking {
        releaseAudioSession()
      }
      notifyPlaybackComplete()
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didFinish utterance: AVSpeechUtterance
  ) {
    if utterance === activeUtterance {
      activeUtterance = nil
      if audioPlayer == nil {
        releaseAudioSession()
      }
      notifyPlaybackComplete()
    }
  }

  func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didCancel utterance: AVSpeechUtterance
  ) {
    if utterance === activeUtterance {
      activeUtterance = nil
      if audioPlayer == nil {
        releaseAudioSession()
      }
      notifyPlaybackComplete()
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    speechSynthesizer.delegate = self

    let channel = FlutterMethodChannel(
      name: "app.bookfort/narration",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    narrationChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "stop":
        self.stopPlayback(deactivateSession: true)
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
        self.stopPlayback(deactivateSession: false)
        let ext = (args["ext"] as? String)?.lowercased()
        let fileTypeHint: String? = ext == ".m4a"
          ? AVFileType.m4a.rawValue
          : (ext == ".wav" ? AVFileType.wav.rawValue : nil)
        do {
          try self.activatePlaybackSession()
          let player: AVAudioPlayer
          if let hint = fileTypeHint {
            player = try AVAudioPlayer(data: typedData.data, fileTypeHint: hint)
          } else {
            player = try AVAudioPlayer(data: typedData.data)
          }
          player.delegate = self
          player.prepareToPlay()
          guard player.play() else {
            self.releaseAudioSession()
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
          self.releaseAudioSession()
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
        self.stopPlayback(deactivateSession: false)
        do {
          try self.activatePlaybackSession()
        } catch {
          // Proceed even if audio session activation fails on a simulator without audio hardware.
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice =
          AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
          ?? AVSpeechSynthesisVoice(language: "en-US")
          ?? AVSpeechSynthesisVoice.speechVoices().first
        utterance.rate = 0.48
        utterance.pitchMultiplier = 1.08
        self.activeUtterance = utterance
        self.speechSynthesizer.speak(utterance)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let speechPrivacyChannel = FlutterMethodChannel(
      name: "app.bookfort/speech_privacy",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    speechPrivacyChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "isOnDeviceRecognitionAvailable":
        if #available(iOS 13.0, *) {
          let localeId = (call.arguments as? [String: Any])?["localeId"] as? String
          let locale = localeId.flatMap { Locale(identifier: $0) } ?? Locale.current
          let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
          result(recognizer?.supportsOnDeviceRecognition ?? false)
        } else {
          result(false)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
