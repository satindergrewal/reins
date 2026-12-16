import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:reins/Models/custom_api_provider.dart';
import 'package:reins/Models/ollama_chat.dart';
import 'package:reins/Models/ollama_exception.dart';
import 'package:reins/Models/ollama_message.dart';
import 'package:reins/Models/ollama_model.dart';
import 'package:reins/Utils/http_error_formatter.dart';

/// Talks to user-configured OpenAI/Anthropic compatible API servers.
class CustomApiService {
  final http.Client _client;

  CustomApiService({http.Client? client}) : _client = client ?? http.Client();

  // ============================================================
  // URL / Header helpers
  // ============================================================

  Uri _buildUrl(String baseUrl, String path) {
    final baseUri = Uri.parse(baseUrl.trim());
    final baseSegments = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final extraSegments = path.split('/').where((s) => s.isNotEmpty).toList();
    return baseUri.replace(pathSegments: [...baseSegments, ...extraSegments]);
  }

  String _normalizeAnthropicBaseUrl(String baseUrl) {
    final uri = Uri.parse(baseUrl.trim());
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (path.toLowerCase().endsWith('/v1')) {
      return uri.replace(path: path).toString();
    }
    return uri.replace(path: '$path/v1').toString();
  }

  String _normalizeOpenAiBaseUrl(String baseUrl) {
    final uri = Uri.parse(baseUrl.trim());
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    // Most OpenAI-compatible servers mount their API under /v1. When the user
    // enters just a host/port (e.g. http://127.0.0.1:8048), assume /v1.
    if (path.isEmpty) {
      return uri.replace(path: '/v1').toString();
    }
    return uri.replace(path: path).toString();
  }

  Uri _endpointUri(CustomApiProvider provider, String path) {
    final baseUrl = provider.apiType == CustomApiType.anthropicMessages
        ? _normalizeAnthropicBaseUrl(provider.baseUrl)
        : _normalizeOpenAiBaseUrl(provider.baseUrl);
    return _buildUrl(baseUrl, path);
  }

  bool _hasHeader(Map<String, String> headers, String name) {
    final lower = name.toLowerCase();
    return headers.keys.any((key) => key.toLowerCase() == lower);
  }

  void _setHeader(Map<String, String> headers, String name, String value) {
    final lower = name.toLowerCase();
    final existing = headers.keys.where((key) => key.toLowerCase() == lower).toList();
    for (final key in existing) {
      headers.remove(key);
    }
    headers[name] = value;
  }

  Map<String, String> _buildHeaders(
    CustomApiProvider provider, {
    required bool stream,
  }) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': stream ? 'text/event-stream' : 'application/json',
    };

    final apiKey = provider.apiKey.trim();
    if (provider.apiType == CustomApiType.anthropicMessages) {
      _setHeader(headers, 'anthropic-version', '2023-06-01');
      if (apiKey.isNotEmpty) {
        _setHeader(headers, 'x-api-key', apiKey);
      }
    } else if (apiKey.isNotEmpty) {
      _setHeader(headers, 'Authorization', 'Bearer $apiKey');
    }

    provider.headers.forEach((key, value) {
      _setHeader(headers, key, value);
    });

    // Anthropic-compatible gateways often accept/require Bearer auth as well.
    // An explicitly configured Authorization header takes precedence.
    if (provider.apiType == CustomApiType.anthropicMessages &&
        apiKey.isNotEmpty &&
        !_hasHeader(headers, 'Authorization')) {
      _setHeader(headers, 'Authorization', 'Bearer $apiKey');
    }

    return headers;
  }

  String _extractErrorMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map && error['message'] != null) {
          return error['message'].toString();
        }
        if (error is String) return error;
        if (decoded['message'] != null) return decoded['message'].toString();
      }
    } catch (_) {}
    return body;
  }

  Never _throwHttpError(int statusCode, String body) {
    throw OllamaException(
      HttpErrorFormatter.formatHttpError(
        statusCode,
        body: _extractErrorMessage(body),
      ),
    );
  }

  String? _thinkingLevel(OllamaChatOptions options) {
    final raw = options.thinkingLevel?.trim().toLowerCase();
    if (raw == null || raw.isEmpty) return null;
    switch (raw) {
      case 'off':
      case 'disabled':
      case 'none':
        return 'none';
      case 'minimal':
      case 'low':
      case 'medium':
      case 'high':
      case 'xhigh':
      case 'max':
        return raw;
      default:
        return null;
    }
  }

  int? _anthropicThinkingBudget(String level) {
    switch (level) {
      case 'minimal':
        return 1024;
      case 'low':
        return 2048;
      case 'medium':
        return 8192;
      case 'high':
        return 16384;
      case 'xhigh':
        return 32000;
      case 'max':
        return 64000;
      default:
        return null;
    }
  }

  // ============================================================
  // Models
  // ============================================================

  /// Fetches model IDs from the server's `/models` endpoint.
  Future<List<String>> discoverModelIds(CustomApiProvider provider) async {
    final url = _endpointUri(provider, '/models');
    final headers = _buildHeaders(provider, stream: false);

    final http.Response response;
    try {
      response = await _client.get(url, headers: headers).timeout(const Duration(seconds: 15));
    } catch (error) {
      throw OllamaException(HttpErrorFormatter.formatException(error));
    }

    if (response.statusCode != 200) {
      _throwHttpError(response.statusCode, response.body);
    }

    try {
      final decoded = jsonDecode(response.body);
      final list = decoded is Map ? (decoded['data'] ?? decoded['models']) : decoded;
      if (list is! List) return [];
      final ids = <String>[];
      for (final item in list) {
        if (item is String) {
          ids.add(item);
        } else if (item is Map) {
          final id = item['id'] ?? item['name'] ?? item['model'];
          if (id != null && id.toString().isNotEmpty) ids.add(id.toString());
        }
      }
      return ids;
    } catch (_) {
      return [];
    }
  }

  Future<List<OllamaModel>> listModels(CustomApiProvider provider) async {
    var ids = <String>[];
    Object? discoveryError;
    try {
      ids = await discoverModelIds(provider);
    } catch (error) {
      discoveryError = error;
    }

    if (ids.isEmpty) {
      ids = provider.modelIds.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    }

    if (ids.isEmpty) {
      if (discoveryError is OllamaException) throw discoveryError;
      throw OllamaException(
        'No models found on "${provider.name}". Check the server and its /models endpoint.',
      );
    }

    return ids
        .map(
          (id) => OllamaModel(
            name: id,
            model: id,
            modifiedAt: DateTime.now(),
            size: 0,
            digest: '${provider.id}:$id',
            parameterSize: '',
            capabilities: null,
          ),
        )
        .toList();
  }

  // ============================================================
  // Chat / generation
  // ============================================================

  Stream<OllamaMessage> chatStream(
    List<OllamaMessage> messages, {
    required OllamaChat chat,
    required CustomApiProvider provider,
  }) {
    switch (provider.apiType) {
      case CustomApiType.openaiChatCompletions:
        return _openAiChatStream(messages, chat: chat, provider: provider);
      case CustomApiType.openaiResponses:
        return _openAiResponsesStream(messages, chat: chat, provider: provider);
      case CustomApiType.anthropicMessages:
        return _anthropicMessagesStream(messages, chat: chat, provider: provider);
    }
  }

  Stream<OllamaMessage> generateStream(
    String prompt, {
    required OllamaChat chat,
    required CustomApiProvider provider,
  }) {
    final userMessage = OllamaMessage(prompt, role: OllamaMessageRole.user);
    return chatStream([userMessage], chat: chat, provider: provider);
  }

  // ============================================================
  // OpenAI Chat Completions
  // ============================================================

  Future<Map<String, dynamic>> _openAiChatBody(
    List<OllamaMessage> messages,
    OllamaChat chat, {
    required bool stream,
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    if (chat.systemPrompt != null && chat.systemPrompt!.isNotEmpty) {
      apiMessages.add({'role': 'system', 'content': chat.systemPrompt});
    }

    for (final message in messages) {
      final images = message.images;
      if (images != null && images.isNotEmpty) {
        final parts = <Map<String, dynamic>>[];
        if (message.content.isNotEmpty) {
          parts.add({'type': 'text', 'text': message.content});
        }
        for (final base64Image in await _encodeImages(images)) {
          parts.add({
            'type': 'image_url',
            'image_url': {'url': 'data:image/jpeg;base64,$base64Image'},
          });
        }
        apiMessages.add({'role': message.role.name, 'content': parts});
      } else {
        apiMessages.add({'role': message.role.name, 'content': message.content});
      }
    }

    final options = chat.options;
    final thinkingLevel = _thinkingLevel(options);
    return {
      'model': chat.model,
      'messages': apiMessages,
      'stream': stream,
      'temperature': options.temperature,
      'top_p': options.topP,
      if (options.maxTokens > 0) 'max_tokens': options.maxTokens,
      if (options.seed != 0) 'seed': options.seed,
      if (thinkingLevel != null) 'reasoning_effort': thinkingLevel,
    };
  }

  Stream<OllamaMessage> _openAiChatStream(
    List<OllamaMessage> messages, {
    required OllamaChat chat,
    required CustomApiProvider provider,
  }) async* {
    final url = _endpointUri(provider, '/chat/completions');
    final request = http.Request('POST', url);
    request.headers.addAll(_buildHeaders(provider, stream: true));
    request.body = jsonEncode(await _openAiChatBody(messages, chat, stream: true));

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
    } catch (error) {
      throw OllamaException(HttpErrorFormatter.formatException(error));
    }

    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      _throwHttpError(response.statusCode, body);
    }

    var inThinking = false;
    await for (final event in _sseEvents(response.stream)) {
      final choices = event['choices'];
      if (choices is List && choices.isNotEmpty && choices.first is Map) {
        final choice = choices.first as Map;
        final delta = choice['delta'];
        if (delta is Map) {
          final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
          final content = delta['content'];
          final buffer = StringBuffer();

          if (reasoning is String && reasoning.isNotEmpty) {
            if (!inThinking) {
              buffer.write('<think>\n');
              inThinking = true;
            }
            buffer.write(reasoning);
          }
          if (content is String && content.isNotEmpty) {
            if (inThinking) {
              buffer.write('\n</think>\n');
              inThinking = false;
            }
            buffer.write(content);
          }

          if (buffer.isNotEmpty) {
            yield OllamaMessage(
              buffer.toString(),
              role: OllamaMessageRole.assistant,
              model: chat.model,
            );
          }
        }

        if (choice['finish_reason'] != null) {
          if (inThinking) {
            inThinking = false;
            yield OllamaMessage(
              '\n</think>\n',
              role: OllamaMessageRole.assistant,
              model: chat.model,
              done: true,
            );
          } else {
            yield OllamaMessage(
              '',
              role: OllamaMessageRole.assistant,
              model: chat.model,
              done: true,
            );
          }
        }
      }
    }

    if (inThinking) {
      yield OllamaMessage(
        '\n</think>\n',
        role: OllamaMessageRole.assistant,
        model: chat.model,
        done: true,
      );
    }
  }

  // ============================================================
  // OpenAI Responses
  // ============================================================

  Future<Map<String, dynamic>> _openAiResponsesBody(
    List<OllamaMessage> messages,
    OllamaChat chat, {
    required bool stream,
  }) async {
    final systemParts = <String>[];
    if (chat.systemPrompt != null && chat.systemPrompt!.isNotEmpty) {
      systemParts.add(chat.systemPrompt!);
    }

    final input = <Map<String, dynamic>>[];
    for (final message in messages) {
      if (message.role == OllamaMessageRole.system) {
        if (message.content.isNotEmpty) systemParts.add(message.content);
        continue;
      }

      final images = message.images;
      if (images != null && images.isNotEmpty) {
        final parts = <Map<String, dynamic>>[];
        if (message.content.isNotEmpty) {
          parts.add({'type': 'input_text', 'text': message.content});
        }
        for (final base64Image in await _encodeImages(images)) {
          parts.add({
            'type': 'input_image',
            'image_url': 'data:image/jpeg;base64,$base64Image',
          });
        }
        input.add({'role': message.role.name, 'content': parts});
      } else {
        input.add({'role': message.role.name, 'content': message.content});
      }
    }

    final options = chat.options;
    final thinkingLevel = _thinkingLevel(options);
    return {
      'model': chat.model,
      'input': input,
      'stream': stream,
      'temperature': options.temperature,
      'top_p': options.topP,
      if (options.maxTokens > 0) 'max_output_tokens': options.maxTokens,
      if (systemParts.isNotEmpty) 'instructions': systemParts.join('\n\n'),
      if (thinkingLevel != null) 'reasoning': {'effort': thinkingLevel},
    };
  }

  Stream<OllamaMessage> _openAiResponsesStream(
    List<OllamaMessage> messages, {
    required OllamaChat chat,
    required CustomApiProvider provider,
  }) async* {
    final url = _endpointUri(provider, '/responses');
    final request = http.Request('POST', url);
    request.headers.addAll(_buildHeaders(provider, stream: true));
    request.body = jsonEncode(await _openAiResponsesBody(messages, chat, stream: true));

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
    } catch (error) {
      throw OllamaException(HttpErrorFormatter.formatException(error));
    }

    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      _throwHttpError(response.statusCode, body);
    }

    var inThinking = false;
    await for (final event in _sseEvents(response.stream)) {
      final type = (event['type'] ?? event['_event'] ?? '').toString();

      if (type == 'response.output_text.delta' || type == 'response.reasoning_summary_text.delta' || type == 'response.reasoning_text.delta') {
        final delta = event['delta'];
        if (delta is String && delta.isNotEmpty) {
          final isReasoning = type != 'response.output_text.delta';
          final buffer = StringBuffer();
          if (isReasoning && !inThinking) {
            buffer.write('<think>\n');
            inThinking = true;
          } else if (!isReasoning && inThinking) {
            buffer.write('\n</think>\n');
            inThinking = false;
          }
          buffer.write(delta);
          yield OllamaMessage(
            buffer.toString(),
            role: OllamaMessageRole.assistant,
            model: chat.model,
          );
        }
      } else if (type == 'response.completed' || type == 'response.incomplete') {
        if (inThinking) {
          inThinking = false;
          yield OllamaMessage(
            '\n</think>\n',
            role: OllamaMessageRole.assistant,
            model: chat.model,
            done: true,
          );
        } else {
          yield OllamaMessage(
            '',
            role: OllamaMessageRole.assistant,
            model: chat.model,
            done: true,
          );
        }
      } else if (type == 'response.failed' || type == 'error') {
        final responseError = event['response'] is Map ? (event['response'] as Map)['error'] : null;
        final message = responseError is Map
            ? responseError['message']
            : (event['error'] is Map ? (event['error'] as Map)['message'] : event['message']);
        throw OllamaException(message?.toString() ?? 'The API server returned an error.');
      }
    }

    if (inThinking) {
      yield OllamaMessage(
        '\n</think>\n',
        role: OllamaMessageRole.assistant,
        model: chat.model,
        done: true,
      );
    }
  }

  // ============================================================
  // Anthropic Messages
  // ============================================================

  Future<Map<String, dynamic>> _anthropicBody(
    List<OllamaMessage> messages,
    OllamaChat chat, {
    required bool stream,
  }) async {
    final systemParts = <String>[];
    if (chat.systemPrompt != null && chat.systemPrompt!.isNotEmpty) {
      systemParts.add(chat.systemPrompt!);
    }

    final apiMessages = <Map<String, dynamic>>[];
    for (final message in messages) {
      if (message.role == OllamaMessageRole.system) {
        if (message.content.isNotEmpty) systemParts.add(message.content);
        continue;
      }

      final role = message.role == OllamaMessageRole.user ? 'user' : 'assistant';
      final images = message.images;
      if (images != null && images.isNotEmpty) {
        final parts = <Map<String, dynamic>>[];
        if (message.content.isNotEmpty) {
          parts.add({'type': 'text', 'text': message.content});
        }
        for (final base64Image in await _encodeImages(images)) {
          parts.add({
            'type': 'image',
            'source': {
              'type': 'base64',
              'media_type': 'image/jpeg',
              'data': base64Image,
            },
          });
        }
        apiMessages.add({'role': role, 'content': parts});
      } else {
        _addAnthropicMessage(apiMessages, role, message.content);
      }
    }

    final options = chat.options;
    final thinkingLevel = _thinkingLevel(options);
    final thinkingBudget = thinkingLevel != null ? _anthropicThinkingBudget(thinkingLevel) : null;
    var maxTokens = options.maxTokens > 0 ? options.maxTokens : 4096;
    if (thinkingBudget != null && maxTokens <= thinkingBudget) {
      maxTokens = thinkingBudget + 4096;
    }
    return {
      'model': chat.model,
      'max_tokens': maxTokens,
      'messages': apiMessages,
      'stream': stream,
      if (systemParts.isNotEmpty) 'system': systemParts.join('\n\n'),
      'temperature': options.temperature,
      'top_p': options.topP,
      if (options.topK > 0) 'top_k': options.topK,
      if (thinkingLevel == 'none')
        'thinking': {'type': 'disabled'}
      else if (thinkingBudget != null)
        'thinking': {'type': 'enabled', 'budget_tokens': thinkingBudget},
    };
  }

  void _addAnthropicMessage(List<Map<String, dynamic>> messages, String role, String content) {
    if (messages.isNotEmpty && messages.last['role'] == role && messages.last['content'] is String) {
      final previous = messages.last['content'] as String;
      messages.last['content'] = previous.isEmpty ? content : '$previous\n\n$content';
    } else {
      messages.add({'role': role, 'content': content});
    }
  }

  Stream<OllamaMessage> _anthropicMessagesStream(
    List<OllamaMessage> messages, {
    required OllamaChat chat,
    required CustomApiProvider provider,
  }) async* {
    final url = _endpointUri(provider, '/messages');
    final request = http.Request('POST', url);
    request.headers.addAll(_buildHeaders(provider, stream: true));
    request.body = jsonEncode(await _anthropicBody(messages, chat, stream: true));

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
    } catch (error) {
      throw OllamaException(HttpErrorFormatter.formatException(error));
    }

    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      _throwHttpError(response.statusCode, body);
    }

    var inThinking = false;
    await for (final event in _sseEvents(response.stream)) {
      final type = (event['type'] ?? event['_event'] ?? '').toString();

      if (type == 'content_block_delta') {
        final delta = event['delta'];
        if (delta is Map) {
          final deltaType = delta['type'];
          String? text;
          var isReasoning = false;
          if (deltaType == 'text_delta') {
            text = delta['text']?.toString();
          } else if (deltaType == 'thinking_delta') {
            text = delta['thinking']?.toString();
            isReasoning = true;
          }
          if (text != null && text.isNotEmpty) {
            final buffer = StringBuffer();
            if (isReasoning && !inThinking) {
              buffer.write('<think>\n');
              inThinking = true;
            } else if (!isReasoning && inThinking) {
              buffer.write('\n</think>\n');
              inThinking = false;
            }
            buffer.write(text);
            yield OllamaMessage(
              buffer.toString(),
              role: OllamaMessageRole.assistant,
              model: chat.model,
            );
          }
        }
      } else if (type == 'message_stop') {
        if (inThinking) {
          inThinking = false;
          yield OllamaMessage(
            '\n</think>\n',
            role: OllamaMessageRole.assistant,
            model: chat.model,
            done: true,
          );
        } else {
          yield OllamaMessage(
            '',
            role: OllamaMessageRole.assistant,
            model: chat.model,
            done: true,
          );
        }
      } else if (type == 'error') {
        final error = event['error'];
        final message = error is Map ? error['message'] : error;
        throw OllamaException(message?.toString() ?? 'The API server returned an error.');
      }
    }

    if (inThinking) {
      yield OllamaMessage(
        '\n</think>\n',
        role: OllamaMessageRole.assistant,
        model: chat.model,
        done: true,
      );
    }
  }

  // ============================================================
  // Helpers
  // ============================================================

  Future<List<String>> _encodeImages(List<File> images) async {
    final encoded = <String>[];
    for (final image in images) {
      if (!await image.exists()) continue;
      encoded.add(base64Encode(await image.readAsBytes()));
    }
    return encoded;
  }

  Stream<Map<String, dynamic>> _sseEvents(Stream<List<int>> byteStream) async* {
    final lines = byteStream.transform(utf8.decoder).transform(const LineSplitter());
    String? eventName;
    final dataLines = <String>[];

    Map<String, dynamic>? parseData(String data) {
      if (data.isEmpty || data == '[DONE]') return null;
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map<String, dynamic>) {
          if (eventName != null && !decoded.containsKey('type')) {
            decoded['_event'] = eventName;
          }
          return decoded;
        }
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if (eventName != null && !map.containsKey('type')) {
            map['_event'] = eventName;
          }
          return map;
        }
      } catch (_) {}
      return null;
    }

    await for (final line in lines) {
      if (line.isEmpty) {
        if (dataLines.isNotEmpty) {
          final parsed = parseData(dataLines.join('\n'));
          dataLines.clear();
          eventName = null;
          if (parsed != null) yield parsed;
        } else {
          eventName = null;
        }
        continue;
      }

      if (line.startsWith(':')) continue;
      if (line.startsWith('event:')) {
        eventName = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        var data = line.substring(5);
        if (data.startsWith(' ')) data = data.substring(1);
        dataLines.add(data);
      }
    }

    if (dataLines.isNotEmpty) {
      final parsed = parseData(dataLines.join('\n'));
      if (parsed != null) yield parsed;
    }
  }
}
