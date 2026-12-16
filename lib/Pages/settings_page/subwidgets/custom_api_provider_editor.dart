import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:reins/Models/custom_api_provider.dart';
import 'package:reins/Models/ollama_exception.dart';
import 'package:reins/Services/custom_api_service.dart';
import 'package:reins/Services/provider_store.dart';

class _HeaderEntry {
  final TextEditingController keyController = TextEditingController();
  final TextEditingController valueController = TextEditingController();

  _HeaderEntry();

  _HeaderEntry.withValues(String key, String value) {
    keyController.text = key;
    valueController.text = value;
  }

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

class CustomApiProviderEditor extends StatefulWidget {
  final CustomApiProvider? provider;

  const CustomApiProviderEditor({super.key, this.provider});

  @override
  State<CustomApiProviderEditor> createState() => _CustomApiProviderEditorState();
}

class _CustomApiProviderEditorState extends State<CustomApiProviderEditor> {
  final _nameController = TextEditingController();
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _modelsController = TextEditingController();
  final _headers = <_HeaderEntry>[];

  CustomApiType _apiType = CustomApiType.openaiChatCompletions;
  bool _obscureApiKey = true;
  bool _isTesting = false;

  bool get _isEditing => widget.provider != null;

  @override
  void initState() {
    super.initState();

    final provider = widget.provider;
    if (provider != null) {
      _nameController.text = provider.name;
      _baseUrlController.text = provider.baseUrl;
      _apiKeyController.text = provider.apiKey;
      _modelsController.text = provider.modelIds.join('\n');
      _apiType = provider.apiType;
      for (final entry in provider.headers.entries) {
        _headers.add(_HeaderEntry.withValues(entry.key, entry.value));
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelsController.dispose();
    for (final header in _headers) {
      header.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Edit Custom API Server' : 'Add Custom API Server'),
        actions: [
          if (_isEditing)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete',
              onPressed: _deleteProvider,
            ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Provider Name',
                  border: OutlineInputBorder(),
                ),
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<CustomApiType>(
                key: ValueKey(_apiType),
                initialValue: _apiType,
                decoration: const InputDecoration(
                  labelText: 'API Type',
                  border: OutlineInputBorder(),
                ),
                items: CustomApiType.values
                    .map(
                      (type) => DropdownMenuItem(
                        value: type,
                        child: Text(type.label),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _apiType = value);
                  }
                },
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _baseUrlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  hintText: 'https://api.example.com/v1',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _apiKeyController,
                obscureText: _obscureApiKey,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  helperText: 'Stored locally on this device.',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureApiKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Custom Headers',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add Header'),
                    onPressed: () {
                      setState(() => _headers.add(_HeaderEntry()));
                    },
                  ),
                ],
              ),
              for (var i = 0; i < _headers.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _headers[i].keyController,
                          decoration: const InputDecoration(
                            labelText: 'Header Name',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _headers[i].valueController,
                          decoration: const InputDecoration(
                            labelText: 'Value',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          setState(() {
                            _headers.removeAt(i).dispose();
                          });
                        },
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              TextField(
                controller: _modelsController,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Model IDs',
                  helperText: 'One model ID per line. Leave empty to auto-discover from /models.',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: _isTesting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_tethering),
                      label: const Text('Test Connection'),
                      onPressed: _isTesting ? null : _testConnection,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('Save'),
                      onPressed: _save,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String? _validate() {
    if (_nameController.text.trim().isEmpty) {
      return 'Please enter a provider name.';
    }

    final baseUrl = _baseUrlController.text.trim();
    if (baseUrl.isEmpty) {
      return 'Please enter a base URL.';
    }
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return 'Invalid base URL. Use http(s)://host[:port][/path]';
    }

    for (final header in _headers) {
      final key = header.keyController.text.trim();
      final value = header.valueController.text.trim();
      if (key.isEmpty && value.isNotEmpty) {
        return 'Please enter a name for each custom header.';
      }
    }

    return null;
  }

  CustomApiProvider _buildProvider() {
    final headers = <String, String>{};
    for (final header in _headers) {
      final key = header.keyController.text.trim();
      if (key.isEmpty) continue;
      headers[key] = header.valueController.text.trim();
    }

    final modelIds = _modelsController.text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();

    return CustomApiProvider(
      id: widget.provider?.id ?? const Uuid().v4(),
      name: _nameController.text.trim(),
      apiType: _apiType,
      baseUrl: _baseUrlController.text.trim(),
      apiKey: _apiKeyController.text.trim(),
      headers: headers,
      modelIds: modelIds,
    );
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        showCloseIcon: true,
        backgroundColor: isError ? Colors.red : Colors.green,
      ),
    );
  }

  Future<void> _testConnection() async {
    final validationError = _validate();
    if (validationError != null) {
      _showMessage(validationError, isError: true);
      return;
    }

    setState(() => _isTesting = true);
    try {
      final ids = await CustomApiService().discoverModelIds(_buildProvider());
      if (ids.isNotEmpty && _modelsController.text.trim().isEmpty) {
        _modelsController.text = ids.join('\n');
      }
      _showMessage(
        ids.isEmpty
            ? 'Connection successful, but /models returned no models.'
            : 'Connection successful. Found ${ids.length} models.',
      );
    } on OllamaException catch (error) {
      _showMessage(error.message, isError: true);
    } catch (_) {
      _showMessage('Connection failed. Check the server URL and settings.', isError: true);
    } finally {
      if (mounted) {
        setState(() => _isTesting = false);
      }
    }
  }

  Future<void> _save() async {
    final validationError = _validate();
    if (validationError != null) {
      _showMessage(validationError, isError: true);
      return;
    }

    final provider = _buildProvider();
    await ProviderStore.saveProvider(provider);
    await ProviderStore.setActiveProvider(provider.id);

    if (mounted) {
      Navigator.of(context).pop(provider);
    }
  }

  Future<void> _deleteProvider() async {
    final provider = widget.provider;
    if (provider == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Custom API Server?'),
        content: Text('Remove "${provider.name}" and its configuration from this device?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ProviderStore.deleteProvider(provider.id);
      if (mounted) {
        Navigator.of(context).pop();
      }
    }
  }
}
