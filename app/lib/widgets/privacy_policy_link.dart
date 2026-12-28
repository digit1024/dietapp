import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config.dart';
import '../core/config/test_keys.dart';
import 'off_attribution.dart';

/// The build's privacy policy URL (`--dart-define=PRIVACY_URL`). A provider only
/// so tests can set it; empty means this build has none.
final privacyUrlProvider = Provider<String>((ref) => AppConfig.privacyUrl);

/// Opens the privacy policy in a browser. Renders nothing when the build was
/// made without a `PRIVACY_URL`: no link is better than a dead one.
class PrivacyPolicyLink extends ConsumerWidget {
  const PrivacyPolicyLink({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = ref.watch(privacyUrlProvider);
    if (url.isEmpty) return const SizedBox.shrink();
    return TextButton.icon(
      key: TestKeys.privacyPolicyLink,
      // A web build may use a path ("/privacy") on the server it came from.
      onPressed: () => openExternalUrl(
        context,
        kIsWeb ? Uri.base.resolve(url).toString() : url,
      ),
      icon: const Icon(Icons.privacy_tip_outlined, size: 18),
      label: const Text('Privacy policy'),
    );
  }
}
