import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../widgets/common.dart';
import '../composer/composer_controller.dart';
import '../composer/composer_sheet.dart';
import 'recipe_actions_provider.dart';

/// The My-Meal (template) editor as a PAGE (P6b): the composer running in its
/// date-less template mode — same item widgets, the templates wire. Reached
/// from the My Meals tab ("New My Meal" / card → Edit); the admin global editor
/// stays on the old flat `RecipeEditorScreen` (admin surfaces are not user
/// journeys and templates carry catalog lines only).
class TemplateComposerScreen extends ConsumerWidget {
  const TemplateComposerScreen({
    super.key,
    this.templateId,
    this.invalidId = false,
  });

  /// null → create; otherwise the row being edited.
  final int? templateId;

  /// `/recipes/abc` — the path id was not an integer.
  final bool invalidId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (invalidId) {
      return Scaffold(
        key: TestKeys.templateComposer,
        appBar: AppBar(),
        body: ErrorView(
          title: 'Cannot load this My Meal',
          message: 'The address does not name a meal.',
        ),
      );
    }
    final id = templateId;
    if (id == null) {
      return _host(
        context,
        const ComposerOpenArgs(mode: ComposerMode.templateCreate),
      );
    }
    return ref
        .watch(recipeDetailProvider(id))
        .when(
          loading: () => Scaffold(
            key: TestKeys.templateComposer,
            appBar: AppBar(title: const Text('Edit My Meal')),
            body: const Center(
              child: CircularProgressIndicator(key: TestKeys.loading),
            ),
          ),
          error: (error, _) => Scaffold(
            key: TestKeys.templateComposer,
            appBar: AppBar(title: const Text('Edit My Meal')),
            body: ErrorView(
              title: 'Cannot load this My Meal',
              message: error is ApiException ? error.message : '$error',
              onRetry: () => ref.invalidate(recipeDetailProvider(id)),
            ),
          ),
          data: (recipe) => _host(
            context,
            ComposerOpenArgs(mode: ComposerMode.templateEdit, template: recipe),
            key: ValueKey('template-composer-${recipe.id}'),
          ),
        );
  }

  Widget _host(
    BuildContext context,
    ComposerOpenArgs args, {
    Key? key,
  }) {
    // P7a: back chevron ONLY — the composer header renders the title
    // ('New My Meal' / 'Edit My Meal') and the pick-mode scan. A titled
    // AppBar here doubled both (the Log-tab bug class).
    return Scaffold(
      key: TestKeys.templateComposer,
      appBar: AppBar(),
      body: ComposerHost(
        key: key,
        args: args,
        onSaved: (saved) {
          showMealLoggedActions(context, saved);
          // A deep link can land here as the FIRST route — popping it would
          // empty the stack; only retreat when there is somewhere to go.
          if (Navigator.canPop(context)) context.pop();
        },
      ),
    );
  }
}
