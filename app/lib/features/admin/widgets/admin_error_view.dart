import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/config/test_keys.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';

/// A 403 from any `/admin/*` call is the server telling us the signed-in
/// account is not an administrator (the role changed after login, or the route
/// was opened by hand). Render it as a clear "no access" message with a way
/// back — never as a generic failure with a pointless retry loop.
class AdminErrorView extends StatelessWidget {
  const AdminErrorView({
    super.key,
    required this.error,
    this.onRetry,
    this.title = 'Cannot load administration data',
  });

  final Object error;
  final VoidCallback? onRetry;
  final String title;

  @override
  Widget build(BuildContext context) {
    final api = error is ApiException ? error as ApiException : null;
    final forbidden = api?.statusCode == 403 || api?.code == 'forbidden';
    if (forbidden) {
      return Center(
        key: TestKeys.adminAccessDenied,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline,
                size: 44,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                'Administrator access required',
                style: AppText.ui(size: 16, weight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                api?.message ?? 'You do not have access to the admin panel.',
                textAlign: TextAlign.center,
                style: AppText.ui(
                  size: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _back(context),
                child: const Text('Back'),
              ),
            ],
          ),
        ),
      );
    }
    return ErrorView(
      title: title,
      message: api?.message ?? '$error',
      onRetry: onRetry,
    );
  }

  void _back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings');
    }
  }
}
