import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/config/test_keys.dart';
import '../../../domain/models/registration_flag.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../admin_providers.dart';

/// The instance-wide self-registration switch
/// (`GET`/`POST /api/v1/admin/registration`).
///
/// It lives outside the three tabs because it is not a list: it decides what
/// the login screen offers every visitor, so both directions ask for a
/// confirmation, and the switch only ever shows a value the server confirmed.
/// Registration being off is also the safe default, so nothing here infers the
/// flag from a failed request.
class AdminRegistrationCard extends ConsumerStatefulWidget {
  const AdminRegistrationCard({super.key});

  @override
  ConsumerState<AdminRegistrationCard> createState() =>
      _AdminRegistrationCardState();
}

class _AdminRegistrationCardState extends ConsumerState<AdminRegistrationCard> {
  /// The enable confirmation (docs/REGISTRATION_FLOWS.md §7.2).
  static const _enableWarning =
      'Anyone who can reach this server will be able to request an account. '
      'Captcha and email confirmation are not enabled. Continue only on a '
      'private or trusted deployment.';

  /// The same, when nobody reviews the sign-ups.
  static const _enableAutomaticWarning =
      'Anyone who can reach this server will be able to create an account and '
      'use it at once. Captcha and email confirmation are not enabled; daily '
      'sign-up limits apply.';

  /// Both, on a server that wants a proven email address.
  static const _enableConfirmedWarning =
      'Anyone who can reach this server and confirms an email address will be '
      'able to request an account. Captcha is not enabled; daily sign-up '
      'limits apply.';
  static const _enableConfirmedAutomaticWarning =
      'Anyone who can reach this server and confirms an email address will be '
      'able to use it at once. Captcha is not enabled; daily sign-up limits '
      'apply.';

  static const _automaticWarning =
      'New accounts will work at once, without your review. Accounts already '
      'waiting stay pending until you approve them.';
  static const _manualWarning =
      'New accounts will wait for your approval. Existing accounts are not '
      'affected.';

  /// The disable confirmation (§7.3).
  static const _disableWarning =
      'New registrations will stop immediately. Accounts already pending '
      'approval remain pending.';

  /// A write — or the re-read that follows it — is in flight.
  bool _busy = false;

  /// The last failure this card caused. Kept locally so the card never reads a
  /// shared error slot another admin action may have written.
  String? _error;

  Future<void> _requestChange(bool enabled) async {
    final automatic =
        ref.read(adminRegistrationProvider).value?.automatic == true;
    final confirmsEmail =
        ref.read(adminMailProvider).value?.verificationRequired ?? false;
    final confirmed = await confirmDialog(
      context,
      title: enabled
          ? 'Enable self-registration?'
          : 'Disable self-registration?',
      message: !enabled
          ? _disableWarning
          : switch ((confirmsEmail, automatic)) {
              (true, true) => _enableConfirmedAutomaticWarning,
              (true, false) => _enableConfirmedWarning,
              (false, true) => _enableAutomaticWarning,
              (false, false) => _enableWarning,
            },
      confirmLabel: enabled ? 'Enable registration' : 'Disable registration',
      confirmKey: enabled
          ? TestKeys.adminRegistrationEnableConfirm
          : TestKeys.adminRegistrationDisableConfirm,
    );
    // A dismissed dialog is not a failure: nothing was sent, so nothing moved.
    if (!confirmed || !mounted) return;
    await _apply(enabled);
  }

  Future<void> _requestApproval(bool enabled, bool automatic) async {
    final confirmed = await confirmDialog(
      context,
      title: automatic ? 'Approve automatically?' : 'Review new accounts?',
      message: automatic ? _automaticWarning : _manualWarning,
      confirmLabel: 'Change',
      confirmKey: TestKeys.adminRegistrationApprovalConfirm,
    );
    if (!confirmed || !mounted) return;
    await _apply(enabled, automatic: automatic);
  }

  Future<void> _apply(bool enabled, {bool? automatic}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final actions = ref.read(adminActionsProvider.notifier);
    final confirmed = await actions.setRegistrationFlag(
      enabled,
      automatic: automatic,
    );
    if (!mounted) return;
    if (confirmed == null) {
      setState(() {
        _busy = false;
        _error =
            ref.read(adminActionsProvider).error ??
            "Couldn't reach the server. Check your connection and try again.";
      });
      return;
    }
    // The action invalidated the provider; hold the switch disabled until the
    // re-read lands so the card never presents the pre-toggle value as the
    // current one. A failed re-read leaves an error with Retry instead of a
    // stale "saved" state.
    try {
      await ref.read(adminRegistrationProvider.future);
      if (!mounted) return;
      setState(() => _busy = false);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _messageFor(error);
      });
    }
  }

  void _retry() {
    setState(() => _error = null);
    ref.invalidate(adminRegistrationProvider);
  }

  /// The server's refusal verbatim when it sent one; connectivity copy
  /// otherwise. Never a claim about who disabled what.
  String _messageFor(Object error) => error is ApiException
      ? error.message
      : "Couldn't reach the server. Check your connection and try again.";

  /// A fetch failure is reported as an error, not as "registration is off".
  String? _loadError(AsyncValue<RegistrationFlag> flagAsync) =>
      flagAsync.hasError ? _messageFor(flagAsync.error!) : null;

  @override
  Widget build(BuildContext context) {
    final flagAsync = ref.watch(adminRegistrationProvider);
    final scheme = Theme.of(context).colorScheme;
    final enabled = flagAsync.value?.enabled;
    final automatic = flagAsync.value?.automatic;
    final error = _error ?? _loadError(flagAsync);
    // Nothing confirmed yet and nothing failed: the first fetch is in flight.
    final checking = enabled == null && error == null;

    return AppCard(
      key: TestKeys.adminRegistrationCard,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Self-registration',
                      style: AppText.ui(size: 15, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    if (enabled != null)
                      _StatusPill(enabled: enabled)
                    else if (checking)
                      Text(
                        'Checking…',
                        style: AppText.ui(
                          size: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (enabled != null) ...[
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(right: 10),
                    child: SizedBox(
                      height: 16,
                      width: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                Switch(
                  key: TestKeys.adminRegistrationSwitch,
                  value: enabled,
                  // Disabled while the request (and the re-read after it) is in
                  // flight — the switch is never ahead of the server.
                  onChanged: _busy ? null : _requestChange,
                ),
              ] else if (checking)
                const Padding(
                  padding: EdgeInsets.only(right: 12, top: 4, bottom: 4),
                  child: SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Changes take effect immediately for new signups.',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          // An older server has no approval mode to choose.
          if (enabled != null && automatic != null) ...[
            const SizedBox(height: 10),
            Text(
              'New accounts',
              style: AppText.ui(size: 13, weight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              key: TestKeys.adminRegistrationApproval,
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: false, label: Text('Need approval')),
                ButtonSegment(value: true, label: Text('Work at once')),
              ],
              selected: {automatic},
              onSelectionChanged: _busy
                  ? null
                  : (choice) => _requestApproval(enabled, choice.first),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 8),
            _ErrorBlock(message: error, onRetry: _busy ? null : _retry),
          ],
        ],
      ),
    );
  }
}

/// "On" / "Off". Off is neutral, not an error: registration being closed is a
/// supported configuration, not a fault.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = enabled
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final foreground = enabled
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        enabled ? 'On' : 'Off',
        style: AppText.ui(size: 11, weight: FontWeight.w700, color: foreground),
      ),
    );
  }
}

/// An inline failure with a Retry: the card keeps the last confirmed status
/// above it, so the admin can see the switch did not move.
class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: TestKeys.adminRegistrationError,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.cloud_off, size: 16, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
        TextButton(
          key: TestKeys.adminRegistrationRetry,
          onPressed: onRetry,
          child: const Text('Retry'),
        ),
      ],
    );
  }
}
