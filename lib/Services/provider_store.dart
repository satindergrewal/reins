import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:reins/Models/custom_api_provider.dart';

/// Reads and writes active server configuration from the Hive settings box.
///
/// The Ollama server remains stored under the legacy `serverAddress` key.
/// Custom API providers are stored as a JSON list under `customProviders`,
/// and `activeProviderId` selects one of them (null means Ollama).
class ProviderStore {
  static const String ollamaProviderId = '__ollama__';
  static const String serverAddressKey = 'serverAddress';
  static const String providersKey = 'customProviders';
  static const String activeProviderKey = 'activeProviderId';

  static const List<String> watchedKeys = [
    serverAddressKey,
    providersKey,
    activeProviderKey,
  ];

  static Box get _box => Hive.box('settings');

  static String? get ollamaServerAddress {
    final value = _box.get(serverAddressKey);
    return value is String && value.trim().isNotEmpty ? value : null;
  }

  static List<CustomApiProvider> get customProviders {
    final raw = _box.get(providersKey);
    if (raw is! String || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => CustomApiProvider.fromMap(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static String? get activeProviderId {
    final value = _box.get(activeProviderKey);
    return value is String && value.isNotEmpty ? value : null;
  }

  static CustomApiProvider? get activeCustomProvider {
    final id = activeProviderId;
    if (id == null) return null;
    for (final provider in customProviders) {
      if (provider.id == id) return provider;
    }
    return null;
  }

  static bool get isOllamaActive => activeCustomProvider == null;

  static bool get isConfigured {
    final custom = activeCustomProvider;
    if (custom != null) return custom.baseUrl.trim().isNotEmpty;
    return ollamaServerAddress != null;
  }

  static Future<void> saveProvider(CustomApiProvider provider) async {
    final providers = customProviders;
    final index = providers.indexWhere((p) => p.id == provider.id);
    if (index >= 0) {
      providers[index] = provider;
    } else {
      providers.add(provider);
    }
    await _box.put(
      providersKey,
      jsonEncode(providers.map((p) => p.toMap()).toList()),
    );
  }

  static Future<void> deleteProvider(String id) async {
    final providers = customProviders..removeWhere((p) => p.id == id);
    await _box.put(
      providersKey,
      jsonEncode(providers.map((p) => p.toMap()).toList()),
    );
    if (activeProviderId == id) {
      await _box.put(activeProviderKey, null);
    }
  }

  static Future<void> setActiveProvider(String? id) async {
    await _box.put(activeProviderKey, id);
  }

  /// Stable key used to cache fetched model lists per server configuration.
  static String get activeServerCacheKey {
    final custom = activeCustomProvider;
    if (custom != null) {
      return 'custom:${custom.id}:${custom.baseUrl}:${custom.modelIds.join(',')}';
    }
    return 'ollama:${ollamaServerAddress ?? 'default'}';
  }
}
