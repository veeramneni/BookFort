import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:googleapis_auth/auth_io.dart';

/// Price assumption for cost logging only. Verify against current Vertex pricing.
const double kUsdPerImage = 0.034;

class VertexConfig {
  VertexConfig({
    required this.keyPath,
    required this.projectId,
    this.location = 'global',
    this.textModel = 'gemini-3.8-flash',
    this.imageModel = 'gemini-nano-banana-3',
  });

  final String keyPath;
  final String projectId;
  final String location;
  final String textModel;
  final String imageModel;

  static VertexConfig fromEnv({
    String? location,
    String? imageModel,
    String? textModel,
  }) {
    final env = Platform.environment;
    final home = env['HOME'] ?? '';
    final keyPath =
        env['STORYPALS_VERTEX_KEY'] ?? '$home/.config/storypals/vertex-key.json';
    final keyJson =
        jsonDecode(File(keyPath).readAsStringSync()) as Map<String, dynamic>;
    return VertexConfig(
      keyPath: keyPath,
      projectId: env['GCP_PROJECT'] ?? keyJson['project_id'] as String,
      location: location ?? env['VERTEX_LOCATION'] ?? 'global',
      textModel: textModel ?? env['VERTEX_TEXT_MODEL'] ?? 'gemini-3.8-flash',
      imageModel:
          imageModel ?? env['VERTEX_IMAGE_MODEL'] ?? 'gemini-nano-banana-3',
    );
  }
}

class GeneratedImage {
  GeneratedImage(this.bytes, this.mimeType);
  final Uint8List bytes;
  final String mimeType;
  String get extension => mimeType.contains('jpeg') ? 'jpg' : 'png';
}

class VertexClient {
  VertexClient._(this.config, this._client);

  final VertexConfig config;
  final AutoRefreshingAuthClient _client;
  int imagesGenerated = 0;
  int textCalls = 0;

  static Future<VertexClient> create(VertexConfig config) async {
    final creds = ServiceAccountCredentials.fromJson(
      File(config.keyPath).readAsStringSync(),
    );
    final client = await clientViaServiceAccount(creds, [
      'https://www.googleapis.com/auth/cloud-platform',
    ]);
    return VertexClient._(config, client);
  }

  void close() => _client.close();

  /// Lists available Google publisher models or probes candidate IDs.
  Future<String> listOrProbeModels() async {
    final out = StringBuffer();
    final listUri = Uri.https(
      'us-central1-aiplatform.googleapis.com',
      '/v1beta1/publishers/google/models',
      {'pageSize': '100'},
    );
    final listRes = await _client.get(listUri);
    out.writeln('GET publishers/google/models -> HTTP ${listRes.statusCode}');
    if (listRes.statusCode == 200) {
      final decoded = jsonDecode(listRes.body) as Map<String, dynamic>;
      final models = (decoded['publisherModels'] as List?) ?? const [];
      for (final m in models.cast<Map<String, dynamic>>()) {
        final name = m['name'] as String? ?? '';
        if (name.contains('gemini') || name.contains('imagen')) {
          out.writeln('  - $name (${m['launchStage']})');
        }
      }
    } else {
      out.writeln(listRes.body);
    }

    final candidates = [
      ('global', 'gemini-3.8-flash'),
      ('global', 'gemini-3.5-flash'),
      ('us-central1', 'gemini-3.5-flash'),
      ('global', 'gemini-3-flash-preview'),
      ('global', 'gemini-3.1-pro-preview'),
      ('global', 'gemini-nano-banana-3'),
      ('global', 'gemini-nano-banana-2.1'),
      ('global', 'gemini-3.1-flash-image'),
      ('us-central1', 'gemini-3.1-flash-image'),
      ('global', 'gemini-3.1-flash-image-preview'),
      ('global', 'gemini-3-pro-image'),
      ('us-central1', 'gemini-3-pro-image'),
    ];
    for (final (loc, model) in candidates) {
      final host = loc == 'global'
          ? 'aiplatform.googleapis.com'
          : '$loc-aiplatform.googleapis.com';
      final uri = Uri.https(
        host,
        '/v1/projects/${config.projectId}/locations/$loc/publishers/google/models/$model:generateContent',
      );
      final res = await _client.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': 'hi'},
              ],
            },
          ],
        }),
      );
      out.writeln('Probe $loc/$model -> HTTP ${res.statusCode}');
      if (res.statusCode != 200) {
        final msg = (jsonDecode(res.body)['error']?['message'] ?? '') as String;
        out.writeln('    ${msg.split('.').first}');
      }
    }
    return out.toString();
  }

  double get estimatedCostUsd => imagesGenerated * kUsdPerImage;

  Uri _endpoint(String model) {
    final host = config.location == 'global'
        ? 'aiplatform.googleapis.com'
        : '${config.location}-aiplatform.googleapis.com';
    return Uri.https(
      host,
      '/v1/projects/${config.projectId}/locations/${config.location}'
          '/publishers/google/models/$model:generateContent',
    );
  }

  Future<Map<String, dynamic>> _post(String model, Map<String, dynamic> body) async {
    for (var attempt = 1; ; attempt++) {
      final res = await _client.post(
        _endpoint(model),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      if (res.statusCode == 200) {
        return jsonDecode(res.body) as Map<String, dynamic>;
      }
      final retryable = res.statusCode == 429 || res.statusCode >= 500;
      if (!retryable || attempt >= 4) {
        throw VertexException(res.statusCode, res.body);
      }
      final wait = Duration(seconds: 4 * attempt * attempt);
      stderr.writeln('  ! HTTP ${res.statusCode}, retrying in ${wait.inSeconds}s');
      await Future<void>.delayed(wait);
    }
  }

  List<Map<String, dynamic>> _parts(Map<String, dynamic> response) {
    final candidates = (response['candidates'] as List?) ?? const [];
    if (candidates.isEmpty) {
      throw VertexException(
        200,
        'No candidates (blocked?). promptFeedback: ${response['promptFeedback']}',
      );
    }
    final first = candidates.first as Map<String, dynamic>;
    final content = first['content'] as Map<String, dynamic>?;
    final parts = (content?['parts'] as List?) ?? const [];
    if (parts.isEmpty) {
      throw VertexException(200, 'Empty response. finishReason: ${first['finishReason']}');
    }
    return parts
        .cast<Map<String, dynamic>>()
        .where((p) => p['thought'] != true)
        .toList();
  }

  /// Text generation. If [schema] is provided, returns decoded JSON.
  Future<dynamic> generateText({
    required String prompt,
    String? system,
    Map<String, dynamic>? schema,
    double temperature = 0.7,
  }) async {
    textCalls++;
    final body = <String, dynamic>{
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt},
          ],
        },
      ],
      if (system != null)
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
      'generationConfig': {
        'temperature': temperature,
        if (schema != null) 'responseMimeType': 'application/json',
        'responseSchema': ?schema,
      },
    };
    final parts = _parts(await _post(config.textModel, body));
    final text = parts.map((p) => p['text'] ?? '').join();
    return schema != null ? jsonDecode(text) : text;
  }

  /// Image generation / editing with optional reference images.
  Future<GeneratedImage> generateImage({
    required String prompt,
    List<GeneratedImage> references = const [],
    String aspectRatio = '1:1',
  }) async {
    if (imagesGenerated > 0) {
      await Future<void>.delayed(const Duration(seconds: 3));
    }
    final body = <String, dynamic>{
      'contents': [
        {
          'role': 'user',
          'parts': [
            for (final ref in references)
              {
                'inlineData': {
                  'mimeType': ref.mimeType,
                  'data': base64Encode(ref.bytes),
                },
              },
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'responseModalities': ['IMAGE'],
        'imageConfig': {'aspectRatio': aspectRatio},
        'thinkingConfig': {'thinkingLevel': 'MINIMAL'},
      },
    };
    final parts = _parts(await _post(config.imageModel, body));
    for (final p in parts) {
      final inline = p['inlineData'] as Map<String, dynamic>?;
      if (inline != null) {
        imagesGenerated++;
        return GeneratedImage(
          base64Decode(inline['data'] as String),
          inline['mimeType'] as String? ?? 'image/png',
        );
      }
    }
    final text = parts.map((p) => p['text'] ?? '').join(' ');
    throw VertexException(200, 'Model returned no image. Text: $text');
  }
}

class VertexException implements Exception {
  VertexException(this.status, this.body);
  final int status;
  final String body;
  @override
  String toString() => 'VertexException($status): $body';
}
