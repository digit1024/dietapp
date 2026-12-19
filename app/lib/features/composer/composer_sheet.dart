import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../core/config/test_keys.dart';
import '../../data/repositories/meal_repository.dart';
import '../../data/repositories/recipes_repository.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/recipe.dart';
import '../../theme.dart';
import '../recipes/recipes_provider.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';
import 'composer_common.dart';
import 'composer_controller.dart';
import 'widgets/composer_view.dart';

/// Opens the composer as a MODAL bottom sheet (phones, ~92% height — Today
/// stays dimly visible behind it) or, on wide web, a centered dialog. The
/// back LADDER (spec order, first match wins) lives here — it is a route
/// concern:
///
///   keyboard down → collapse the open expansion (committing/reverting the
///   focused grams edit) → unsaved items? keep the device-local draft and pop
///   with "Draft kept — reopen" → else exit silently.
///
/// Returns the save outcome (null = dismissed/draft), so the CALLER shows the
/// "Meal logged · Undo · Save as My Meal" snackbar — it must outlive the
/// sheet.
Future<ComposerSaved?> openComposerSheet(
  BuildContext context, {
  required ComposerOpenArgs args,
}) async {
  final size = MediaQuery.sizeOf(context);
  final wide = size.width >= _wideBreakpoint;
  // The scope wraps the WHOLE sheet widget: the back-ladder reads the
  // controller through this widget's own element, which must already sit
  // BELOW the overrides.
  final builder = (BuildContext _) =>
      _sheetScope(args, _ComposerSheet(args: args, wide: wide));
  final result = wide
      ? await showDialog<Object?>(
          context: context,
          useRootNavigator: true,
          builder: (dialogContext) => Dialog(
            insetPadding: const EdgeInsets.all(32),
            child: SizedBox(
              width: 640,
              height: size.height * 0.88,
              child: builder(dialogContext),
            ),
          ),
        )
      : await showModalBottomSheet<Object?>(
          context: context,
          // The shell branch has its OWN nested Navigator (StatefulShellRoute)
          // — without the root, the sheet mounts under the tab and the FAB's
          // route hides it. Always mount on the root navigator.
          useRootNavigator: true,
          isScrollControlled: true,
          useSafeArea: true,
          enableDrag: true,
          // "large ~92%": never the full screen — the day stays hinted above
          // (context, per the spec). Constrained on the ROUTE so the sheet
          // surface itself measures 92 %, not its content.
          constraints: BoxConstraints(maxHeight: size.height * 0.92),
          builder: builder,
        );
  if (result is ComposerDraftKept && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Draft kept — reopen'),
        duration: ComposerSnack.plain,
      ),
    );
    return null;
  }
  // The root-scoped caller sees the save (invalidations land where Today and
  // My Meals actually read them — a sheet-internal container cannot refresh
  // the app-scoped lists).
  if (result is ComposerSaved && context.mounted) {
    showMealLoggedActions(context, result);
    return result;
  }
  return null;
}

/// The composer surface carries its OWN ScaffoldMessenger + transparent
/// Scaffold: in-sheet undo snackbars ("Added … · Undo", "Removed … · Undo")
/// must ride ON TOP of the sheet — the app-level messenger would render them
/// under the modal barrier, untappable.
Widget _sheetScope(ComposerOpenArgs args, Widget child) => ProviderScope(
  overrides: _surfaceOverrides(args),
  child: ScaffoldMessenger(
    child: Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: true,
      body: child,
    ),
  ),
);

/// Every composer surface owns BOTH providers: Riverpod 3 resolves
/// NON-overridden providers against the parent container, so overriding only
/// the args would leave the controller element in the root scope reading the
/// un-overridden (throwing) args definition.
List<Override> _surfaceOverrides(ComposerOpenArgs args) => [
  composerArgsProvider.overrideWithValue(args),
  composerControllerProvider.overrideWith(ComposerController.new),
];

/// Web-wide threshold: same rail breakpoint the shell uses (shell.dart).
const _wideBreakpoint = 860.0;

/// Embedded variant (the Log tab hosts the composer full-height, no sheet).
class ComposerHost extends ConsumerWidget {
  const ComposerHost({super.key, required this.args, this.onSaved});

  final ComposerOpenArgs args;
  final void Function(ComposerSaved saved)? onSaved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ProviderScope(
      overrides: _surfaceOverrides(args),
      child: ComposerView(
        modal: false,
        onSaved: onSaved ?? (saved) => showMealLoggedActions(context, saved),
      ),
    );
  }
}

class _ComposerSheet extends ConsumerStatefulWidget {
  const _ComposerSheet({required this.args, required this.wide});
  final ComposerOpenArgs args;
  final bool wide;

  @override
  ConsumerState<_ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends ConsumerState<_ComposerSheet> {
  final _nameField = TextEditingController();

  /// F4: ONE exit, ever. Two back events in the same frame (key repeat,
  /// gesture + key) must not double-pop — the flag is set before the first
  /// await of every exiting rung.
  bool _exiting = false;

  @override
  void dispose() {
    _nameField.dispose();
    super.dispose();
  }

  /// The ladder. Called by system/browser back AND the X affordance (which
  /// skips the intermediate steps: closing the sheet IS the exit intent).
  Future<void> _onBack({bool viaCloseButton = false}) async {
    if (_exiting) return; // F4: a pop is already walking out
    final navigator = Navigator.of(context);
    // B4: a save in flight is refused silently-ish (the button already spins;
    // no dialog walls). The snack still gets out once the sheet settles.
    if (ref.read(composerControllerProvider).busy) return;
    if (!viaCloseButton) {
      // 1. keyboard down. A pushed route focuses its own FocusScope, so
      // `hasFocus` is ALWAYS true here — the real test is whether a
      // DESCENDANT (a text field) holds the primary focus.
      final focus = FocusScope.of(context);
      final primary = FocusManager.instance.primaryFocus;
      var insideSheet = false;
      for (Object? node = primary; node != null && node != focus;) {
        node = (node is FocusNode) ? node.parent : null;
        if (node == focus) insideSheet = true;
      }
      if (primary != null && primary != focus && insideSheet) {
        primary.unfocus();
        return;
      }
      final state = ref.read(composerControllerProvider);
      // 2./3. collapse the expansion — a focused inline grams edit commits if
      // valid, reverts otherwise (no half-edited state survives the collapse).
      final expanded = state.expanded;
      if (expanded != null || state.customFormOpen) {
        final controller = ref.read(composerControllerProvider.notifier);
        if (expanded != null && expanded.startsWith('line:')) {
          final lineKey = expanded.substring('line:'.length);
          final draft = state.gramsDrafts[expanded] ?? '';
          final parsed = ComposerController.parseGrams(draft);
          if (parsed != null) controller.commitLineGrams(lineKey, draft);
        }
        controller.collapse();
        return;
      }
    }
    final state = ref.read(composerControllerProvider);
    // 4. unsaved items → device-local draft + "Draft kept — reopen".
    // EDIT mode is excluded on purpose: cancel there means DISCARD (the
    // stored meal is untouched), and a draft keyed by date+slot would
    // resurrect an edit as a copy.
    if (state.mode == ComposerMode.create &&
        !state.isTemplate &&
        state.lines.isNotEmpty &&
        !state.saved) {
      _exiting = true; // before the first await (F4)
      final kept = await ref
          .read(composerControllerProvider.notifier)
          .keepDraft();
      if (!mounted) return;
      if (kept) {
        // pop WITH the sentinel: the snack belongs to the caller — this
        // route's messenger dies with it.
        navigator.pop(const ComposerDraftKept());
        return;
      }
      _exiting = false; // keepDraft declined (e.g. create-mode gate) — walk on
    }
    // 5. else exit silently (zero-dialog cancel policy).
    _exiting = true;
    if (mounted) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _onBack();
      },
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: widget.wide
            ? BorderRadius.circular(AppColors.radius)
            : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // close affordance = the exit intent (dialog-walls are banned;
            // this silently keeps a draft when there is one)
            Consumer(
              builder: (context, ref, _) => Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: IconButton(
                    key: TestKeys.composerClose,
                    tooltip: 'Close',
                    icon: const Icon(Icons.keyboard_arrow_down),
                    onPressed: () => _onBack(viaCloseButton: true),
                  ),
                ),
              ),
            ),
            Expanded(
              // No onSaved: the view waits the dismiss delay and pops WITH
              // the result; openComposerSheet turns that into the snack bar
              // in the caller's scope.
              child: ComposerView(modal: false),
            ),
          ],
        ),
      ),
    );
  }
}

/// The logged-meal snackbar (4 s window): `Meal logged · Undo · Save as My
/// Meal`. Undo DELETES the meal; Save-as-template opens the one-field name
/// sheet (templates support catalog lines only — the sheet says so when the
/// meal has manual lines).
void showMealLoggedActions(BuildContext context, ComposerSaved saved) {
  final meal = saved.meal;
  final container = ProviderScope.containerOf(context);
  final messenger = ScaffoldMessenger.of(context);
  if (saved.isTemplate) {
    // No invalidation here: the controller's saveTemplate already did it
    // against the ROOT elements (child scopes delegate) — double-invalidation
    // means double refetch.
    messenger.showSnackBar(
      const SnackBar(
        content: Text('My Meal saved'),
        duration: ComposerSnack.plain,
      ),
    );
    return;
  }
  if (meal == null) return;
  if (saved.wasEdit) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Meal updated'),
        duration: ComposerSnack.plain,
      ),
    );
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: ComposerSnack.undo,
        content: Row(
          children: [
            const Expanded(child: Text('Meal logged')),
            TextButton(
              key: TestKeys.loggedUndo,
              onPressed: () async {
                messenger.hideCurrentSnackBar();
                await container
                    .read(mealRepositoryProvider)
                    .deleteMeal(meal.id);
                container.invalidate(dailySummaryProvider(meal.date));
                container.invalidate(weeklySummaryProvider);
              },
              child: const Text('Undo'),
            ),
            TextButton(
              key: TestKeys.loggedSaveAsTemplate,
              onPressed: () {
                messenger.hideCurrentSnackBar();
                _saveAsTemplateDialog(context, container, meal);
              },
              child: const Text('Save as My Meal'),
            ),
          ],
        ),
      ),
    );
}

/// Name sheet (one field, prefilled with the meal name) → POST /templates
/// from the logged items. Decision (spec): templates are catalog-bound; free-
/// text lines drop and the sheet HINTS it.
Future<void> _saveAsTemplateDialog(
  BuildContext context,
  ProviderContainer container,
  Meal meal,
) async {
  final catalog = meal.items
      .where((item) => item.foodId != null)
      .toList(growable: false);
  if (catalog.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Templates save catalog items; this meal has none.'),
        duration: ComposerSnack.plain,
      ),
    );
    return;
  }
  final field = TextEditingController(text: meal.displayName);
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: TestKeys.templateNameSheet,
      title: const Text('Save as My Meal'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: TestKeys.templateNameField,
            controller: field,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          if (catalog.length < meal.items.length)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                key: TestKeys.templateHint,
                'Templates save catalog items; free-text lines are not saved.',
                style: AppText.ui(
                  size: 12,
                  color: Theme.of(dialogContext).colorScheme.tertiary,
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: TestKeys.templateNameSubmit,
          onPressed: () => Navigator.pop(dialogContext, field.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  final trimmed = name?.trim() ?? '';
  if (trimmed.isEmpty) return;
  try {
    await container
        .read(recipesRepositoryProvider)
        .create(
          Recipe(
            id: 0,
            name: trimmed,
            servings: 1,
            ingredients: [
              for (final item in catalog)
                RecipeIngredient(
                  foodId: item.foodId!,
                  grams: item.grams,
                  position: 0,
                ),
            ],
          ),
        );
    container.invalidate(recipesListProvider);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved “$trimmed” to My Meals'),
          duration: ComposerSnack.plain,
        ),
      );
    }
  } on Object catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save: $e'),
          duration: ComposerSnack.plain,
        ),
      );
    }
  }
}
