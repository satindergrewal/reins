enum CustomApiType {
  openaiChatCompletions('openai-chat-completions', 'OpenAI Chat Completions'),
  openaiResponses('openai-responses', 'OpenAI Responses'),
  anthropicMessages('anthropic-messages', 'Anthropic Messages');

  final String configValue;
  final String label;

  const CustomApiType(this.configValue, this.label);

  static CustomApiType fromConfigValue(String value) {
    return CustomApiType.values.firstWhere(
      (type) => type.configValue == value,
      orElse: () => CustomApiType.openaiChatCompletions,
    );
  }
}

/// A user-configured custom API server (OpenAI or Anthropic compatible).
class CustomApiProvider {
  final String id;
  final String name;
  final CustomApiType apiType;
  final String baseUrl;
  final String apiKey;
  final Map<String, String> headers;
  final List<String> modelIds;

  const CustomApiProvider({
    required this.id,
    required this.name,
    required this.apiType,
    required this.baseUrl,
    this.apiKey = '',
    this.headers = const {},
    this.modelIds = const [],
  });

  CustomApiProvider copyWith({
    String? name,
    CustomApiType? apiType,
    String? baseUrl,
    String? apiKey,
    Map<String, String>? headers,
    List<String>? modelIds,
  }) {
    return CustomApiProvider(
      id: id,
      name: name ?? this.name,
      apiType: apiType ?? this.apiType,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      headers: headers ?? this.headers,
      modelIds: modelIds ?? this.modelIds,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'apiType': apiType.configValue,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'headers': headers,
        'modelIds': modelIds,
      };

  factory CustomApiProvider.fromMap(Map<String, dynamic> map) {
    return CustomApiProvider(
      id: map['id'] as String,
      name: map['name'] as String? ?? 'Custom API',
      apiType: CustomApiType.fromConfigValue(map['apiType'] as String? ?? ''),
      baseUrl: map['baseUrl'] as String? ?? '',
      apiKey: map['apiKey'] as String? ?? '',
      headers: Map<String, String>.from(map['headers'] as Map? ?? const {}),
      modelIds: List<String>.from(map['modelIds'] as List? ?? const []),
    );
  }
}
