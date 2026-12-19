import 'package:flutter/material.dart';

import '../core/config/test_keys.dart';
import '../domain/models/daily_summary.dart';
import '../theme.dart';

/// Human-readable label for a server-derived `meal_type`.
String mealTypeLabel(String type) => switch (type) {
  'breakfast' => 'Breakfast',
  'lunch' => 'Lunch',
  'snack' => 'Snack',
  'dinner' => 'Dinner',
  _ => 'Other',
};

/// The standard surface: a themed [Card] with consistent padding.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final card = Card(
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null) return card;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Inline explanation shown by BOTH food-search surfaces when the typed query
/// is below the server's trigram floor (P5 min-3 gate; docs/STACK.md §4 —
/// such queries answer ([], 0) server-side, so the client must not fire them).
/// The English copy is deliberate: the app has no l10n yet (and the sentence
/// is language-agnostic — it speaks about letter COUNT, not a locale).
class SearchMinLengthNotice extends StatelessWidget {
  const SearchMinLengthNotice({super.key});

  static const text = 'Type at least 3 letters to search.';

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        text,
        key: TestKeys.searchMinLengthHint,
        style: AppText.ui(
          size: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Small uppercase label introducing a section, with an optional trailing widget.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Row(
        children: [
          Text(
            text.toUpperCase(),
            style: AppText.ui(
              size: 12,
              weight: FontWeight.w700,
              letterSpacing: 1.0,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

/// Icon + value + label, used for the secondary nutrition totals.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.icon,
    required this.color,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final Color color;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(height: 6),
        Text(value, style: AppText.ui(size: 16, weight: FontWeight.w700)),
        Text(
          label,
          style: AppText.ui(
            size: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Counts up to [value] whenever it changes, so totals animate instead of jumping.
class AnimatedCount extends StatefulWidget {
  const AnimatedCount(
    this.value, {
    super.key,
    this.decimals = 0,
    this.suffix = '',
    required this.style,
  });

  final double value;
  final int decimals;
  final String suffix;
  final TextStyle style;

  @override
  State<AnimatedCount> createState() => _AnimatedCountState();
}

class _AnimatedCountState extends State<AnimatedCount>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  late Animation<double> _animation = _tween(0.0, widget.value);

  Animation<double> _tween(double begin, double end) => Tween(
    begin: begin,
    end: end,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didUpdateWidget(AnimatedCount oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _animation = _tween(oldWidget.value, widget.value);
      _controller
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (_, _) => Text(
        _animation.value.toStringAsFixed(widget.decimals) + widget.suffix,
        style: widget.style,
      ),
    );
  }
}

/// Placeholder for "nothing here (yet)". An optional [action] turns it into
/// a call to action (P3: the search empty state offers the barcode scanner).
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    this.icon = Icons.restaurant_outlined,
    this.message,
    this.action,
  });

  final String title;
  final IconData icon;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(title, style: AppText.ui(size: 16, weight: FontWeight.w600)),
          if (message != null) ...[
            const SizedBox(height: 4),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
  }
}

/// Shared failure view: what went wrong, a retry, and — when the session died —
/// a way back to the login screen.
class ErrorView extends StatelessWidget {
  const ErrorView({
    super.key,
    required this.message,
    this.onRetry,
    this.onReauth,
    this.title = 'Something went wrong',
  });

  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onReauth;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off, size: 44, color: scheme.error),
            const SizedBox(height: 12),
            Text(title, style: AppText.ui(size: 16, weight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('Retry')),
            ],
            if (onReauth != null) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: onReauth,
                child: const Text('Sign in again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// First code point of [name], uppercased. Uses runes so a non-BMP character
/// (an emoji username) does not turn into a lone surrogate.
String _initialOf(String name) => name.runes.isEmpty
    ? '?'
    : String.fromCharCode(name.runes.first).toUpperCase();

/// Header chip showing who is signed in, with a log-out action. Replaces the
/// API-key badge the React client used to render.
class UserBadge extends StatelessWidget {
  const UserBadge({super.key, required this.username, required this.onLogout});

  final String username;
  final VoidCallback onLogout;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = username.isEmpty ? 'Signed in' : username;
    return PopupMenuButton<String>(
      tooltip: name,
      onSelected: (_) => onLogout(),
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'logout', child: Text('Log out')),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: scheme.primaryContainer,
              child: Text(
                _initialOf(name),
                style: AppText.ui(
                  size: 13,
                  weight: FontWeight.w700,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui(size: 13, weight: FontWeight.w600),
              ),
            ),
            Icon(
              Icons.arrow_drop_down,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// The app's toast: a three-second [SnackBar], matching the React client's
/// success/error notifications.
void showAppSnackBar(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
        backgroundColor: isError ? scheme.error : null,
      ),
    );
}

/// Meal-type choice chips. `meal_type` itself is derived by the server from the
/// meal's time; picking a type here sets [Meal.defaultTimeForType] as the time,
/// and [onChanged] reports the chosen type so the caller can do that.
class MealTypeSelector extends StatelessWidget {
  const MealTypeSelector({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final type in DailySummary.mealTypeOrder)
          ChoiceChip(
            key: TestKeys.mealType(type),
            label: Text(mealTypeLabel(type)),
            selected: type == selected,
            onSelected: (_) => onChanged(type),
          ),
      ],
    );
  }
}

/// A destructive-action confirmation. Returns false when dismissed.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  Key? confirmKey,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title, style: AppText.display(size: 20)),
      content: Text(message, style: AppText.ui(size: 14)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: confirmKey,
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
