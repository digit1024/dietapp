import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'config.dart';
import 'core/auth/auth_provider.dart';
import 'features/onboarding/profile_provider.dart';
import 'features/settings/settings_provider.dart';
import 'router.dart';
import 'theme.dart';

class DietApp extends ConsumerWidget {
  const DietApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Nudge the router when the session changes; the redirect does the rest.
    ref.listen(
      isLoggedInProvider,
      (_, _) => ref.read(routerRefreshProvider).value++,
    );
    // The onboarding gate (unknown → pending/done/unavailable) also changes
    // where the user is allowed to be.
    ref.listen(
      profileProvider,
      (_, _) => ref.read(routerRefreshProvider).value++,
    );

    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: themeData(brightness: Brightness.light),
      darkTheme: themeData(brightness: Brightness.dark),
      // Server-backed preference (cached locally before the first frame, so
      // there is no theme flash on startup).
      themeMode: ref.watch(themeModeProvider),
      routerConfig: ref.watch(routerProvider),
    );
  }
}
