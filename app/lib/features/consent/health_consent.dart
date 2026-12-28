import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/privacy_policy_link.dart';
import '../onboarding/profile_provider.dart';

/// The version of the text below. Raise it together with
/// `HEALTH_CONSENT_VERSION` in server/app/profile.py when the text changes in
/// substance; the server refuses consent to any other version.
const healthConsentVersion = '1';

const healthConsentStatement =
    'I agree that Diet Tracker stores and uses this health data to calculate '
    'my targets.';

/// The explicit consent (GDPR Art. 9) that comes before any body or health
/// question: what is stored, why, who sees it, how to take it back, and a box
/// that is never ticked for the user.
class HealthConsentView extends ConsumerStatefulWidget {
  const HealthConsentView({
    super.key,
    required this.declineLabel,
    required this.onDecline,
    this.onAgreed,
    this.extra = const [],
  });

  /// Refusing must be as easy as agreeing, and must not cost the user the app.
  final String declineLabel;
  final Future<void> Function() onDecline;
  final VoidCallback? onAgreed;
  final List<Widget> extra;

  @override
  ConsumerState<HealthConsentView> createState() => _HealthConsentViewState();
}

class _HealthConsentViewState extends ConsumerState<HealthConsentView> {
  bool _ticked = false;
  bool _busy = false;
  String? _error;

  Future<void> _agree() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await ref.read(profileProvider.notifier).grantConsent();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error == null) widget.onAgreed?.call();
  }

  Future<void> _decline() async {
    setState(() => _busy = true);
    await widget.onDecline();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppText.ui(size: 14))),
        ],
      ),
    );
    return ListView(
      key: TestKeys.healthConsent,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text('Your health data', style: AppText.display(size: 28)),
        const SizedBox(height: 8),
        Text(
          'Personal targets need some data about your body. It is health data, '
          'so we ask for your agreement first.',
          style: AppText.ui(size: 14, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        point(
          Icons.list_alt_outlined,
          'What: sex, age, height, weight, activity, goal and diet style. If '
          'you choose to answer: pregnancy or breastfeeding, and a history of '
          'an eating disorder.',
        ),
        point(
          Icons.calculate_outlined,
          'Why: only to calculate your calorie and nutrient targets.',
        ),
        point(
          Icons.dns_outlined,
          'Where: on the server you are signed in to. Other users and the '
          "app's admin screens do not show it.",
        ),
        point(
          Icons.undo_outlined,
          'You can withdraw at any time in Settings → Health data. That deletes '
          'this data and keeps your meals.',
        ),
        const Align(
          alignment: Alignment.centerLeft,
          child: PrivacyPolicyLink(),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          key: TestKeys.healthConsentCheckbox,
          value: _ticked,
          onChanged: _busy
              ? null
              : (value) => setState(() => _ticked = value ?? false),
          title: Text(healthConsentStatement, style: AppText.ui(size: 14)),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              key: TestKeys.healthConsentError,
              style: AppText.ui(size: 13, color: scheme.error),
            ),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          key: TestKeys.healthConsentAgree,
          onPressed: _ticked && !_busy ? _agree : null,
          child: _busy
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Agree and continue'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: TestKeys.healthConsentDecline,
          onPressed: _busy ? null : _decline,
          child: Text(widget.declineLabel),
        ),
        ...widget.extra,
      ],
    );
  }
}

/// `/health-consent`: the same question for someone whose profile is older than
/// the consent. Opened from the Today card and from Settings.
class HealthConsentScreen extends ConsumerWidget {
  const HealthConsentScreen({super.key, this.from = '/today'});

  /// The tab to return to. Not a `pop()`: answering changes the profile, which
  /// refreshes the router, and that refresh would bring a popped page back.
  final String from;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void leave() => context.go(from);
    return Scaffold(
      appBar: AppBar(leading: BackButton(onPressed: leave)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: HealthConsentView(
              declineLabel: 'Not now',
              onDecline: () async => leave(),
              onAgreed: leave,
              extra: [
                const SizedBox(height: 8),
                TextButton(
                  key: TestKeys.healthConsentWithdraw,
                  onPressed: () async {
                    if (await confirmWithdrawConsent(context, ref) &&
                        context.mounted) {
                      leave();
                    }
                  },
                  child: Text(
                    'Delete my health profile instead',
                    style: AppText.ui(
                      size: 14,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Confirms, then withdraws the consent and deletes the health profile. Returns
/// true when the server did it.
Future<bool> confirmWithdrawConsent(BuildContext context, WidgetRef ref) async {
  final notifier = ref.read(profileProvider.notifier);
  final confirmed = await confirmDialog(
    context,
    title: 'Delete your health profile?',
    message:
        'This withdraws your consent and deletes your body data, goal and '
        'plan. Your daily targets go back to the defaults. Your meals stay.',
    confirmLabel: 'Delete profile',
    confirmKey: TestKeys.healthConsentWithdrawConfirm,
  );
  if (!confirmed) return false;
  final error = await notifier.withdrawConsent();
  if (error != null && context.mounted) {
    showAppSnackBar(context, error, isError: true);
  }
  return error == null;
}
