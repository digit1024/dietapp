import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'config.dart';
import 'core/auth/auth_provider.dart';
import 'features/composer/composer_common.dart';
import 'features/onboarding/profile_provider.dart';
import 'features/settings/appearance_provider.dart';
import 'router.dart';
import 'theme.dart';

class DietApp extends ConsumerWidget {
  const DietApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Composer leftovers are account-bound: on sign-out (or account switch)
    // the recents cache clears and foreign drafts are purged (B1/F6).
    ref.watch(composerSessionGuardProvider);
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

    final look = ref.watch(appearanceProvider);
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: themeData(brightness: Brightness.light, theme: look.theme),
      darkTheme: themeData(
        brightness: Brightness.dark,
        theme: look.theme,
        pureBlack: look.pureBlack,
      ),
      // Read from the device before the first frame, so nothing flashes.
      themeMode: look.mode,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
