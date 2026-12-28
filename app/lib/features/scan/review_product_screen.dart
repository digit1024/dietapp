import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/config/test_keys.dart';
import '../../core/utils/date_format.dart';
import '../../domain/models/food.dart';
import '../../data/repositories/meal_repository.dart';
import '../../domain/models/meal_item.dart';
import '../../features/settings/settings_provider.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import '../../widgets/macro_chips.dart';
import '../../widgets/off_attribution.dart';
import '../composer/composer_common.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';
import 'widgets/review_logic.dart';

/// The pre-log review card for a barcode hit (journey step "Review product").
///
/// It renders exactly what the enriched `/foods/barcode` payload carries and
/// nothing invented: image only when the server resolved a URL, Nutri-Score as
/// letter + word + shape (never colour-only), NOVA as neutral process info,
/// allergens only when present, and the ODbL provenance/attribution line.
///
/// The quantity control is the flaw-#4 fix: chips are offered ONLY for portion
/// options with a non-null gram weight, and whatever is chosen logs as
/// `unit: 'g'` with `quantity = grams` — the free-text unit no longer sits
/// beside gram math. Macros are scaled client-side from the per-100 g values
/// via [Food.scaledMacros], the ONE shared implementation both logging paths
/// now use (P3a N1).
class ReviewProductScreen extends ConsumerStatefulWidget {
  const ReviewProductScreen({super.key, required this.food});

  final Food food;

  @override
  ConsumerState<ReviewProductScreen> createState() =>
      _ReviewProductScreenState();
}

class _ReviewProductScreenState extends ConsumerState<ReviewProductScreen> {
  bool _saving = false;

  late ReviewQuantity _quantity = ReviewQuantity.initial(
    widget.food.portionOptions,
  );
  late final TextEditingController _gramsField = TextEditingController(
    text: _gramsText(_quantity.grams),
  );

  static String _gramsText(double grams) =>
      grams == grams.roundToDouble() ? grams.toInt().toString() : '$grams';

  @override
  void dispose() {
    _gramsField.dispose();
    super.dispose();
  }

  void _selectChip(FoodPortionOption option) {
    final next = _quantity.selected(option);
    setState(() {
      _quantity = next;
      _gramsField.text = _gramsText(next.grams);
    });
  }

  void _applyTypedGrams() {
    final next = _quantity.typed(_gramsField.text);
    setState(() {
      _quantity = next;
      // Reflect the (possibly unchanged) canonical value back into the field.
      _gramsField.text = _gramsText(next.grams);
    });
  }

  /// P6b: the review card saves through the v2 composite endpoint — a single
  /// catalog line, `food_id` + canonical grams, snapshot server-side (the
  /// client never sends macros: docs/STACK.md §4 snapshot-not-trusted). The
  /// review step's whole point stays: unit g, quantity = grams.
  Future<void> _save() async {
    final date = ref.read(selectedDateIsoProvider);
    final repository = ref.read(mealRepositoryProvider);
    setState(() => _saving = true);
    try {
      final meal = await repository.createMealV2({
        'date': date,
        'time': formatClock(DateTime.now()),
        'name': widget.food.description,
        'items': [
          ComposerLineBody.catalog(
            foodId: widget.food.id,
            grams: _quantity.grams,
          ),
        ],
      });
      if (!mounted) return;
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      showActionSnackBar(
        context,
        'Logged ${meal.displayName}',
        undoLabel: 'Undo',
        onUndo: () async {
          await repository.deleteMeal(meal.id);
          ref.invalidate(dailySummaryProvider(meal.date));
          ref.invalidate(weeklySummaryProvider);
        },
      );
      context.go('/today');
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showAppSnackBar(
        context,
        e is ApiException ? e.message : 'Save failed',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final food = widget.food;
    final scheme = Theme.of(context).colorScheme;
    final saving = _saving;
    final userLang = ref.watch(preferencesProvider).language;
    final chips = ReviewQuantity.renderableChips(food.portionOptions);
    final macros = food.scaledMacros(_quantity.grams);
    final nutri = NutriScoreView.from(food.nutriscoreGrade);
    final nova = novaInfo(food.novaGroup);
    final fallback = languageFallback(food.language, userLang);

    return Scaffold(
      key: TestKeys.reviewScreen,
      appBar: AppBar(title: const Text('Review product')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _ProductImage(url: food.frontImageUrl),
          const SizedBox(height: 16),
          Text(
            food.description,
            key: TestKeys.reviewName,
            style: AppText.ui(size: 18, weight: FontWeight.w700),
          ),
          if (fallback != null) ...[
            const SizedBox(height: 8),
            _InfoChip(
              key: TestKeys.reviewLangFallback,
              icon: Icons.translate,
              label: fallback.label,
            ),
          ],
          if (food.brandLine != null || food.quantityLabel != null) ...[
            const SizedBox(height: 6),
            Text(
              key: TestKeys.reviewBrand,
              [
                if (food.brandLine != null) food.brandLine!,
                if (food.quantityLabel != null) food.quantityLabel!,
              ].join(' · '),
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          ],
          if (food.allergens.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final allergen in food.allergens)
                  _InfoChip(
                    icon: Icons.info_outline,
                    label: _allergenLabel(allergen),
                    tone: scheme.tertiary,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          AppCard(
            key: TestKeys.reviewQuantity,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Amount logged (grams)',
                  style: AppText.ui(size: 13, weight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  'Unit is always g; chips use the product\'s own weights.',
                  style: AppText.ui(size: 11, color: scheme.onSurfaceVariant),
                ),
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in chips)
                        ChoiceChip(
                          key: TestKeys.reviewPortionChip(option.key),
                          label: Text(option.chipLabel),
                          selected: option.key == _quantity.activeKey,
                          onSelected: (_) => _selectChip(option),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: TestKeys.reviewGramsField,
                        controller: _gramsField,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                        ],
                        decoration: const InputDecoration(
                          labelText: 'Grams',
                          suffixText: 'g',
                          isDense: true,
                        ),
                        onSubmitted: (_) => _applyTypedGrams(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'per serving',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          AppCard(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '${(macros.calories ?? 0).round()} kcal',
                      style: AppText.display(size: 22, color: scheme.primary),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'for ${_gramsText(_quantity.grams)} g',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                MacroChips(
                  protein: macros.protein ?? 0,
                  carbs: macros.carbs ?? 0,
                  fat: macros.fat ?? 0,
                ),
                const SizedBox(height: 8),
                Text(
                  'Per 100 g: ${_per100Line(food)}',
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (nutri != null || nova != null) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (nutri != null) NutriScoreBadge(view: nutri),
                if (nova != null)
                  _InfoChip(
                    key: TestKeys.reviewNova,
                    icon: Icons.factory_outlined,
                    label: '${nova.label} · ${nova.explanation}',
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _ProvenanceBlock(food: food),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: TestKeys.reviewSave,
            onPressed: saving ? null : _save,
            icon: saving
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check),
            label: Text('Log ${_gramsText(_quantity.grams)} g'),
          ),
        ],
      ),
    );
  }

  String _per100Line(Food food) {
    final parts = <String>[
      if (food.calories != null) '${food.calories!.round()} kcal',
      if (food.protein != null) 'P ${food.protein!}g',
      if (food.carbs != null) 'C ${food.carbs!}g',
      if (food.fat != null) 'F ${food.fat!}g',
    ];
    return parts.isEmpty ? 'not reported' : '${parts.join(' · ')} / 100 g';
  }

  /// `en:gluten` → `gluten`; unknown tags are shown as-is.
  String _allergenLabel(String tag) {
    final colon = tag.indexOf(':');
    return colon >= 0 ? tag.substring(colon + 1) : tag;
  }
}

/// Product render, or a labelled placeholder box when the server resolved no
/// image (`image_urls: null`, or the URL 404s) — never a broken-image tile.
class _ProductImage extends StatelessWidget {
  const _ProductImage({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      key: TestKeys.reviewImagePlaceholder,
      height: 160,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppColors.radius),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.image_not_supported_outlined,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: 6),
          Text(
            'No product image',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
    final url = this.url;
    if (url == null) return placeholder;
    // Clip the network image into the card shape; errorBuilder keeps the
    // placeholder for a CDN miss so the card never shows a broken frame.
    return SizedBox(
      height: 160,
      width: double.infinity,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppColors.radius),
        child: Image.network(
          url,
          key: TestKeys.reviewImage,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder,
          loadingBuilder: (context, child, progress) =>
              progress == null ? child : placeholder,
        ),
      ),
    );
  }
}

/// Nutri-Score badge: letter + word + a grade-specific SHAPE. Colour is present
/// but never load-bearing (accessibility rule: state is not colour-only).
class NutriScoreBadge extends StatelessWidget {
  const NutriScoreBadge({super.key, required this.view});

  final NutriScoreView view;

  @override
  Widget build(BuildContext context) {
    // The badge keeps its official colour in dark mode, so the text depends on
    // that colour and not on the brightness.
    final onBadge = view.isNeutral
        ? Theme.of(context).colorScheme.onSurface
        : _readableText(view.color);
    return Container(
      key: TestKeys.reviewNutri,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: view.color.withValues(alpha: view.isNeutral ? 0.12 : 1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: view.isNeutral
              ? Theme.of(context).colorScheme.outline
              : Colors.transparent,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(view.icon, size: 20, color: onBadge),
          const SizedBox(width: 8),
          Text(
            view.grade,
            style: AppText.ui(
              size: 18,
              weight: FontWeight.w800,
              color: onBadge,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            view.word,
            style: AppText.ui(
              size: 13,
              weight: FontWeight.w600,
              color: onBadge,
            ),
          ),
          const SizedBox(width: 6),
          Text('Nutri-Score', style: AppText.ui(size: 11, color: onBadge)),
        ],
      ),
    );
  }

  /// Black or white, whichever contrasts more; one of them always reaches 4.5:1.
  static Color _readableText(Color bg) =>
      bg.computeLuminance() > 0.179 ? Colors.black : Colors.white;
}

/// The provenance + attribution block: what the source says, when it was
/// updated, the import vintage, and the user-initiated OFF product link.
class _ProvenanceBlock extends StatelessWidget {
  const _ProvenanceBlock({required this.food});

  final Food food;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final provenance = food.provenance;
    final isOff = food.source == 'off';
    final updated = formatVintageDate(provenance?.sourceUpdatedAt);
    final batch = provenance?.importBatch;

    final parts = <String>[
      if (isOff) 'Open Food Facts' else (provenance?.source ?? 'Food data'),
      if (updated != null) 'updated $updated',
    ];
    final vintage = batch == null ? null : 'data vintage $batch';

    return AppCard(
      key: TestKeys.reviewProvenance,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            parts.join(' · '),
            style: AppText.ui(
              size: 12,
              weight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (vintage != null) ...[
            const SizedBox(height: 2),
            Text(
              vintage,
              style: AppText.ui(size: 11, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Contains data from Open Food Facts (ODbL)',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              OffAttributionLink(url: odblLicenseUrl, label: 'ODbL license'),
              if (food.offProductUrl != null)
                OffAttributionLink(
                  key: TestKeys.reviewOffLink,
                  url: food.offProductUrl!,
                  label: 'Open Food Facts product',
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({
    super.key,
    required this.icon,
    required this.label,
    this.tone,
  });

  final IconData icon;
  final String label;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = tone ?? scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: AppText.ui(size: 12, weight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}
