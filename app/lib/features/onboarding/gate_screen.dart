import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../account/account_actions.dart';
import 'profile_provider.dart';

/// The gate: shown while the profile check is unresolved, and when it failed
/// with no cached answer. It never renders Today (no default-target flash):
/// once the server answers pending/done the router immediately redirects.
class GateScreen extends ConsumerWidget {
  const GateScreen({super.key, this.from = '/today'});

  /// The local path to return to after onboarding; the router carries it
  /// through `/gate` → `/onboarding`.
  final String from;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider);
    final scheme = Theme.of(context).colorScheme;
    // Pending + offline is the same dead end as an unresolved check: the
    // wizard cannot save, so offer Retry instead of letting the user in.
    final connectionNeeded =
        profile.status == ProfileGateStatus.unavailable ||
        (profile.offline && profile.status != ProfileGateStatus.done);

    return Scaffold(
      key: TestKeys.gateScreen,
      // Settings is unreachable from here, so signing out and deleting the
      // account must be possible without it.
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        automaticallyImplyLeading: false,
        actions: const [AccountMenuButton(), SizedBox(width: 8)],
      ),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: connectionNeeded
                  ? Column(
                      key: TestKeys.gateError,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.cloud_off, size: 44, color: scheme.error),
                        const SizedBox(height: 12),
                        Text(
                          profile.offline
                              ? 'Connection needed to finish setup'
                              : 'Could not check your setup',
                          textAlign: TextAlign.center,
                          style: AppText.ui(size: 17, weight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          profile.error ??
                              'We could not check your setup. Connect to the '
                                  'internet and try again.',
                          textAlign: TextAlign.center,
                          style: AppText.ui(
                            size: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton(
                          key: TestKeys.gateRetry,
                          onPressed: () =>
                              ref.read(profileProvider.notifier).retry(),
                          child: const Text('Retry'),
                        ),
                      ],
                    )
                  : Column(
                      key: TestKeys.gateSplash,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(key: TestKeys.loading),
                        const SizedBox(height: 16),
                        Text(
                          'Checking your setup…',
                          style: AppText.ui(
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
