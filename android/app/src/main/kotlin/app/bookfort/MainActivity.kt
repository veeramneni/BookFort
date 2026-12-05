package app.bookfort

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Build
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.UUID

class MainActivity : FlutterActivity() {
    companion object {
        private const val SPEECH_CHANNEL = "app.bookfort/speech_privacy"
        private const val NARRATION_CHANNEL = "app.bookfort/narration"
        private const val REQUEST_RECORD_AUDIO = 4109
    }

    private var speechChannel: MethodChannel? = null
    private var narrationChannel: MethodChannel? = null
    private var onDeviceRecognizer: SpeechRecognizer? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private var pendingLocaleId: String? = null
    private var pendingPauseForMs: Int? = null
    private var mediaPlayer: MediaPlayer? = null
    private var tempAudioFile: File? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsInitFailed = false
    private var activeUtteranceId: String? = null
    private var pendingTtsText: String? = null
    private var pendingTtsResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SPEECH_CHANNEL
        )
        speechChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isOnDeviceRecognitionAvailable" -> {
                    result.success(isStrictlyOnDeviceAvailable())
                }
                "startOnDeviceListening" -> {
                    val args = call.arguments as? Map<*, *>
                    val localeId = (args?.get("localeId") as? String)?.trim()?.ifEmpty { null }
                    val pauseForMs = (args?.get("pauseForMs") as? Number)?.toInt()
                    handleStartOnDeviceListening(localeId, pauseForMs, result)
                }
                "stopOnDeviceListening" -> {
                    runOnUiThread {
                        try {
                            onDeviceRecognizer?.stopListening()
                        } catch (_: Exception) {
                        }
                        result.success(null)
                    }
                }
                "cancelOnDeviceListening" -> {
                    runOnUiThread {
                        try {
                            onDeviceRecognizer?.cancel()
                        } catch (_: Exception) {
                        }
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val audioChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NARRATION_CHANNEL
        )
        narrationChannel = audioChannel
        audioChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "stop" -> {
                    stopNarration()
                    result.success(null)
                }
                "playWav" -> {
                    val args = call.arguments as? Map<*, *>
                    val bytes = args?.get("bytes") as? ByteArray
                    val rawExt = (args?.get("ext") as? String)?.lowercase()
                    val ext = when (rawExt) {
                        ".m4a", ".mp3", ".wav" -> rawExt
                        else -> ".wav"
                    }
                    if (bytes == null || bytes.isEmpty()) {
                        result.error(
                            "invalid_args",
                            "Missing audio bytes for narration playback.",
                            null
                        )
                    } else {
                        playWavBytes(bytes, ext, result)
                    }
                }
                "speakFallback" -> {
                    val args = call.arguments as? Map<*, *>
                    val text = (args?.get("text") as? String)?.trim()
                    if (text.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        speakFallbackText(text, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun speechAudioAttributes(): AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    private fun cleanupMediaPlayer() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            try {
                if (player.isPlaying) {
                    player.stop()
                }
            } catch (_: Exception) {
            }
            try {
                player.release()
            } catch (_: Exception) {
            }
        }
        val file = tempAudioFile
        tempAudioFile = null
        try {
            file?.delete()
        } catch (_: Exception) {
        }
    }

    private fun stopNarration() {
        cleanupMediaPlayer()
        activeUtteranceId = null
        pendingTtsText = null
        val pending = pendingTtsResult
        pendingTtsResult = null
        pending?.success(null)
        try {
            tts?.stop()
        } catch (_: Exception) {
        }
    }

    private fun notifyPlaybackComplete() {
        runOnUiThread {
            narrationChannel?.invokeMethod("onPlaybackComplete", null)
        }
    }

    private fun playWavBytes(
        bytes: ByteArray,
        ext: String,
        result: MethodChannel.Result
    ) {
        stopNarration()
        var tempFile: File? = null
        var player: MediaPlayer? = null
        try {
            tempFile = File.createTempFile("bookfort_narration_", ext, cacheDir)
            tempFile.writeBytes(bytes)
            player = MediaPlayer().apply {
                setAudioAttributes(speechAudioAttributes())
                setDataSource(tempFile.absolutePath)
                setOnCompletionListener { completed ->
                    if (completed === mediaPlayer) {
                        cleanupMediaPlayer()
                        notifyPlaybackComplete()
                    }
                }
                setOnErrorListener { errored, _, _ ->
                    if (errored === mediaPlayer) {
                        cleanupMediaPlayer()
                        notifyPlaybackComplete()
                    }
                    true
                }
                prepare()
                start()
            }
            tempAudioFile = tempFile
            mediaPlayer = player
            result.success(null)
        } catch (e: Exception) {
            try {
                player?.release()
            } catch (_: Exception) {
            }
            try {
                tempFile?.delete()
            } catch (_: Exception) {
            }
            result.error(
                "playback_failed",
                e.message ?: "Failed to play narration audio.",
                null
            )
        }
    }

    private fun speakFallbackText(text: String, result: MethodChannel.Result) {
        stopNarration()
        if (ttsInitFailed) {
            result.error("tts_unavailable", "Text-to-speech is unavailable.", null)
            return
        }
        if (tts != null && ttsReady) {
            speakWithReadyTts(text, result)
            return
        }

        pendingTtsText = text
        pendingTtsResult = result
        if (tts == null) {
            var engine: TextToSpeech? = null
            engine = TextToSpeech(applicationContext) { status ->
                runOnUiThread {
                    if (tts !== engine) return@runOnUiThread
                    val pendingText = pendingTtsText
                    val pendingResult = pendingTtsResult
                    pendingTtsText = null
                    pendingTtsResult = null
                    if (status == TextToSpeech.SUCCESS) {
                        ttsReady = true
                        engine?.setAudioAttributes(speechAudioAttributes())
                        engine?.setSpeechRate(0.95f)
                        val langResult = engine?.setLanguage(Locale.getDefault())
                        if (langResult == TextToSpeech.LANG_MISSING_DATA ||
                            langResult == TextToSpeech.LANG_NOT_SUPPORTED
                        ) {
                            engine?.setLanguage(Locale.US)
                        }
                        engine?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                            override fun onStart(utteranceId: String?) {}

                            override fun onDone(utteranceId: String?) {
                                runOnUiThread {
                                    if (utteranceId != null && utteranceId == activeUtteranceId) {
                                        activeUtteranceId = null
                                        notifyPlaybackComplete()
                                    }
                                }
                            }

                            @Deprecated("Deprecated in Java")
                            override fun onError(utteranceId: String?) {
                                runOnUiThread {
                                    if (utteranceId != null && utteranceId == activeUtteranceId) {
                                        activeUtteranceId = null
                                        notifyPlaybackComplete()
                                    }
                                }
                            }

                            override fun onError(utteranceId: String?, errorCode: Int) {
                                runOnUiThread {
                                    if (utteranceId != null && utteranceId == activeUtteranceId) {
                                        activeUtteranceId = null
                                        notifyPlaybackComplete()
                                    }
                                }
                            }
                        })
                        if (pendingText != null && pendingResult != null) {
                            speakWithReadyTts(pendingText, pendingResult)
                        }
                    } else {
                        ttsInitFailed = true
                        pendingResult?.error(
                            "tts_unavailable",
                            "Text-to-speech engine failed to initialize.",
                            null
                        )
                    }
                }
            }
            tts = engine
        }
    }

    private fun speakWithReadyTts(text: String, result: MethodChannel.Result) {
        val engine = tts
        if (engine == null) {
            result.error("tts_unavailable", "Text-to-speech engine is not ready.", null)
            return
        }
        val utteranceId = UUID.randomUUID().toString()
        activeUtteranceId = utteranceId
        val status = engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, utteranceId)
        if (status == TextToSpeech.SUCCESS) {
            result.success(null)
        } else {
            activeUtteranceId = null
            result.error("tts_failed", "Could not start text-to-speech playback.", null)
        }
    }

    private fun isStrictlyOnDeviceAvailable(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            SpeechRecognizer.isOnDeviceRecognitionAvailable(applicationContext)
    }

    private fun hasRecordAudioPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun handleStartOnDeviceListening(
        localeId: String?,
        pauseForMs: Int?,
        result: MethodChannel.Result
    ) {
        if (!isStrictlyOnDeviceAvailable()) {
            result.error(
                "on_device_unavailable",
                "On-device speech recognition is not available on this device.",
                null
            )
            return
        }

        if (!hasRecordAudioPermission()) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                pendingStartResult?.error(
                    "canceled",
                    "Superseded by a newer speech recognition request.",
                    null
                )
                pendingStartResult = result
                pendingLocaleId = localeId
                pendingPauseForMs = pauseForMs
                requestPermissions(
                    arrayOf(Manifest.permission.RECORD_AUDIO),
                    REQUEST_RECORD_AUDIO
                )
                return
            }
        }

        startStrictlyOnDeviceRecognizer(localeId, pauseForMs, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode == REQUEST_RECORD_AUDIO) {
            val pending = pendingStartResult
            val localeId = pendingLocaleId
            val pauseForMs = pendingPauseForMs
            pendingStartResult = null
            pendingLocaleId = null
            pendingPauseForMs = null

            if (pending != null) {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                if (granted) {
                    startStrictlyOnDeviceRecognizer(localeId, pauseForMs, pending)
                } else {
                    pending.error(
                        "permission_denied",
                        "Microphone permission is required for voice dictation.",
                        null
                    )
                }
            }
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    /**
     * Creates and starts ONLY Android's `createOnDeviceSpeechRecognizer` on API 31+.
     * Never falls back to `SpeechRecognizer.createSpeechRecognizer(...)`, so child
     * voice audio can never be routed to a cloud speech recognizer.
     */
    private fun startStrictlyOnDeviceRecognizer(
        localeId: String?,
        pauseForMs: Int?,
        result: MethodChannel.Result
    ) {
        runOnUiThread {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                !SpeechRecognizer.isOnDeviceRecognitionAvailable(applicationContext)
            ) {
                result.error(
                    "on_device_unavailable",
                    "On-device speech recognition is not available on this device.",
                    null
                )
                return@runOnUiThread
            }

            try {
                stopNarration()
                onDeviceRecognizer?.destroy()
                onDeviceRecognizer = null

                val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(applicationContext)
                recognizer.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {
                        speechChannel?.invokeMethod("onStatus", "listening")
                    }

                    override fun onBeginningOfSpeech() {}

                    override fun onRmsChanged(rmsdB: Float) {
                        speechChannel?.invokeMethod("onSoundLevel", rmsdB.toDouble())
                    }

                    override fun onBufferReceived(buffer: ByteArray?) {}

                    override fun onEndOfSpeech() {
                        speechChannel?.invokeMethod("onStatus", "notListening")
                    }

                    override fun onError(error: Int) {
                        speechChannel?.invokeMethod("onError", mapSpeechError(error))
                        speechChannel?.invokeMethod("onStatus", "done")
                    }

                    override fun onResults(results: Bundle?) {
                        val text = results
                            ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            ?.firstOrNull()
                            ?.trim()
                            ?: ""
                        speechChannel?.invokeMethod(
                            "onResult",
                            mapOf("words" to text, "finalResult" to true)
                        )
                        speechChannel?.invokeMethod("onStatus", "done")
                    }

                    override fun onPartialResults(partialResults: Bundle?) {
                        val text = partialResults
                            ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            ?.firstOrNull()
                            ?.trim()
                            ?: ""
                        if (text.isNotEmpty()) {
                            speechChannel?.invokeMethod(
                                "onResult",
                                mapOf("words" to text, "finalResult" to false)
                            )
                        }
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })

                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(
                        RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                        RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                    )
                    putExtra(
                        RecognizerIntent.EXTRA_CALLING_PACKAGE,
                        applicationContext.packageName
                    )
                    putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                    if (localeId != null) {
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE, localeId)
                    }
                    if (pauseForMs != null && pauseForMs > 0) {
                        putExtra(
                            RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                            pauseForMs.toLong()
                        )
                    }
                }

                onDeviceRecognizer = recognizer
                recognizer.startListening(intent)
                result.success(true)
            } catch (e: Exception) {
                onDeviceRecognizer?.destroy()
                onDeviceRecognizer = null
                result.error(
                    "on_device_error",
                    e.message ?: "Failed to start on-device speech recognition.",
                    null
                )
            }
        }
    }

    private fun mapSpeechError(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "error_audio"
        SpeechRecognizer.ERROR_CLIENT -> "error_client"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "error_permission"
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "error_network"
        SpeechRecognizer.ERROR_NO_MATCH -> "error_no_match"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "error_busy"
        SpeechRecognizer.ERROR_SERVER -> "error_server"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "error_speech_timeout"
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED,
        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "error_language_unavailable"
        SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> "error_on_device_not_supported"
        else -> "error_$error"
    }

    override fun onDestroy() {
        stopNarration()
        try {
            tts?.shutdown()
        } catch (_: Exception) {
        }
        tts = null
        ttsReady = false
        narrationChannel?.setMethodCallHandler(null)
        narrationChannel = null

        pendingStartResult?.error("canceled", "Activity destroyed.", null)
        pendingStartResult = null
        try {
            onDeviceRecognizer?.destroy()
        } catch (_: Exception) {
        }
        onDeviceRecognizer = null
        speechChannel?.setMethodCallHandler(null)
        speechChannel = null
        super.onDestroy()
    }
}
