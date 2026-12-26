import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/utils/date_format.dart';
import '../../core/utils/search_gate.dart';
import '../../data/repositories/food_repository.dart';
import '../../data/repositories/meal_repository.dart';
import '../../data/repositories/recipes_repository.dart';
import '../../domain/models/food.dart';
import '../../domain/models/food_history.dart';
import '../../domain/models/meal.dart';
import '../../domain/models/meal_item.dart';
import '../../domain/models/recipe.dart';
import '../recipes/recipes_provider.dart';
import '../today/today_provider.dart';
import '../trends/trends_provider.dart';
import 'composer_common.dart';
import 'composer_draft.dart';

/// Which surface the composer is driving (P6b spec):
/// * [create]      — log a NEW composite meal (the sheet opened from a day
///                   slot's "+", the one logging door);
/// * [editMeal]    — edit a LOGGED meal: items-replace via PATCH; cancel
///                   discards, nothing touches the server before Save;
/// * [templateCreate]/[templateEdit] — the date-less template variant: same
///   item widgets, the templates wire, no time/name-suggestion machinery.
enum ComposerMode { create, editMeal, templateCreate, templateEdit }

/// One staged item line. `per100` is DISPLAY/preview only for catalog lines
/// (the server re-snapshots them — snapshot-not-trusted); for [manual] lines
/// it IS the payload (per the line's own unit).
class ComposerLine {
  ComposerLine({
    required this.key,
    this.foodId,
    required this.label,
    required this.grams,
    this.unit = 'g',
    this.manual = false,
    Map<String, double?>? per100,
  }) : per100 = per100 ?? const {};

  final String key;
  final int? foodId;
  final String label;
  final double grams;

  /// Catalog lines are 'g' or 'ml' (B2); manual lines carry any unit text.
  final String unit;
  final bool manual;
  final Map<String, double?> per100;

  /// Local kcal preview of this line (approximation; the server's response
  /// and summaries are authoritative).
  double get previewKcal {
    final c = per100['calories'];
    return c == null ? 0 : c * grams / 100;
  }

  ComposerLine copyWith({double? grams, String? unit, String? label}) =>
      ComposerLine(
        key: key,
        foodId: foodId,
        label: label ?? this.label,
        grams: grams ?? this.grams,
        unit: unit ?? this.unit,
        manual: manual,
        per100: per100,
      );

  /// The v2 wire body of this line (ComposerLineBody rules from the model).
  Map<String, dynamic> toWire() => manual
      ? ComposerLineBody.freeText(
          label: label,
          grams: grams,
          unit: unit,
          calories: per100['calories'] ?? 0,
          protein: per100['protein'],
          carbs: per100['carbs'],
          fat: per100['fat'],
          fiber: per100['fiber'],
          sugar: per100['sugar'],
        )
      : ComposerLineBody.catalog(foodId: foodId!, grams: grams, unit: unit);
}

/// Everything the composer sheet renders. Immutable value object; the
/// controller is the only writer.
class ComposerState {
  const ComposerState({
    this.mode = ComposerMode.create,
    this.mealId,
    this.templateId,
    this.date,
    this.slot = '',
    this.draftSlot = '',
    this.time = '',
    this.name = '',
    this.nameEdited = false,
    this.notes,
    this.lines = const [],
    this.expanded,
    this.gramsDrafts = const {},
    this.servings = '1',
    this.description,
    this.query = '',
    this.results,
    this.searching = false,
    this.searchError,
    this.busy = false,
    this.error,
    this.saved = false,
    this.savedMeal,
    this.savedTemplate,
    this.pendingDraft,
    this.pulseLineKey,
    this.customFormOpen = false,
    this.customPrefillName,
  });

  final ComposerMode mode;
  final int? mealId;
  final int? templateId;

  /// `YYYY-MM-DD` (null in template mode — the date-less variant).
  final String? date;

  /// Meal-type slot — LIVE: the time chip re-derives it (drives the name
  /// suggestion). `''` until a slot (or a derived type) exists.
  final String slot;

  /// The slot as the sheet was OPENED (args.slot, immutable — H1): the draft
  /// key. A sheet opened for lunch whose user sets 08:00 must keep its draft
  /// under the slot IT was opened for, not the type the clock later derived,
  /// or the reopen-via-that-slot strand loses the banner.
  final String draftSlot;
  final String time;
  final String name;

  /// Once the user edits the name it stops following the time chip.
  final bool nameEdited;
  final String? notes;

  final List<ComposerLine> lines;

  /// THE accordion: at most one open editor, keyed
  /// `food:<id>` / `recent:<index>` / `template:<id>` / `line:<key>` /
  /// `manual`. Null = none open.
  final String? expanded;

  /// Unsaved grams text PER expansion key — re-expanding restores it (spec).
  final Map<String, String> gramsDrafts;

  // template-mode fields
  final String servings;
  final String? description;

  // search surface
  final String query;
  final FoodSearchPage? results;
  final bool searching;
  final String? searchError;

  final bool busy;
  final String? error;
  final bool saved;
  final Meal? savedMeal;
  final Recipe? savedTemplate;

  /// Draft found for this date+slot at open (passive restore banner).
  final ComposerDraft? pendingDraft;

  /// The line a just-pressed (+) produced — the row pulses once.
  final String? pulseLineKey;

  /// The "Create custom food" inline expansion (scan-miss final rung).
  final bool customFormOpen;

  /// Name carried over from the miss screen (typed product name prefill).
  final String? customPrefillName;

  bool get isTemplate =>
      mode == ComposerMode.templateCreate || mode == ComposerMode.templateEdit;

  bool get hasLines => lines.isNotEmpty;

  /// Local preview totals (approximation — the server recomputes from its own
  /// snapshots; never trust these after a save, only for the live bar).
  double get previewKcal =>
      lines.fold<double>(0, (sum, line) => sum + line.previewKcal);

  double previewMacro(String key) {
    double sum = 0;
    for (final line in lines) {
      final v = line.per100[key];
      if (v != null) sum += v * line.grams / 100;
    }
    return sum;
  }

  /// Templates support CATALOG lines only (locked decision): the composer
  /// hints when a template save would drop free-text lines.
  int get manualLineCount => lines.where((l) => l.manual).length;
  bool get hasManualLines => manualLineCount > 0;

  ComposerState copyWith({
    ComposerMode? mode,
    int? mealId,
    int? templateId,
    String? date,
    String? slot,
    String? draftSlot,
    String? time,
    String? name,
    bool? nameEdited,
    String? notes,
    bool clearNotes = false,
    List<ComposerLine>? lines,
    String? expanded,
    bool clearExpanded = false,
    Map<String, String>? gramsDrafts,
    String? servings,
    String? description,
    bool clearDescription = false,
    String? query,
    FoodSearchPage? results,
    bool clearResults = false,
    bool? searching,
    String? searchError,
    bool clearSearchError = false,
    bool? busy,
    String? error,
    bool clearError = false,
    bool? saved,
    Meal? savedMeal,
    Recipe? savedTemplate,
    ComposerDraft? pendingDraft,
    bool clearPendingDraft = false,
    String? pulseLineKey,
    bool clearPulse = false,
    bool? customFormOpen,
    String? customPrefillName,
    bool clearCustomPrefill = false,
  }) => ComposerState(
    mode: mode ?? this.mode,
    mealId: mealId ?? this.mealId,
    templateId: templateId ?? this.templateId,
    date: date ?? this.date,
    slot: slot ?? this.slot,
    draftSlot: draftSlot ?? this.draftSlot,
    time: time ?? this.time,
    name: name ?? this.name,
    nameEdited: nameEdited ?? this.nameEdited,
    notes: clearNotes ? null : (notes ?? this.notes),
    lines: lines ?? this.lines,
    expanded: clearExpanded ? null : (expanded ?? this.expanded),
    gramsDrafts: gramsDrafts ?? this.gramsDrafts,
    servings: servings ?? this.servings,
    description: clearDescription ? null : (description ?? this.description),
    query: query ?? this.query,
    results: clearResults ? null : (results ?? this.results),
    searching: searching ?? this.searching,
    searchError: clearSearchError ? null : (searchError ?? this.searchError),
    busy: busy ?? this.busy,
    error: clearError ? null : (error ?? this.error),
    saved: saved ?? this.saved,
    savedMeal: savedMeal ?? this.savedMeal,
    savedTemplate: savedTemplate ?? this.savedTemplate,
    pendingDraft: clearPendingDraft
        ? null
        : (pendingDraft ?? this.pendingDraft),
    pulseLineKey: clearPulse ? null : (pulseLineKey ?? this.pulseLineKey),
    customFormOpen: customFormOpen ?? this.customFormOpen,
    customPrefillName: clearCustomPrefill
        ? null
        : (customPrefillName ?? this.customPrefillName),
  );
}

/// The composer's open parameters.
class ComposerOpenArgs {
  const ComposerOpenArgs({
    required this.mode,
    this.date,
    this.slot = '',
    this.meal,
    this.template,
    this.prefillFood,
    this.prefillCustom = false,
    this.prefillName,
  });

  final ComposerMode mode;
  final String? date;
  final String slot;

  /// For editMeal: the row (items are seeded from its wire payload).
  final Meal? meal;

  /// For templateEdit.
  final Recipe? template;

  /// Scan re-route: a food line the caller wants pre-ADDED (and primed).
  final Food? prefillFood;

  /// Open with the custom-food form already expanded (miss-ladder rung).
  final bool prefillCustom;

  /// Name carried from the miss screen into the custom-food form.
  final String? prefillName;
}

/// Owns one composer surface. Riverpod 3 Notifier, injectable clock (the
/// scan_provider pattern). Invariants (docs/STACK.md §4 + the P6b spec):
///
/// * the accordion holds AT MOST ONE open editor; re-expanding restores the
///   unsaved grams draft of THAT key;
/// * adding from an open expansion keeps it open; a second (+) produces a
///   SECOND line (no merge, ever);
/// * the search gate mirrors the server trigram contract (min 3 + trigram
///   run) and debounces 300 ms; results arrive via ONE `includeHistory`
///   round trip;
/// * free-text lines send their own per-100 macros; catalog lines send ONLY
///   `food_id`+`grams`(+`ml`) — the server snapshots;
/// * drafts are device-local (per date+slot), cleared on save;
/// * a stale search answer never overwrites a newer one (generation guard);
/// * nothing navigates from here — the sheet renders state and routes.
class ComposerController extends Notifier<ComposerState> {
  ComposerController({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  Timer? _debounce;
  int _generation = 0;
  int _lineSeq = 0;

  /// Removed lines awaiting Undo (per sheet instance; the snackbar action
  /// calls [undoRemove], anything else drops them).
  ({ComposerLine line, int index})? _undoStash;

  static final _timePattern = RegExp(r'^([01]?\d|2[0-3]):[0-5]\d$');

  @override
  ComposerState build() {
    ref.onDispose(() => _debounce?.cancel());
    return _seed(ref.read(composerArgsProvider));
  }

  ComposerState _seed(ComposerOpenArgs a) {
    _lineSeq = 0;
    var state = ComposerState(
      mode: a.mode,
      date: a.date,
      slot: a.slot,
      draftSlot: a.slot,
      time: a.slot.isNotEmpty
          ? (Meal.defaultTimeForType[a.slot] ?? formatClock(_now()))
          : formatClock(_now()),
      notes: a.meal?.notes,
    );
    if (a.meal != null) {
      final meal = a.meal!;
      state = state.copyWith(
        mealId: meal.id,
        date: meal.date,
        slot: meal.mealType ?? '',
        time: meal.time,
        name: meal.displayName,
        nameEdited: true, // an existing name is the user's, not a suggestion
        notes: meal.notes,
        lines: [for (final item in meal.items) _lineFromWire(item)],
        servings: '1',
      );
    }
    if (a.template != null) {
      final t = a.template!;
      state = state.copyWith(
        templateId: t.id,
        name: t.name,
        nameEdited: true,
        description: t.description,
        servings: _trim(t.servings),
        lines: [
          for (final ing in t.ingredients)
            ComposerLine(
              key: _nextKey(),
              foodId: ing.foodId,
              label: ing.foodDescription,
              grams: ing.grams,
              per100: {
                'calories': ing.per100g.calories,
                'protein': ing.per100g.protein,
                'carbs': ing.per100g.carbs,
                'fat': ing.per100g.fat,
              },
            ),
        ],
      );
    }
    if (a.prefillCustom) {
      state = state.copyWith(
        customFormOpen: true,
        customPrefillName: a.prefillName,
      );
    }
    if (a.prefillFood != null) {
      final food = a.prefillFood!;
      state = _addCatalogLine(state, food, _defaultGrams(food), 'g');
      final line = state.lines.last;
      state = state.copyWith(
        expanded: 'line:${line.key}',
        gramsDrafts: {
          ...state.gramsDrafts,
          'line:${line.key}': _trim(_defaultGrams(food)),
        },
      );
    }
    return state;
  }

  /// "Default portion": serving (when the product carries grams for one),
  /// else 100 g — the scan re-route add amount (P6b spec).
  static double defaultGramsFor(Food food) => _defaultGrams(food);

  static double _defaultGrams(Food food) {
    for (final option in food.portionOptions) {
      if (option.key == 'serving' && option.grams != null) return option.grams!;
    }
    return 100;
  }

  ComposerLine _lineFromWire(MealItem item) {
    final manual = item.foodId == null;
    // BOTH kinds seed their display per100 from the stored snapshot (H2): an
    // opened edit must show the SAME totals as the stored meal, not 0 kcal.
    // The snapshot is still display/preview only — a later save re-sends
    // food_id+grams and the SERVER re-snapshots (snapshot-not-trusted).
    return ComposerLine(
      key: _nextKey(),
      foodId: item.foodId,
      label: item.label,
      grams: item.grams,
      unit: item.unit,
      manual: manual,
      per100: item.per100,
    );
  }

  String _nextKey() => 'l${++_lineSeq}';

  // ---------------------------------------------------------------------------
  // header

  void setName(String value) {
    state = state.copyWith(name: value, nameEdited: value.trim().isNotEmpty);
  }

  /// Editing the time re-derives the type chip and — while the name is still
  /// untouched — the type-based name suggestion ("Lunch").
  void setTime(String value) {
    final trimmed = value.trim();
    if (!_timePattern.hasMatch(trimmed)) {
      // keep the old value; the field itself shows what was typed
      state = state.copyWith(time: trimmed);
      return;
    }
    final type = mealTypeForTimePreview(trimmed);
    var next = state.copyWith(time: trimmed, slot: type);
    if (!state.nameEdited) {
      next = next.copyWith(name: mealTypeLabelFor(type));
    }
    state = next;
  }

  void setNotes(String? value) {
    final text = value?.trim();
    state = value == null || text!.isEmpty
        ? state.copyWith(clearNotes: true)
        : state.copyWith(notes: value);
  }

  void setServings(String value) => state = state.copyWith(servings: value);
  void setDescription(String? value) {
    final text = value?.trim();
    state = value == null || text!.isEmpty
        ? state.copyWith(clearDescription: true)
        : state.copyWith(description: value);
  }

  // ---------------------------------------------------------------------------
  // the accordion

  /// Open (or close) an expansion. `key` is `food:<id>`, `recent:<i>`,
  /// `line:<key>` or `manual`. Re-opening restores THAT key's unsaved grams.
  void toggleExpand(String key, {String? seedGrams}) {
    if (state.expanded == key) {
      // collapse (the draft stays saved under the key for the next reopen)
      state = state.copyWith(clearExpanded: true);
      return;
    }
    final drafts = Map<String, String>.of(state.gramsDrafts);
    drafts.putIfAbsent(key, () => seedGrams ?? '');
    state = state.copyWith(expanded: key, gramsDrafts: drafts);
  }

  void collapse() {
    if (state.expanded == null && !state.customFormOpen) return;
    state = state.copyWith(clearExpanded: true, customFormOpen: false);
  }

  /// The grams text being edited under an expansion key (draft restore on
  /// re-expand reads the SAME key back).
  void setGramsDraft(String key, String value) {
    state = state.copyWith(gramsDrafts: {...state.gramsDrafts, key: value});
  }

  String gramsDraftFor(String key) => state.gramsDrafts[key] ?? '';

  /// Compact number text (150.0 → "150", 12.5 → "12.5").
  static String trimGrams(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';

  /// Parse + validate a grams string against the wire bounds (0 < g ≤ 5000).
  static double? parseGrams(String raw) {
    final value = double.tryParse(raw.trim().replaceAll(',', '.'));
    if (value == null || value <= 0 || value > 5000) return null;
    return value;
  }

  // ---------------------------------------------------------------------------
  // adding lines

  ComposerState _addCatalogLine(
    ComposerState base,
    Food food,
    double grams,
    String unit,
  ) {
    final per100 = {
      'calories': food.calories,
      'protein': food.protein,
      'carbs': food.carbs,
      'fat': food.fat,
      // the food wire has no fiber/sugar block (frozen P2 shape) — the
      // server's snapshot adds them; preview simply shows what we know.
      'fiber': null,
      'sugar': null,
    };
    final line = ComposerLine(
      key: _nextKey(),
      foodId: food.id,
      label: food.description,
      grams: grams,
      unit: unit,
      per100: per100,
    );
    _lastAddedKey = line.key;
    return base.copyWith(lines: [...base.lines, line], pulseLineKey: line.key);
  }

  /// (+) from a food expansion. The expansion STAYS open (spec); a repeated
  /// tap produces a second line. Unparseable grams return false and keep the
  /// field state (the row shows why).
  bool addFoodLine(Food food, String gramsText, {String unit = 'g'}) {
    final grams = parseGrams(gramsText);
    if (grams == null) return false;
    state = _addCatalogLine(state, food, grams, unit);
    return true;
  }

  String? _lastAddedKey;

  /// Undo for an ADD snackbar ("Added `<name>` · Undo"): drops the line again.
  void undoLastAdd() {
    final key = _lastAddedKey;
    if (key == null) return;
    _lastAddedKey = null;
    state = state.copyWith(
      lines: [
        for (final l in state.lines)
          if (l.key != key) l,
      ],
      clearExpanded: state.expanded?.endsWith(key) ?? false,
    );
  }

  /// Short-tap on a Recent row: add instantly at the last amount.
  bool addRecentLine(RecentItem recent, {double? gramsOverride}) {
    final grams = parseGrams((gramsOverride ?? recent.lastGrams).toString());
    if (grams == null || grams <= 0) return false;
    final line = ComposerLine(
      key: _nextKey(),
      foodId: recent.foodId,
      label: recent.label,
      grams: grams,
      unit: recent.unit,
      manual: recent.foodId == null,
      per100: recent.per100,
    );
    _lastAddedKey = line.key;
    state = state.copyWith(
      lines: [...state.lines, line],
      pulseLineKey: line.key,
    );
    return true;
  }

  /// The macro-only quick log path: a free-text line with caller-defined
  /// per-100 macros (replaces the old "Log manually" mode).
  bool addManualLine({
    required String label,
    required String gramsText,
    required String unit,
    required String caloriesText,
    String? protein,
    String? carbs,
    String? fat,
  }) {
    final grams = parseGrams(gramsText);
    final kcal = double.tryParse(caloriesText.trim().replaceAll(',', '.'));
    final name = label.trim();
    if (grams == null || kcal == null || kcal < 0 || name.isEmpty) return false;
    final line = ComposerLine(
      key: _nextKey(),
      label: name,
      grams: grams,
      unit: unit.trim().isEmpty ? 'g' : unit.trim(),
      manual: true,
      per100: {
        'calories': kcal,
        'protein': double.tryParse((protein ?? '').replaceAll(',', '.')),
        'carbs': double.tryParse((carbs ?? '').replaceAll(',', '.')),
        'fat': double.tryParse((fat ?? '').replaceAll(',', '.')),
        'fiber': null,
        'sugar': null,
      },
    );
    _lastAddedKey = line.key;
    state = state.copyWith(
      lines: [...state.lines, line],
      pulseLineKey: line.key,
    );
    return true;
  }

  // ---------------------------------------------------------------------------
  // editing / removing lines

  /// Commit the open inline editor for a line (returns false on bad grams;
  /// the row stays in edit mode).
  bool commitLineGrams(String lineKey, String gramsText) {
    final grams = parseGrams(gramsText);
    if (grams == null) return false;
    final next = [
      for (final l in state.lines)
        if (l.key == lineKey) l.copyWith(grams: grams) else l,
    ];
    final drafts = {...state.gramsDrafts}..remove(lineKey);
    state = state.copyWith(
      lines: next,
      gramsDrafts: drafts,
      clearExpanded: true,
    );
    return true;
  }

  /// Change a line's unit. Catalog lines move between g/ml ONLY (B2);
  /// manual lines accept any text.
  void setLineUnit(String lineKey, String unit) {
    final next = [
      for (final l in state.lines)
        if (l.key == lineKey) l.copyWith(unit: unit) else l,
    ];
    state = state.copyWith(lines: next);
  }

  /// Remove a line for the swipe-delete gesture. The view shows the
  /// "Removed <label> · Undo" snackbar; [undoRemove] restores the position.
  ComposerLine removeLine(String lineKey) {
    final index = state.lines.indexWhere((l) => l.key == lineKey);
    if (index < 0) throw StateError('line $lineKey not staged');
    final line = state.lines[index];
    _undoStash = (line: line, index: index);
    final next = [...state.lines]..removeAt(index);
    state = state.copyWith(
      lines: next,
      clearExpanded: state.expanded == 'line:$lineKey',
    );
    return line;
  }

  bool undoRemove() {
    final stash = _undoStash;
    if (stash == null) return false;
    _undoStash = null;
    final next = [...state.lines];
    next.insert(stash.index.clamp(0, next.length), stash.line);
    state = state.copyWith(lines: next);
    return true;
  }

  void clearRemovedStash() => _undoStash = null;

  // ---------------------------------------------------------------------------
  // search (single round trip incl. history)

  void queryChanged(String value) {
    _debounce?.cancel();
    state = state.copyWith(query: value);
    if (value.trim().isEmpty) {
      _generation++;
      state = state.copyWith(
        clearResults: true,
        clearSearchError: true,
        searching: false,
      );
      return;
    }
    // P5 gate mirrors the server trigram contract (core/utils/search_gate).
    if (!isSearchable(value)) {
      _generation++;
      state = state.copyWith(
        searching: false,
        clearResults: true,
        clearSearchError: true,
      );
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => runSearch());
  }

  /// Enter/submit: cancel the pending debounce and fire immediately — the
  /// two must never race a duplicate request for the same text.
  void submitSearch(String value) {
    _debounce?.cancel();
    if (value.trim().isNotEmpty) state = state.copyWith(query: value);
    runSearch();
  }

  Future<void> runSearch() async {
    final query = state.query.trim();
    if (query.isEmpty || !isSearchable(query)) return;
    final generation = ++_generation;
    state = state.copyWith(searching: true, clearSearchError: true);
    FoodSearchPage? page;
    String? failure;
    try {
      page = await ref
          .read(foodRepositoryProvider)
          .searchWithHistory(query, limit: 20);
    } on ApiException catch (e) {
      failure = e.message;
    } on Object {
      failure = 'Search failed — check the connection.';
    }
    if (!ref.mounted) return; // the sheet was torn down mid-flight
    if (generation != _generation) return; // a newer query already answered
    if (page != null && page.hasHistory) {
      // Feed the empty-state "recent chips already visible" cache (the sheet
      // shows it before the first query of the NEXT open), OWNED by this
      // account — another session reads it as empty.
      ref
          .read(composerRecentsCacheProvider.notifier)
          .remember(page, ref.read(authStateProvider).username);
    }
    state = state.copyWith(
      searching: false,
      results: page,
      searchError: failure,
      clearSearchError: failure == null,
    );
  }

  /// Scan re-route: a picked food becomes a line at the DEFAULT portion and
  /// the LINE editor opens primed (grams focused) — "hit → item appears,
  /// ready to adjust", the composer-internal half of the P6b reroute.
  void prefillFromFood(Food food) {
    final before = state.lines.length;
    state = _addCatalogLine(state, food, _defaultGrams(food), 'g');
    final line = state.lines[before];
    final grams = _trim(_defaultGrams(food));
    state = state.copyWith(
      expanded: 'line:${line.key}',
      gramsDrafts: {...state.gramsDrafts, 'line:${line.key}': grams},
    );
  }

  /// Miss-ladder final rung (and the search-empty affordance).
  void openCustomForm({String? prefillName}) {
    state = state.copyWith(
      clearExpanded: true,
      customFormOpen: true,
      customPrefillName: prefillName,
    );
  }

  void closeCustomForm() {
    state = state.copyWith(customFormOpen: false, clearCustomPrefill: true);
  }

  /// P7d: the caller deleted a custom product — every staged line bound to
  /// it is now unsavable (the server would answer `invalid_food`), so the
  /// sheet drops them rather than walking the user into a dead end.
  void dropLinesForFood(int foodId) {
    final next = [
      for (final l in state.lines)
        if (l.foodId != foodId) l,
    ];
    if (next.length == state.lines.length) return;
    state = state.copyWith(
      lines: next,
      clearExpanded: state.expanded == 'food:$foodId',
    );
  }

  /// After a successful add the (+) pulses once — clear the flag so a rebuild
  /// does not replay it.
  void collapsePulse() => clearPulse();

  /// Releases the save-in-flight flag once the host has scheduled its snack /
  /// dismissed the surface: until then back presses are refused (B4), so the
  /// "Meal logged · Undo" snack always gets out even if the tap races the
  /// sheet's own death.
  void endBusy() {
    if (ref.mounted) state = state.copyWith(busy: false);
  }

  // ---------------------------------------------------------------------------
  // drafts (device-local, per date+slot)

  String get _draftUser => ref.read(authStateProvider).username;

  /// P6c: paint the empty-state recall the HONEST way — the dedicated
  /// query-free endpoint, called on open (the session cache remains the
  /// instant first coat between opens). A failure is silent: chips are a
  /// convenience; the search surface never depends on this.
  Future<void> loadRecents() async {
    try {
      final history = await ref.read(foodRepositoryProvider).fetchHistory();
      // F-3: a SUCCESSFUL response always replaces the coat — empty included
      // (the server is authoritative for its own account); only the catch
      // arm below keeps a previous coat intact.
      if (ref.mounted) {
        ref
            .read(composerRecentsCacheProvider.notifier)
            .adopt(history, ref.read(authStateProvider).username);
      }
    } on Object {
      // fetch failure: keep whatever coat the session already has
    }
  }

  Future<void> loadPendingDraft() async {
    final date = state.date;
    // CREATE only (H3): template mode has no diary draft; editing a logged
    // meal must never resurrect an unrelated half-composed one.
    if (date == null || state.mode != ComposerMode.create) return;
    final draft = await const ComposerDraftStore().load(
      _draftUser,
      date,
      state.draftSlot,
    );
    if (!ref.mounted) return;
    if (draft != null && draft.hasContent) {
      state = state.copyWith(pendingDraft: draft);
    }
  }

  /// The back-ladder rung: unsaved items keep a draft, everything else leaves
  /// nothing. Returns whether a draft was written (the sheet shows the
  /// "Draft kept" snackbar only then).
  Future<bool> keepDraft() async {
    final date = state.date;
    if (date == null ||
        state.mode != ComposerMode.create ||
        state.lines.isEmpty) {
      return false;
    }
    await const ComposerDraftStore().save(
      _draftUser,
      ComposerDraft(
        date: date,
        slot: state.draftSlot,
        savedOn: formatDate(_now()),
        savedAt: formatClock(_now()),
        time: state.time,
        name: state.name,
        notes: state.notes,
        lines: [
          for (final l in state.lines)
            ComposerDraftLine(
              foodId: l.foodId,
              label: l.label,
              grams: l.grams,
              unit: l.unit,
              manual: l.manual,
              per100: l.manual ? l.per100 : const {},
            ),
        ],
      ),
    );
    return true;
  }

  /// "Restore / Discard" banner actions.
  void restoreDraft() {
    final draft = state.pendingDraft;
    if (draft == null) return;
    state = state.copyWith(
      time: draft.time.isEmpty ? state.time : draft.time,
      name: draft.name.isEmpty ? state.name : draft.name,
      nameEdited: draft.name.trim().isNotEmpty,
      notes: draft.notes,
      lines: [
        for (final l in draft.lines)
          ComposerLine(
            key: _nextKey(),
            foodId: l.foodId,
            label: l.label,
            grams: l.grams,
            unit: l.unit,
            manual: l.manual,
            per100: l.per100,
          ),
      ],
      clearPendingDraft: true,
    );
  }

  Future<void> discardDraft() async {
    final date = state.date;
    state = state.copyWith(clearPendingDraft: true);
    // Clears the CURRENT day+draft-slot key — even when the banner was never
    // surfaced (loadPendingDraft may still be in flight when the user taps
    // discard on a sheet that has staged lines).
    if (date != null) {
      await const ComposerDraftStore().clear(_draftUser, date, state.draftSlot);
    }
  }

  Future<void> _clearDraftAfterSave() async {
    final date = state.date;
    // create-mode only, mirroring keepDraft: an edit save has no draft.
    if (date == null || state.mode != ComposerMode.create) return;
    await const ComposerDraftStore().clear(_draftUser, date, state.draftSlot);
  }

  // ---------------------------------------------------------------------------
  // save / undo / template hand-off

  /// Assemble the v2 body. Catalog lines carry NO macros (server snapshots);
  /// free-text lines carry their per-100 macros (docs/STACK.md §4).
  Map<String, dynamic> buildWireBody() {
    final body = <String, dynamic>{
      // `date` is REQUIRED by MealCreateV2 (docs/STACK.md §4) — every host
      // passes one explicitly; omitting (rather than null-sending) keeps a
      // programming error loud in the 422 instead of silently misfiling.
      'date': ?state.date,
      'time': state.time,
      if (state.name.trim().isNotEmpty) 'name': state.name.trim(),
      if (state.notes != null) 'notes': state.notes,
      'items': [for (final l in state.lines) l.toWire()],
    };
    return body;
  }

  /// Template bodies from the SAME staged lines — catalog lines only
  /// (decision: templates are food-bound; the view hints when lines drop).
  Recipe? buildTemplate(String name) {
    final catalog = [
      for (final l in state.lines)
        if (!l.manual) l,
    ];
    if (catalog.isEmpty || name.trim().isEmpty) return null;
    return Recipe(
      id: state.templateId ?? 0,
      name: name.trim(),
      description: state.description,
      servings: parseGrams(state.servings) ?? 1,
      ingredients: [
        for (final l in catalog)
          RecipeIngredient(foodId: l.foodId!, grams: l.grams, position: 0),
      ],
    );
  }

  /// Save the meal (create/patch). Returns true on success; failures land in
  /// [ComposerState.error] (the sheet stays — the user can fix and retry).
  Future<bool> save() async {
    if (state.lines.isEmpty) {
      state = state.copyWith(error: 'Add at least one item before saving.');
      return false;
    }
    if (state.isTemplate) return saveTemplate();
    state = state.copyWith(busy: true, clearError: true);
    try {
      final repo = ref.read(mealRepositoryProvider);
      final meal = state.mode == ComposerMode.editMeal
          ? await repo.patchMeal(state.mealId!, buildWireBody())
          : await repo.createMealV2(buildWireBody());
      await _clearDraftAfterSave();
      // The diary DID change — invalidate before any mounted gate: the write
      // happened even if this sheet died mid-flight (B4), and this is the one
      // invalidation owner (the snack no longer repeats it).
      _invalidateDiary();
      if (!ref.mounted) return true;
      // busy STAYS true (B4 + the 250 ms dismiss window): the ladder refuses
      // back while the surface is still resolving the save. Hosts release it
      // via [endBusy] once the snack is scheduled / the sheet is gone.
      state = state.copyWith(saved: true, savedMeal: meal);
      return true;
    } on ApiException catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(busy: false, error: e.message);
      return false;
    } on Object {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: 'Could not save — check the connection.',
      );
      return false;
    }
  }

  Future<bool> saveTemplate() async {
    final name = state.name.trim();
    final body = buildTemplate(name);
    if (body == null) {
      state = state.copyWith(
        error: state.lines.every((l) => l.manual)
            ? 'Templates save catalog items only — none of these lines are '
                  'saved.'
            : 'Name the meal to save it as a template.',
      );
      return false;
    }
    state = state.copyWith(busy: true, clearError: true);
    try {
      final repo = ref.read(recipesRepositoryProvider);
      final saved = state.mode == ComposerMode.templateEdit
          ? await repo.update(state.templateId!, body)
          : await repo.create(body);
      // Same ownership rule as the diary: the controller invalidates (the
      // child scope delegates to the root elements), the snack does not.
      if (!ref.mounted) return true;
      ref.invalidate(recipesListProvider);
      state = state.copyWith(saved: true, savedTemplate: saved);
      return true;
    } on ApiException catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(busy: false, error: e.message);
      return false;
    } on Object {
      if (!ref.mounted) return false;
      state = state.copyWith(
        busy: false,
        error: 'Could not save the template.',
      );
      return false;
    }
  }

  void _invalidateDiary() {
    final date = state.date;
    if (date == null) return;
    ref.invalidate(dailySummaryProvider(date));
    ref.invalidate(weeklySummaryProvider);
  }

  /// "Meal logged · Undo" — Undo deletes the just-created meal.
  Future<void> undoSavedMeal() async {
    final id = state.savedMeal?.id;
    final date = state.date;
    if (id == null) return;
    try {
      await ref.read(mealRepositoryProvider).deleteMeal(id);
      if (date != null) {
        ref.invalidate(dailySummaryProvider(date));
        ref.invalidate(weeklySummaryProvider);
      }
    } on Object {
      // A failed undo is the server's business later (the meal exists; the
      // user can delete it from Today). Never trap the user here.
    }
  }

  // ---------------------------------------------------------------------------
  // custom food (POST /foods then add as a catalog line)

  /// The miss-ladder final rung / in-composer form. Returns the created food
  /// so the view can add + prime it; failures return null with [error] set.
  Future<Food?> createCustomFood({
    required String name,
    required String caloriesText,
    String? protein,
    String? carbs,
    String? fat,
    String? fiber,
    String? sugar,
    String? brand,
    String? portionLabel,
    String? portionGrams,
  }) async {
    final kcal = double.tryParse(caloriesText.trim().replaceAll(',', '.'));
    final trimmed = name.trim();
    if (trimmed.isEmpty || kcal == null || kcal < 0) {
      state = state.copyWith(
        error: 'A custom food needs a name and calories (per 100 g).',
      );
      return null;
    }
    state = state.copyWith(busy: true, clearError: true);
    try {
      final food = await ref
          .read(foodRepositoryProvider)
          .createCustom(
            name: trimmed,
            calories: kcal,
            protein: _optNum(protein),
            carbs: _optNum(carbs),
            fat: _optNum(fat),
            fiber: _optNum(fiber),
            sugar: _optNum(sugar),
            brand: brand,
            // NOTE (N9): the response does not echo fiber/sugar — the caller's
            // entered values stay local to this sheet; the STORED row carries them
            // and meal snapshots see them.
            portionLabel: portionLabel,
            portionGrams: _optNum(portionGrams),
          );
      if (!ref.mounted) return food;
      state = state.copyWith(busy: false, customFormOpen: false);
      return food;
    } on ApiException catch (e) {
      if (!ref.mounted) return null;
      state = state.copyWith(busy: false, error: e.message);
      return null;
    } on Object {
      if (!ref.mounted) return null;
      state = state.copyWith(busy: false, error: 'Could not create the food.');
      return null;
    }
  }

  static double? _optNum(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;
    return double.tryParse(text.replaceAll(',', '.'));
  }

  void clearPulse() {
    if (state.pulseLineKey != null) {
      state = state.copyWith(clearPulse: true);
    }
  }

  void clearError() {
    if (state.error != null) state = state.copyWith(clearError: true);
  }

  static String _trim(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : '$value';
}

/// The client mirror of the server's `meal_type` bands (docs/STACK.md §6:
/// 06:00–10:59 breakfast …) used ONLY for the live time-chip preview; the
/// stored type stays server-derived on every read.
String mealTypeForTimePreview(String time) {
  final hour = int.tryParse(time.split(':').first) ?? -1;
  if (hour >= 6 && hour < 11) return 'breakfast';
  if (hour >= 11 && hour < 14) return 'lunch';
  if (hour >= 14 && hour < 17) return 'snack';
  if (hour >= 17 && hour < 21) return 'dinner';
  return 'other';
}

String mealTypeLabelFor(String type) => switch (type) {
  'breakfast' => 'Breakfast',
  'lunch' => 'Lunch',
  'snack' => 'Snack',
  'dinner' => 'Dinner',
  _ => 'Other',
};

/// Each mounted composer surface (modal sheet, embedded tab, template editor)
/// wraps itself in a ProviderScope overriding THIS — so the autoDispose
/// controller below gets its seed without a family identity problem, and two
/// surfaces never share one state machine.
final composerArgsProvider = Provider<ComposerOpenArgs>(
  (ref) => throw UnimplementedError('every composer surface overrides this'),
);

final composerControllerProvider =
    NotifierProvider.autoDispose<ComposerController, ComposerState>(
      ComposerController.new,
    );
