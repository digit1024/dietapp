import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/auth/auth_provider.dart';
import 'core/auth/auth_storage.dart';

/// Starts the app; used by [main] and integration tests.
Future<void> bootstrapApp({
  String? baseUrl,
  String? apiKey,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  final storage = await AuthStorage.create();

  if (baseUrl != null) {
    await storage.saveBaseUrl(baseUrl);
  }
  if (apiKey != null && apiKey.isNotEmpty) {
    await storage.saveApiKey(apiKey);
  }

  runApp(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
      ],
      child: const DietApp(),
    ),
  );
}
