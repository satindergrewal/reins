import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:reins/Models/custom_api_provider.dart';
import 'package:reins/Models/ollama_chat.dart';
import 'package:reins/Models/ollama_exception.dart';
import 'package:reins/Models/ollama_message.dart';
import 'package:reins/Services/custom_api_service.dart';

void main() {
  late HttpServer server;
  late String baseUrl;
  final recordedRequests = <Map<String, dynamic>>[];

  setUp(() async {
    recordedRequests.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';

    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      final headers = <String, String>{};
      request.headers.forEach((name, values) => headers[name.toLowerCase()] = values.join(', '));
      recordedRequests.add({
        'method': request.method,
        'path': request.uri.path,
        'headers': headers,
        'body': body,
      });

      if (request.uri.path == '/v1/models' || request.uri.path == '/anthropic/v1/models') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'data': [
            {'id': 'model-a'},
            {'id': 'model-b'},
          ],
        }));
        await request.response.close();
        return;
      }

      if (request.uri.path == '/bad/v1/models') {
        request.response.statusCode = 404;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'error': {'message': 'not found'}}));
        await request.response.close();
        return;
      }

      if (request.uri.path == '/unauthorized/v1/chat/completions') {
        request.response.statusCode = 401;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': {'message': 'invalid api key'},
        }));
        await request.response.close();
        return;
      }

      request.response.headers.contentType = ContentType('text', 'event-stream');
      if (request.uri.path == '/v1/chat/completions') {
        request.response.write('data: ${jsonEncode({
          'choices': [
            {
              'delta': {'reasoning_content': 'thinking '},
            },
          ],
        })}\n\n');
        request.response.write('data: ${jsonEncode({
          'choices': [
            {
              'delta': {'content': 'Hello'},
            },
          ],
        })}\n\n');
        request.response.write('data: ${jsonEncode({
          'choices': [
            {
              'delta': {'content': ' world'},
            },
          ],
        })}\n\n');
        request.response.write('data: ${jsonEncode({
          'choices': [
            {
              'delta': {},
              'finish_reason': 'stop',
            },
          ],
        })}\n\n');
        request.response.write('data: [DONE]\n\n');
      } else if (request.uri.path == '/v1/responses') {
        request.response.write('event: response.output_text.delta\n');
        request.response.write('data: ${jsonEncode({
          'type': 'response.output_text.delta',
          'delta': 'Hi',
        })}\n\n');
        request.response.write('event: response.completed\n');
        request.response.write('data: ${jsonEncode({
          'type': 'response.completed',
        })}\n\n');
      } else if (request.uri.path == '/anthropic/v1/messages') {
        request.response.write('event: content_block_delta\n');
        request.response.write('data: ${jsonEncode({
          'type': 'content_block_delta',
          'delta': {'type': 'thinking_delta', 'thinking': 'hmm'},
        })}\n\n');
        request.response.write('event: content_block_delta\n');
        request.response.write('data: ${jsonEncode({
          'type': 'content_block_delta',
          'delta': {'type': 'text_delta', 'text': 'Hey'},
        })}\n\n');
        request.response.write('event: message_stop\n');
        request.response.write('data: ${jsonEncode({'type': 'message_stop'})}\n\n');
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Future<String> collect(Stream<OllamaMessage> stream) async {
    final buffer = StringBuffer();
    await for (final message in stream) {
      buffer.write(message.content);
    }
    return buffer.toString();
  }

  final chat = OllamaChat(model: 'test-model', systemPrompt: 'Be helpful');
  final userMessage = OllamaMessage('Hello', role: OllamaMessageRole.user);

  test('discovers model IDs from OpenAI-compatible /models', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl/v1',
      apiKey: 'test-key',
      headers: const {'X-Custom': 'value'},
    );

    final ids = await CustomApiService().discoverModelIds(provider);
    expect(ids, ['model-a', 'model-b']);

    final headers = recordedRequests.single['headers'] as Map<String, String>;
    expect(headers['authorization'], 'Bearer test-key');
    expect(headers['x-custom'], 'value');
  });

  test('streams OpenAI Chat Completions including reasoning and headers', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl/v1',
      apiKey: 'test-key',
      headers: const {'X-Custom': 'value'},
    );

    final text = await collect(
      CustomApiService().chatStream([userMessage], chat: chat, provider: provider),
    );
    expect(text, '<think>\nthinking \n</think>\nHello world');

    final request = recordedRequests.single;
    expect(request['path'], '/v1/chat/completions');
    final headers = request['headers'] as Map<String, String>;
    expect(headers['authorization'], 'Bearer test-key');
    expect(headers['x-custom'], 'value');
    final body = jsonDecode(request['body'] as String) as Map<String, dynamic>;
    expect(body['model'], 'test-model');
    expect(body['stream'], true);
    expect((body['messages'] as List).first, {'role': 'system', 'content': 'Be helpful'});
  });

  test('streams OpenAI Responses API events', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiResponses,
      baseUrl: '$baseUrl/v1',
      apiKey: 'test-key',
    );

    final text = await collect(
      CustomApiService().chatStream([userMessage], chat: chat, provider: provider),
    );
    expect(text, 'Hi');
    expect(recordedRequests.single['path'], '/v1/responses');
  });

  test('streams Anthropic Messages including headers and thinking', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.anthropicMessages,
      baseUrl: '$baseUrl/anthropic',
      apiKey: 'test-key',
    );

    final text = await collect(
      CustomApiService().chatStream([userMessage], chat: chat, provider: provider),
    );
    expect(text, '<think>\nhmm\n</think>\nHey');

    final request = recordedRequests.single;
    expect(request['path'], '/anthropic/v1/messages');
    final headers = request['headers'] as Map<String, String>;
    expect(headers['x-api-key'], 'test-key');
    expect(headers['anthropic-version'], '2023-06-01');
    expect(headers['authorization'], 'Bearer test-key');
    final body = jsonDecode(request['body'] as String) as Map<String, dynamic>;
    expect(body['system'], 'Be helpful');
    expect(body['max_tokens'], isNotNull);
  });

  test('surfaces API error messages', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl/unauthorized/v1',
      apiKey: 'bad-key',
    );

    await expectLater(
      collect(CustomApiService().chatStream([userMessage], chat: chat, provider: provider)),
      throwsA(
        isA<OllamaException>().having(
          (error) => error.message,
          'message',
          contains('invalid api key'),
        ),
      ),
    );
  });

  test('discovers models automatically from configured server', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl',
    );

    final models = await CustomApiService().listModels(provider);
    expect(models.map((m) => m.name), ['model-a', 'model-b']);
    expect(recordedRequests.single['path'], '/v1/models');
  });

  test('sends reasoning_effort for OpenAI Chat Completions', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl/v1',
    );
    final thinkingChat = OllamaChat(
      model: 'test-model',
      options: OllamaChatOptions(thinkingLevel: 'high'),
    );

    await collect(
      CustomApiService().chatStream([userMessage], chat: thinkingChat, provider: provider),
    );
    final body = jsonDecode(recordedRequests.single['body'] as String) as Map<String, dynamic>;
    expect(body['reasoning_effort'], 'high');
  });

  test('sends reasoning effort for OpenAI Responses', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiResponses,
      baseUrl: '$baseUrl/v1',
    );
    final thinkingChat = OllamaChat(
      model: 'test-model',
      options: OllamaChatOptions(thinkingLevel: 'xhigh'),
    );

    await collect(
      CustomApiService().chatStream([userMessage], chat: thinkingChat, provider: provider),
    );
    final body = jsonDecode(recordedRequests.single['body'] as String) as Map<String, dynamic>;
    expect(body['reasoning'], {'effort': 'xhigh'});
  });

  test('maps thinking levels to Anthropic thinking budgets', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.anthropicMessages,
      baseUrl: '$baseUrl/anthropic',
    );
    final thinkingChat = OllamaChat(
      model: 'test-model',
      options: OllamaChatOptions(thinkingLevel: 'high'),
    );

    await collect(
      CustomApiService().chatStream([userMessage], chat: thinkingChat, provider: provider),
    );
    final body = jsonDecode(recordedRequests.single['body'] as String) as Map<String, dynamic>;
    expect(body['thinking'], {'type': 'enabled', 'budget_tokens': 16384});
    expect(body['max_tokens'], greaterThan(16384));
  });

  test('disables Anthropic thinking when level is none', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.anthropicMessages,
      baseUrl: '$baseUrl/anthropic',
    );
    final thinkingChat = OllamaChat(
      model: 'test-model',
      options: OllamaChatOptions(thinkingLevel: 'none'),
    );

    await collect(
      CustomApiService().chatStream([userMessage], chat: thinkingChat, provider: provider),
    );
    final body = jsonDecode(recordedRequests.single['body'] as String) as Map<String, dynamic>;
    expect(body['thinking'], {'type': 'disabled'});
  });

  test('falls back to configured model IDs when /models fails', () async {
    final provider = CustomApiProvider(
      id: 'test',
      name: 'Test',
      apiType: CustomApiType.openaiChatCompletions,
      baseUrl: '$baseUrl/bad/v1',
      modelIds: const ['my-model'],
    );

    final models = await CustomApiService().listModels(provider);
    expect(models.map((m) => m.name), ['my-model']);
  });
}
