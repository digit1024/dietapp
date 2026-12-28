import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../../theme.dart';
import '../../widgets/themed_artwork.dart';

/// Where the user came from, which only changes the copy — never the visuals.
///
/// `unknown` exists for a deep link/reload with no `source` (or an unexpected
/// one): the screen still has to say something true without context.
enum ApprovalPendingSource {
  /// `201` from `/register`: the request was received.
  register,

  /// `403 account_pending` from `/login`: the password was verified, but no
  /// token was issued.
  login,

  /// No (or unrecognised) `source` parameter.
  unknown;

  /// Parses the route's `source` query parameter.
  static ApprovalPendingSource fromWire(String? raw) => switch (raw) {
    'register' => ApprovalPendingSource.register,
    'login' => ApprovalPendingSource.login,
    _ => ApprovalPendingSource.unknown,
  };
}

/// The single "Approval pending" screen (`docs/REGISTRATION_FLOWS.md` §5).
///
/// One visual, three copy variants. It never implies email confirmation or a
/// finished account: the artwork is a user + hourglass + empty shield, there is
/// no success check, no confetti, and no "you're all set".
class PendingApprovalScreen extends StatelessWidget {
  const PendingApprovalScreen({
    super.key,
    this.source = ApprovalPendingSource.unknown,
    this.username,
  });

  final ApprovalPendingSource source;

  /// The account awaiting approval, when the caller knew it. Carried through
  /// the URL so a reload keeps its context; never displayed as a credential.
  final String? username;

  /// The body copy for each entry point (§5.1 / §5.2), plus the generic one for
  /// a link with no context.
  String get _body => switch (source) {
    ApprovalPendingSource.register =>
      'Your registration request was received. An administrator needs to '
          'approve your account before you can sign in.',
    ApprovalPendingSource.login =>
      'Your username and password are correct. An administrator still needs '
          'to approve your account before you can sign in.',
    ApprovalPendingSource.unknown =>
      'Your account is waiting for an administrator to approve it. You can '
          'sign in once it has been approved.',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // 96–160 px on a phone, larger where there is room (artwork README). The
    // hero is the only flexible element, so a short viewport shrinks it first.
    final heroSize = (width * 0.34).clamp(112.0, 180.0);
    final theme = Theme.of(context).brightness == Brightness.dark
        ? 'dark'
        : 'light';

    return Scaffold(
      key: TestKeys.pendingScreen,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: ExcludeSemantics(
                      key: TestKeys.pendingHero,
                      // Decorative only: the heading and body carry the state,
                      // so the illustration is invisible to screen readers.
                      child: SvgPicture.asset(
                        'assets/illustrations/registration/$theme/'
                        'account_pending.svg',
                        width: heroSize,
                        height: heroSize,
                        fit: BoxFit.contain,
                        colorMapper: ThemedArtwork(scheme),
                        excludeFromSemantics: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  // A calm fade on entry; instant under reduced motion.
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: 1),
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 320),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) =>
                        Opacity(opacity: value, child: child),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Approval pending',
                          textAlign: TextAlign.center,
                          style: AppText.display(size: 30),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _body,
                          textAlign: TextAlign.center,
                          style: AppText.ui(size: 15, color: scheme.onSurface),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'No action is needed from you right now.',
                          textAlign: TextAlign.center,
                          style: AppText.ui(
                            size: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  FilledButton(
                    key: TestKeys.pendingBackToLogin,
                    onPressed: () => context.go('/login'),
                    child: const Text('Back to sign in'),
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
