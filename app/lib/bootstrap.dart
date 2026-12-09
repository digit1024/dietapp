import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/auth/auth_provider.dart';
import 'core/auth/auth_storage.dart';
import 'data/repositories/goals_repository.dart';

/// Starts the app; used by `main()` and by the integration-test harness.
///
/// Persisted state is read once here, before `runApp`, and injected into the
/// Notifiers through their constructors. Nothing downstream has to expose a
/// loading state, so the router's redirect is correct on the very first frame.
Future<void> bootstrapApp() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storage = await AuthStorage.create();
  final session = AuthState(
    baseUrl: storage.getBaseUrl(),
    token: await storage.getToken(),
  );
  final goals = await const GoalsRepository().load();

  runApp(
    ProviderScope(
      overrides: [
        authStorageProvider.overrideWithValue(storage),
        authStateProvider.overrideWith(() => AuthNotifier(session)),
        goalsProvider.overrideWith(
          () => GoalsNotifier(goals, const GoalsRepository()),
        ),
      ],
      child: const DietApp(),
    ),
  );
}
