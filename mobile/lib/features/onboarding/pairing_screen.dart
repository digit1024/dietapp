import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/config/env.dart';
import '../../core/config/test_keys.dart';
import '../../data/repositories/auth_repository.dart';

class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  final _urlController = TextEditingController(text: kDefaultApiBaseUrl);
  final _codeController = TextEditingController();
  final _keyController = TextEditingController();
  bool _loading = false;
  String? _error;
  bool _useManualKey = false;

  @override
  void dispose() {
    _urlController.dispose();
    _codeController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ok = await ref
          .read(authRepositoryProvider)
          .healthCheck(_urlController.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? 'Server reachable' : 'Server did not respond OK'),
        ),
      );
    } catch (e) {
      setState(() => _error = 'Cannot reach server. Check URL and network.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _continue() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final baseUrl = _urlController.text.trim();
    try {
      if (_useManualKey) {
        final key = _keyController.text.trim();
        if (key.isEmpty) {
          setState(() {
            _error = 'Enter an API key';
            _loading = false;
          });
          return;
        }
        await ref.read(authStateProvider.notifier).saveCredentials(
              baseUrl: baseUrl,
              apiKey: key,
            );
      } else {
        final code = _codeController.text.trim();
        if (code.length != 6) {
          setState(() {
            _error = 'Enter a 6-digit pairing code';
            _loading = false;
          });
          return;
        }
        final result = await ref.read(authRepositoryProvider).pair(
              baseUrl: baseUrl,
              code: code,
              deviceLabel: 'Android Diet App',
            );
        await ref.read(authStateProvider.notifier).saveCredentials(
              baseUrl: baseUrl,
              apiKey: result['apiKey'] as String,
            );
      }
      if (mounted) context.go('/today');
    } catch (e) {
      setState(() {
        _error = e is ApiException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to server')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Connect to your Diet Tracker server',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              'Emulator default: $kDefaultApiBaseUrl',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _urlController,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'http://10.0.2.2:5000',
              ),
              keyboardType: TextInputType.url,
            ),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Pairing code')),
                ButtonSegment(value: true, label: Text('API key')),
              ],
              selected: {_useManualKey},
              onSelectionChanged: (s) =>
                  setState(() => _useManualKey = s.first),
            ),
            const SizedBox(height: 16),
            if (_useManualKey)
              TextField(
                controller: _keyController,
                decoration: const InputDecoration(
                  labelText: 'API key',
                  hintText: 'dk_...',
                ),
                obscureText: true,
              )
            else
              TextField(
                controller: _codeController,
                decoration: const InputDecoration(
                  labelText: 'Pairing code',
                  hintText: '6 digits',
                ),
                keyboardType: TextInputType.number,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              MaterialBanner(
                content: Text(_error!),
                leading: const Icon(Icons.error_outline, color: Colors.red),
                actions: [
                  TextButton(
                    onPressed: () => setState(() => _error = null),
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            FilledButton.tonal(
              key: TestKeys.pairingTestConnection,
              onPressed: _loading ? null : _testConnection,
              child: const Text('Test connection'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: TestKeys.pairingContinue,
              onPressed: _loading ? null : _continue,
              child: _loading
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Continue'),
            ),
          ],
        ),
      ),
    );
  }
}
