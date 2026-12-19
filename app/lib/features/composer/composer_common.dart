import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_provider.dart';
import '../../domain/models/food_history.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/recipe.dart';
import 'composer_draft.dart';

/// Outcome of a successful composer save, handed to the mounting surface
/// (sheet pop result / embedded host callback).
class ComposerSaved {
  const ComposerSaved({
    this.meal,
    this.template,
    required this.wasEdit,
    required this.isTemplate,
  });

  final Meal? meal;
  final Recipe? template;
  final bool wasEdit;
  final bool isTemplate;
}

/// Pop sentinel: the back ladder kept a device-local draft. The CALLER (not
/// the dying sheet) shows the "Draft kept — reopen" snackbar — an inner
/// messenger would be disposed with the route.
class ComposerDraftKept {
  const ComposerDraftKept();
}

/// Pop payload the barcode-miss screen sends back to a composer that started
/// the scan: open the custom-food form (optionally pre-named).
class ComposerMissCustom {
  const ComposerMissCustom({this.name});
  final String? name;
}

/// The empty-state "recent chips already visible" cache: the LAST recall
/// payload this session received — either from `GET /api/v1/foods/history`
/// (P6c: fetched on every composer open, so the chips no longer wait for a
/// first query) or from a search's fused `history` block. Kept app-scoped:
/// it survives sheet close, dies with the process or the session guard — a
/// cache, never authoritative.
///
/// The payload is OWNED by the account that produced it ([user]); another
/// session must never see another user's food names (F6).
class ComposerRecents {
  const ComposerRecents({
    this.user = '',
    this.recentItems = const [],
    this.pastMeals = const [],
    this.templates = const [],
  });

  final String user;
  final List<RecentItem> recentItems;
  final List<PastMeal> pastMeals;
  final List<HistoryTemplate> templates;
  bool get isEmpty =>
      recentItems.isEmpty && pastMeals.isEmpty && templates.isEmpty;
}

class ComposerRecentsNotifier extends Notifier<ComposerRecents?> {
  @override
  ComposerRecents? build() => null;

  void remember(FoodSearchPage page, String user) =>
      _store(user, page.recentItems, page.pastMeals, page.templates);

  /// P6c/F-3: the dedicated GET /foods/history payload AUTHORITATIVELY
  /// replaces this user's coat — an EMPTY answer clears it (the server said
  /// "nothing to recall"; a stale coat would lie). Only a FETCH FAILURE
  /// (handled by the caller) leaves the coat alone.
  void adopt(FoodHistory history, String user) {
    if (history.isEmpty) {
      if (state?.user == user) state = null;
      return;
    }
    _store(user, history.recentItems, history.pastMeals, history.templates);
  }

  void _store(
    String user,
    List<RecentItem> recent,
    List<PastMeal> meals,
    List<HistoryTemplate> templates,
  ) {
    final next = ComposerRecents(
      user: user,
      recentItems: recent,
      pastMeals: meals,
      templates: templates,
    );
    if (!next.isEmpty) state = next;
  }

  void clear() => state = null;
}

final composerRecentsCacheProvider =
    NotifierProvider<ComposerRecentsNotifier, ComposerRecents?>(
      ComposerRecentsNotifier.new,
    );

/// The cache AS VISIBLE to the current session: a different (or absent)
/// username reads as empty, so a re-login on a shared device shows nothing
/// from the previous account.
final composerRecentsProvider = Provider<ComposerRecents?>((ref) {
  final cached = ref.watch(composerRecentsCacheProvider);
  if (cached == null) return null;
  final user = ref.watch(authStateProvider.select((s) => s.username));
  if (user.isEmpty || cached.user != user) return null;
  return cached.isEmpty ? null : cached;
});

/// Session guard (B1/F6): whenever the signed-in identity changes, the
/// composer's per-account leftovers go with it — recents cache cleared,
/// foreign drafts purged (sign-out purges everything). Mirrors the onboarding
/// draft sweep. `DietApp` watches this so it lives for the whole session.
final composerSessionGuardProvider = Provider<void>((ref) {
  final user = ref.watch(
    authStateProvider.select((s) => s.isAuthenticated ? s.username : ''),
  );
  // Riverpod forbids touching SIBLING providers during a build — the sweep is
  // deferred to the microtask queue (still before the next frame's timers).
  scheduleMicrotask(() {
    if (!ref.mounted) return;
    if (user.isEmpty) {
      ref.read(composerRecentsCacheProvider.notifier).clear();
      unawaited(const ComposerDraftStore().purge());
    } else {
      unawaited(const ComposerDraftStore().purge(keepUser: user));
    }
  });
});

/// A snackbar with an inline ACTION (the 4 s undo window). `focusable: true`
/// on the button keeps screen readers at the action (a11y: undo is reachable,
/// not decorative); the durations follow the P6b spec, never 3 s.
void showActionSnackBar(
  BuildContext context,
  String message, {
  String? undoLabel,
  VoidCallback? onUndo,
  List<Widget> extraActions = const [],
  Duration duration = ComposerSnack.undo,
}) {
  final messenger = ScaffoldMessenger.of(context);
  final scheme = Theme.of(context).colorScheme;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        // Spec: the undo snackbars live exactly 4 s.
        duration: duration,
        content: Row(
          children: [
            Expanded(child: Text(message)),
            if (onUndo != null && undoLabel != null)
              TextButton(
                key: Key('snack_undo_$message'),
                onPressed: () {
                  messenger.hideCurrentSnackBar();
                  onUndo();
                },
                style: TextButton.styleFrom(
                  foregroundColor: scheme.inversePrimary,
                ),
                child: Text(undoLabel),
              ),
            ...extraActions,
          ],
        ),
      ),
    );
}

/// Snack windows kept in one place (the spec pins 4 s for undo).
abstract final class ComposerSnack {
  static const undo = Duration(seconds: 4);
  static const plain = Duration(seconds: 3);
}
