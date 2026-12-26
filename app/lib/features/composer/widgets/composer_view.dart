import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/config/test_keys.dart';
import '../../../core/utils/date_format.dart';
import '../../../core/utils/search_gate.dart';
import '../../../data/repositories/food_repository.dart';
import '../../../data/repositories/meal_repository.dart';
import '../../../data/repositories/recipes_repository.dart';
import '../../../domain/models/food.dart';
import '../../../domain/models/food_history.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../composer_common.dart';
import '../composer_controller.dart';
import '../composer_draft.dart';
import '../composer_motion.dart';
import '../../today/today_provider.dart';
import '../../trends/trends_provider.dart';
import 'custom_food_form.dart';
import 'grams_editor.dart';
import 'manual_line_form.dart';

/// The composer body, shared by the full-screen sheet route, the embedded
/// Log-tab host and the template editor. Layout per P9: ONE header (title +
/// close + scan, with the merged day·time·type chip and the disclosure
/// toggle), a PINNED search field, a scrollable list whose FIRST children are
/// the header fields (name/notes behind the disclosure; name+servings+
/// description always-on in template mode), and a totals bar that exists once
/// lines exist — and, in the two EDIT modes over stored things (`editMeal`,
/// `templateEdit`), even at zero lines so the commit signal never vanishes.
/// The old order — every chrome row above a single ListView — left ~0 px for
/// results on a keyboard-squeezed phone surface; the small-window follow-up
/// then moved the FIELDS into the list so the PINNED stack (title + chip +
/// disclosure + search ≈ 200 dp) can never outgrow a keyboard-squeezed
/// surface and RenderFlex-overflow. The BACK LADDER is a route concern and
/// lives in `composer_sheet.dart`, not here.
class ComposerView extends ConsumerStatefulWidget {
  const ComposerView({
    super.key,
    this.onSaved,
    this.closable = false,
    this.onClose,
  });

  final void Function(ComposerSaved saved)? onSaved;

  /// P9: the pushed route carries NO AppBar (ONE-header rule), so the close
  /// affordance rides in this view's header row. Embedded hosts (template
  /// editor, ComposerHost) leave it false — they have their own chrome.
  final bool closable;
  final VoidCallback? onClose;

  @override
  ConsumerState<ComposerView> createState() => _ComposerViewState();
}

class _ComposerViewState extends ConsumerState<ComposerView> {
  final _name = TextEditingController();
  final _notes = TextEditingController();
  final _search = TextEditingController();
  final _servings = TextEditingController(text: '1');
  final _description = TextEditingController();
  final _nameFocus = FocusNode();

  /// P9 small-window follow-up: the header fields are the FIRST children of
  /// the list, so revealing them mid-scroll would otherwise leave them
  /// invisible — the toggle animates this position back to the top (duration
  /// token: `expandOpen`, zero under reduced motion → jump).
  final _list = ScrollController();

  /// P9 disclosure state: null = the user never touched it, so a surface
  /// that OPENS with values (edit-meal, a restored draft) auto-reveals —
  /// an existing name must never be invisible/uneditable. Once decided
  /// (either direction) the user's choice sticks for this sheet instance.
  /// The controllers above OUTLIVE the tree — hiding the fields NEVER drops
  /// what was typed, and since P9-follow-up they can also SCROLL out of the
  /// ListView's cache area (the element dies, the controller does not), so a
  /// collapse/expand OR scroll/return round trip restores the values;
  /// `_syncHeader` keeps pushing state into them on every build.
  bool? _detailsChosen;

  // (the name field follows the controller only while unfocused so a
  // time-chip suggestion never fights typing — see _syncHeader)

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = ref.read(composerControllerProvider.notifier);
      controller.loadPendingDraft();
      // P6c: the query-free recall endpoint paints the chips (replacing the
      // "cache only until the first query" compromise).
      controller.loadRecents();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _notes.dispose();
    _search.dispose();
    _servings.dispose();
    _description.dispose();
    _nameFocus.dispose();
    _list.dispose();
    super.dispose();
  }

  void _syncHeader(ComposerState s) {
    if (!_nameFocus.hasFocus && _name.text != s.name) _name.text = s.name;
    if (_notes.text != (s.notes ?? '')) _notes.text = s.notes ?? '';
    if (_servings.text != s.servings) _servings.text = s.servings;
    if (_description.text != (s.description ?? '')) {
      _description.text = s.description ?? '';
    }
  }

  ComposerController get _controller =>
      ref.read(composerControllerProvider.notifier);

  /// Whether the name/notes fields render (non-template modes). Seeded open
  /// when the surface OPENS with a stored value — the edit seed and a draft
  /// restore both flag `nameEdited` for their real name (a time-suggested
  /// "Lunch" does not count, or touching the clock would expand the block).
  /// The latch is assigned during build, before the value is read: the first
  /// build with values decides once, and a later typed-then-cleared name
  /// never yanks the focused field away mid-edit.
  bool _showDetails(ComposerState s) {
    if (s.isTemplate) return true;
    if (_detailsChosen != null) return _detailsChosen!;
    final hasValue =
        (s.nameEdited && s.name.trim().isNotEmpty) ||
        (s.notes?.trim().isNotEmpty ?? false);
    if (hasValue) _detailsChosen = true;
    return hasValue;
  }

  Future<void> _pickTime() async {
    final state = ref.read(composerControllerProvider);
    final parts = state.time.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(parts.first) ?? 12,
        minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
      ),
    );
    if (picked != null && mounted) {
      _controller.setTime(
        '${picked.hour.toString().padLeft(2, '0')}:'
        '${picked.minute.toString().padLeft(2, '0')}',
      );
    }
  }

  /// Scan stays reachable INSIDE the composer (app-bar action). Pick mode:
  /// a hit pops straight back with the food (no review step) and lands as a
  /// primed line; the miss-ladder's custom rung pops a [ComposerMissCustom].
  Future<void> _openScan() async {
    final result = await context.push<Object?>('/scan?pick=1');
    if (!mounted || result == null) return;
    if (result is Food) {
      _controller.prefillFromFood(result);
      showActionSnackBar(
        context,
        'Added ${result.description}',
        undoLabel: 'Undo',
        onUndo: _controller.undoLastAdd,
      );
    } else if (result is ComposerMissCustom) {
      _controller.openCustomForm(prefillName: result.name);
    }
  }

  Future<void> _save() async {
    final wasEdit =
        ref.read(composerControllerProvider).mode == ComposerMode.editMeal;
    final isTemplate = ref.read(composerControllerProvider).isTemplate;
    final ok = await _controller.save();
    if (!ok || !mounted) return;
    final saved = ref.read(composerControllerProvider);
    final result = ComposerSaved(
      meal: saved.savedMeal,
      template: saved.savedTemplate,
      wasEdit: wasEdit,
      isTemplate: isTemplate,
    );
    if (widget.onSaved != null) {
      widget.onSaved!(result);
      // Embedded hosts stay mounted: release the in-flight flag (the sheet
      // variant keeps it busy until its pop, guarding the dismiss window).
      _controller.endBusy();
      return;
    }
    // The sheet dismisses 250 ms (motion table); the caller shows the
    // logged/undo snackbar once the sheet is gone.
    await Future<void>.delayed(ComposerMotion.of(context).dismissAfterSave);
    if (mounted) Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(composerControllerProvider);
    _syncHeader(state);
    final motion = ComposerMotion.of(context);
    final scheme = Theme.of(context).colorScheme;

    // Self-contained Material: the view is mounted inside a full-screen
    // route, a dialog or a plain host — the chips/buttons need an ink
    // ancestor either way.
    //
    // P9 budget: the PINNED stack is the smallest set that can never compete
    // with a keyboard — title row, the merged chip + disclosure (meal modes)
    // and the search field — so a keyboard-squeezed surface spends what is
    // left on RESULTS (the old single-list layout stacked ~370 dp of chrome
    // above them). The small-window follow-up moved the HEADER FIELDS (the
    // revealed name/notes pair, and the template mode's name+servings+
    // description trio, ~124 dp) INTO the list as its first children: pinned,
    // they outgrew a 400x420 surface under a 200 dp keyboard and RenderFlex-
    // overflowed; in the list they degrade to a scroll. The totals bar
    // renders with lines, and in the edit modes even without them (rule
    // below).
    final details = _showDetails(state);
    return Material(
      key: TestKeys.composerSheet,
      color: scheme.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
            child: _header(state, details),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _searchField(scheme),
          ),
          Flexible(
            child: ListView(
              controller: _list,
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
              children: [
                ..._detailsBlock(state, details),
                if (state.pendingDraft != null) _draftBanner(state, scheme),
                _linesSection(state, scheme),
                if (state.hasManualLines && state.isTemplate)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      key: TestKeys.templateHint,
                      'Templates save catalog items; free-text lines are not '
                      'saved.',
                      style: AppText.ui(size: 12, color: scheme.tertiary),
                    ),
                  ),
                if (state.expanded == 'manual')
                  const Padding(
                    padding: EdgeInsets.only(bottom: 10),
                    child: ManualLineForm(),
                  ),
                if (state.query.trim().isNotEmpty && !isSearchable(state.query))
                  const SearchMinLengthNotice(),
                if (state.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      state.error!,
                      key: TestKeys.composerError,
                      style: AppText.ui(size: 13, color: scheme.error),
                    ),
                  ),
                // query-change crossfade (motion table: 150 ms): the OLD
                // section list fades out as the new one fades in — keyed on
                // the query so any state change that swaps sections rides it.
                AnimatedSwitcher(
                  duration: motion.crossfade,
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: Column(
                    key: ValueKey(
                      'sections-${state.query.trim()}-'
                      '${state.searching}-${state.results?.items.length}',
                    ),
                    mainAxisSize: MainAxisSize.min,
                    children: _sections(state, scheme, motion),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
          // P9: the bar renders only when it carries a decision. CREATE (and
          // templateCreate) at zero items had nothing to announce and
          // nothing to save — the ~85 dp belong to the list. Editing an
          // EXISTING stored thing never loses its decision surface: both
          // edit modes keep the bar at zero lines. Removing a stored meal's
          // last item must stay a visible state (a PATCH with an empty
          // items[] is the server contract's way of saying "that meal is
          // now nothing" — refused, docs/STACK.md §4), and a vanished bar
          // would silently delete the user's only signal that the edit can
          // still be committed (P9 follow-up #1; the same stranding applied
          // to a SAVED My Meal in its editor — an embedded ComposerHost has
          // no close X — so `templateEdit` joins the rule).
          if (state.lines.isNotEmpty ||
              state.mode == ComposerMode.editMeal ||
              state.mode == ComposerMode.templateEdit)
            Semantics(
              liveRegion: true,
              label:
                  '${state.lines.length} items, ${state.previewKcal.round()} '
                  'kilocalories',
              child: _totalsBar(state, scheme, motion),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // sections

  /// The PINNED header (P9 small-window follow-up): ONE title row (X · title
  /// · scan — P7a) plus, in meal modes, the merged context chip and the
  /// disclosure toggle. The fields themselves are list-lead children — see
  /// [_detailsBlock] — never part of this stack.
  Widget _header(ComposerState s, bool details) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // P7a: ONE header, ever. Hosts (the full-screen page, the wide
        // dialog, the template pages) must not add their own titled AppBar —
        // the close X and a pushed route's back chevron are chrome
        // affordances, not headers. P9: the X moved OUT of its own row in
        // the sheet into this one — on a keyboard-squeezed surface every
        // standalone 48 dp band is a result row lost.
        Row(
          children: [
            if (widget.closable)
              // The X IS the exit intent (dialog-walls are banned; the
              // ladder silently keeps a draft when there is one).
              IconButton(
                key: TestKeys.composerClose,
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: widget.onClose,
              ),
            Expanded(
              child: Text(
                switch (s.mode) {
                  ComposerMode.create => 'Log meal',
                  ComposerMode.editMeal => 'Edit meal',
                  ComposerMode.templateCreate => 'New My Meal',
                  ComposerMode.templateEdit => 'Edit My Meal',
                },
                key: TestKeys.composerTitle,
                style: AppText.display(size: 20),
              ),
            ),
            IconButton(
              key: TestKeys.composerScan,
              tooltip: 'Scan barcode',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: _openScan,
            ),
          ],
        ),
        if (!s.isTemplate) ...[
          const SizedBox(height: 2),
          // P9: day + time + type were THREE rows (~124 dp). One merged,
          // tappable chip keeps all three readings (the day, dropped once in
          // P6b, stays hinted) and one entry: the time picker. Reuse of
          // dayHint/composerTypeLabel is deliberate — no second formatting.
          // The type piece is THE PREVIEW only: `meal_type` on stored rows
          // stays server-derived from `time` (docs/STACK.md §6).
          Row(
            children: [
              // Flexible + single-line ellipsis: the merged label is the
              // widest it ever gets ("Dec 19 · 21:43 · Dinner"); on a narrow
              // phone it must degrade to clipping, never to a Row overflow.
              Flexible(
                child: ActionChip(
                  key: TestKeys.composerTimeChip,
                  avatar: const Icon(Icons.schedule, size: 18),
                  label: Text(
                    _contextLabel(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: _pickTime,
                ),
              ),
            ],
          ),
          // The optional fields hide BEHIND a disclosure: they are the
          // rarest input in the composer and, left visible, they pushed the
          // results under the fold (the P9 bug).
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: TestKeys.composerDetailsToggle,
              onPressed: () {
                final opening = !details;
                setState(() => _detailsChosen = opening);
                // Small-window follow-up: the revealed fields are the LEAD
                // of the list, so a mid-scroll reveal must bring them on
                // stage. `expandOpen` is the motion-table token for an
                // opening block; under reduced motion it collapses to
                // Duration.zero and the scroll must be a JUMP — animateTo
                // asserts duration > zero, so handle the token here.
                if (opening && _list.hasClients && _list.offset > 0) {
                  final toTop = ComposerMotion.of(context).expandOpen;
                  if (toTop == Duration.zero) {
                    _list.jumpTo(0);
                  } else {
                    _list.animateTo(0, duration: toTop, curve: Curves.easeOut);
                  }
                }
              },
              icon: const Icon(Icons.edit_note, size: 18),
              label: Text(details ? 'Hide name & notes' : 'Add name & notes'),
            ),
          ),
        ],
      ],
    );
  }

  /// The header fields, now the FIRST children of the scrollable list (P9
  /// small-window follow-up — pinned above the search they overflowed a
  /// keyboard-squeezed surface; here they degrade to a scroll instead). Meal
  /// modes gate them behind the disclosure toggle; template mode keeps them
  /// ALWAYS visible (name is required there, servings/description define the
  /// My Meal — and `ComposerHost` still renders no close X: the chrome set is
  /// untouched, only the scroll axis moved). The TextField controllers live
  /// in this state object, so a field scrolled out of the cache area dies and
  /// is later rebuilt WITH its value; `_syncHeader` keeps re-seeding them
  /// from the controller every build, focused field or not.
  List<Widget> _detailsBlock(ComposerState s, bool details) {
    if (s.isTemplate) {
      return [
        TextField(
          key: TestKeys.composerName,
          controller: _name,
          focusNode: _nameFocus,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Name'),
          onChanged: (value) => _controller.setName(value),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.composerServings,
                controller: _servings,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Servings'),
                onChanged: _controller.setServings,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: TextField(
                key: TestKeys.composerDescription,
                controller: _description,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                ),
                onChanged: _controller.setDescription,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
      ];
    }
    if (!details) return const [];
    return [
      TextField(
        key: TestKeys.composerName,
        controller: _name,
        focusNode: _nameFocus,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Meal name'),
        onChanged: (value) => _controller.setName(value),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('composer_notes'),
        controller: _notes,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(labelText: 'Notes (optional)'),
        onChanged: (v) => _controller.setNotes(v),
      ),
      const SizedBox(height: 10),
    ];
  }

  /// `Dec 19 · 13:42 · Lunch` — the merged context chip label (P9). A null
  /// date (the date-less variants) or an empty time degrades to what the
  /// surface actually knows, never to `null` text.
  String _contextLabel(ComposerState s) => [
    if (s.date != null) dayHint(s.date!),
    if (s.time.isNotEmpty) s.time,
    composerTypeLabel(s.time),
  ].nonNulls.join(' · ');

  Widget _draftBanner(ComposerState s, ColorScheme scheme) {
    final draft = s.pendingDraft!;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        key: TestKeys.draftBanner,
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              Icon(
                Icons.edit_note,
                size: 18,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // Passive banner chip: "Draft from Dec 18, 13:42 —
                  // Restore/Discard" (F7: the day, not just the clock).
                  'Draft from ${_draftAge(draft)}',
                  style: AppText.ui(
                    size: 13,
                    weight: FontWeight.w600,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
              TextButton(
                key: TestKeys.draftRestore,
                onPressed: () {
                  _controller.restoreDraft();
                  // Restore is INSTANT (no entrance animation — spec).
                },
                child: const Text('Restore'),
              ),
              TextButton(
                key: TestKeys.draftDiscard,
                onPressed: () => _controller.discardDraft(),
                child: const Text('Discard'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// "Dec 18, 13:42" — the day rides along so yesterday's draft is honest.
  String _draftAge(ComposerDraft draft) {
    final keptOn = draft.savedOn.isNotEmpty ? draft.savedOn : draft.date;
    final label = dayHint(keptOn);
    return label == null ? draft.savedAt : '$label, ${draft.savedAt}';
  }

  Widget _linesSection(ComposerState s, ColorScheme scheme) {
    // P9: the empty-state hint is GONE — the always-visible pinned search IS
    // the invitation, and the text cost a result row on short surfaces.
    if (s.lines.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        for (final line in s.lines)
          _LineEntrance(
            key: ValueKey('enter-${line.key}'),
            motion: ComposerMotion.of(context),
            pulse: s.pulseLineKey == line.key,
            onPulseConsumed: _controller.collapsePulse,
            child: _lineRow(line, s, scheme),
          ),
      ],
    );
  }

  Widget _lineRow(ComposerLine line, ComposerState s, ColorScheme scheme) {
    final editing = s.expanded == 'line:${line.key}';
    final gramsText = ComposerController.trimGrams(line.grams);
    void remove() {
      final removed = _controller.removeLine(line.key);
      showActionSnackBar(
        context,
        'Removed ${removed.label}',
        undoLabel: 'Undo',
        onUndo: _controller.undoRemove,
      );
    }

    return Dismissible(
      key: ValueKey('dismiss-${line.key}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: scheme.error,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: Icon(Icons.delete_outline, color: scheme.onError),
      ),
      onDismissed: (_) => remove(),
      child: Column(
        key: TestKeys.composerLine(line.key),
        children: [
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            onTap: () => _controller.toggleExpand(
              'line:${line.key}',
              seedGrams: gramsText,
            ),
            // a11y: name → grams → kcal read order (semantics label).
            title: Text(
              line.label,
              style: AppText.ui(size: 14, weight: FontWeight.w600),
            ),
            subtitle: Text(
              '$gramsText ${line.unit} · ${line.previewKcal.round()} kcal'
              '${line.manual ? ' · manual' : ''}',
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
            // P7c: the ✕ makes the removal VISIBLE (the swipe stays as the
            // fast path — same removeLine + undo, one gesture either way).
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: TestKeys.composerLineRemove(line.key),
                  tooltip: 'Remove item',
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close, color: scheme.error),
                  onPressed: remove,
                ),
                Icon(
                  Icons.edit_outlined,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
          _ExpansionReveal(
            open: editing,
            motion: ComposerMotion.of(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: GramsEditor(
                key: ValueKey('line-edit-${line.key}'),
                tag: 'line-${line.key}',
                initialText: s.gramsDrafts['line:${line.key}'] ?? gramsText,
                food: null,
                lineUnit: line.unit,
                onUnit: line.foodId == null
                    ? null
                    : (unit) => _controller.setLineUnit(line.key, unit),
                submitLabel: 'Done',
                onDraft: (v) =>
                    _controller.setGramsDraft('line:${line.key}', v),
                onAdd: (text) => _controller.commitLineGrams(line.key, text),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchField(ColorScheme scheme) {
    return SearchBar(
      key: TestKeys.composerSearch,
      controller: _search,
      hintText: 'Search foods…',
      leading: const Icon(Icons.search),
      onChanged: _controller.queryChanged,
      onSubmitted: (value) {
        if (isSearchable(value)) _controller.submitSearch(value);
      },
    );
  }

  List<Widget> _sections(
    ComposerState s,
    ColorScheme scheme,
    ComposerMotionScale motion,
  ) {
    final out = <Widget>[];
    final query = s.query.trim();
    if (query.isEmpty) {
      // Empty state: recent chips ALREADY visible — the session cache holds
      // the last GET /foods/history answer (loaded on open by the view) or
      // the newest fused search; per-account scoped (composer_common).
      if (s.customFormOpen) {
        out.add(_customCard(s));
      }
      final cached = ref.watch(composerRecentsProvider);
      if (cached != null && !cached.isEmpty) {
        out.addAll(
          _historySections(
            cached.recentItems,
            s.isTemplate ? const [] : cached.pastMeals,
            s.isTemplate ? const [] : cached.templates,
          ),
        );
      }
      if (out.isEmpty) {
        out.add(_manualDoor());
        out.add(
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: TestKeys.composerCustomEntry,
              onPressed: () => _controller.openCustomForm(),
              icon: const Icon(Icons.add_moderator_outlined),
              label: const Text('Create custom food'),
            ),
          ),
        );
      } else {
        out.add(_manualDoor());
      }
      return out;
    }
    if (s.searching) {
      // skeletons only on FIRST load; query-change crossfades (motion table)
      out.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 18),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );
      return out;
    }
    if (s.searchError != null) {
      out.add(
        ErrorView(
          title: 'Search failed',
          message: s.searchError!,
          onRetry: _controller.runSearch,
        ),
      );
      return out;
    }
    final page = s.results;
    if (page == null) return out;
    out.addAll(
      _historySections(
        page.recentItems,
        // H4: template mode keeps recent-items but drops the past-meal and
        // template rows — their Log/re-log calls need a DATE the date-less
        // variant does not have (guaranteed 422 chips are worse than fewer
        // sections).
        s.isTemplate ? const [] : page.pastMeals,
        s.isTemplate ? const [] : page.templates,
      ),
    );
    if (page.items.isNotEmpty) {
      out.add(
        SectionTitle(
          page.total > page.items.length
              ? '${page.items.length} of ${page.total} foods'
              : '${page.total} ${page.total == 1 ? 'food' : 'foods'}',
        ),
      );
      for (var i = 0; i < page.items.length; i++) {
        out.add(_foodResult(page.items[i], i, s, scheme));
      }
      out.add(_manualDoor());
    } else if (page.recentItems.isEmpty && page.pastMeals.isEmpty) {
      out.add(
        EmptyState(
          key: const Key('composer_search_empty'),
          title: 'Nothing found',
          icon: Icons.qr_code_scanner,
          message: 'Try another word, scan, or add it by hand.',
          action: Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                key: TestKeys.composerManualAdd,
                onPressed: () => _controller.toggleExpand('manual'),
                icon: const Icon(Icons.edit_note),
                label: const Text('Add by hand'),
              ),
              OutlinedButton.icon(
                key: TestKeys.composerCustomEntry,
                onPressed: () => _controller.openCustomForm(),
                icon: const Icon(Icons.add_moderator_outlined),
                label: const Text('Create custom food'),
              ),
            ],
          ),
        ),
      );
    }
    if (s.customFormOpen) out.add(_customCard(s));
    return out;
  }

  /// "Add by hand" stays reachable whatever the section currently shows —
  /// recents or results must never hide the free-text door (it is one of the
  /// three the empty state promises). Rendered AT MOST once per pass, and not
  /// while the form itself is the open expansion.
  Widget _manualDoor() {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: TestKeys.composerManualAdd,
        onPressed: () => _controller.toggleExpand('manual'),
        icon: const Icon(Icons.edit_note),
        label: const Text('Add by hand'),
      ),
    );
  }

  List<Widget> _historySections(
    List<RecentItem> recents,
    List<PastMeal> past,
    List<HistoryTemplate> templates,
  ) {
    final out = <Widget>[];
    if (recents.isNotEmpty) {
      out.add(SectionTitle('Recent'));
      for (var i = 0; i < recents.length && i < 6; i++) {
        out.add(_recentRow(recents[i], i));
      }
    }
    if (past.isNotEmpty) {
      out.add(SectionTitle('Your meals'));
      for (var i = 0; i < past.length && i < 4; i++) {
        out.add(_pastMealRow(past[i], i));
      }
    }
    if (templates.isNotEmpty) {
      out.add(SectionTitle('My Meals'));
      for (var i = 0; i < templates.length && i < 4; i++) {
        out.add(_templateRow(templates[i], i));
      }
    }
    return out;
  }

  Widget _recentRow(RecentItem item, int index) {
    final scheme = Theme.of(context).colorScheme;
    final s2 = ref.read(composerControllerProvider);
    // Identity, not index (F-micro): a refiltered recents list must not
    // re-seed a stale draft onto the shifted row.
    final editKey = 'recent:${item.foodId ?? item.label}';
    final tag = 'recent-$index';
    final expanded = ref.read(composerControllerProvider).expanded == editKey;
    return Card(
      key: TestKeys.composerRecentRow(index),
      margin: const EdgeInsets.only(bottom: 6),
      child: Column(
        children: [
          ListTile(
            dense: true,
            // SHORT tap = add instantly at the last grams; LONG = expand.
            onTap: () {
              if (_controller.addRecentLine(item)) {
                showActionSnackBar(
                  context,
                  'Added ${item.label}',
                  undoLabel: 'Undo',
                  onUndo: _controller.undoLastAdd,
                );
              }
            },
            onLongPress: () => _controller.toggleExpand(
              editKey,
              seedGrams: ComposerController.trimGrams(item.lastGrams),
            ),
            title: Text(
              item.label,
              style: AppText.ui(size: 14, weight: FontWeight.w600),
            ),
            subtitle: Text(
              // "+badge ×N·last 200 g" quick-add affordance (spec).
              item.badgeLabel,
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
            trailing: Icon(Icons.add_circle_outline, color: scheme.primary),
          ),
          _ExpansionReveal(
            open: expanded,
            motion: ComposerMotion.of(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: GramsEditor(
                key: ValueKey('recent-edit-${item.foodId ?? item.label}'),
                tag: tag,
                initialText: s2.gramsDrafts[editKey],
                food: null,
                submitLabel: 'Add',
                onDraft: (v) => _controller.setGramsDraft(editKey, v),
                onAdd: (text) {
                  final grams = double.tryParse(text.replaceAll(',', '.'));
                  if (grams == null ||
                      ComposerController.parseGrams(text) == null) {
                    return false;
                  }
                  return _controller.addRecentLine(item, gramsOverride: grams);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pastMealRow(PastMeal meal, int index) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: TestKeys.composerPastMealRow(index),
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        title: Text(
          meal.name,
          style: AppText.ui(size: 14, weight: FontWeight.w600),
        ),
        subtitle: Text(
          '×${meal.uses} · last ${meal.date ?? '—'} · '
          '${meal.totals.calories.round()} kcal',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        trailing: ActionChip(
          key: TestKeys.composerPastMealRelog(index),
          avatar: const Icon(Icons.replay, size: 18),
          label: const Text('Re-log'),
          onPressed: () => _relog(meal.mealId, meal.name),
        ),
      ),
    );
  }

  /// Re-log = the primary repeat-eating gesture (plan §0). Server-side copy
  /// into the composer's date (snapshots carried), then the line shows up as a
  /// staged line the user can adjust before saving.
  Future<void> _relog(int mealId, String name) async {
    final date = ref.read(composerControllerProvider).date;
    try {
      final meal = await ref
          .read(mealRepositoryProvider)
          .relogMeal(mealId, date: date);
      if (!mounted) return;
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      showActionSnackBar(
        context,
        'Re-logged ${meal.displayName}',
        undoLabel: 'Undo',
        onUndo: () async {
          await ref.read(mealRepositoryProvider).deleteMeal(meal.id);
          ref.invalidate(dailySummaryProvider(meal.date));
          ref.invalidate(weeklySummaryProvider);
        },
      );
    } on Object catch (e) {
      if (!mounted) return;
      showAppSnackBar(context, 'Could not re-log: $e', isError: true);
    }
  }

  Widget _templateRow(HistoryTemplate template, int index) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: TestKeys.composerTemplateRow(index),
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        title: Text(
          template.name,
          style: AppText.ui(size: 14, weight: FontWeight.w600),
        ),
        subtitle: Text(
          '${template.itemCount} items · ${template.totals.calories.round()} kcal',
          style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
        ),
        trailing: ActionChip(
          key: TestKeys.composerTemplateLog(index),
          avatar: const Icon(Icons.play_circle_outline, size: 18),
          label: const Text('Log'),
          onPressed: () => _logTemplate(template),
        ),
      ),
    );
  }

  Future<void> _logTemplate(HistoryTemplate template) async {
    final date = ref.read(composerControllerProvider).date;
    try {
      final meal = await ref
          .read(recipesRepositoryProvider)
          .log(
            template.id,
            date: date ?? '',
            time: formatClock(DateTime.now()),
            servings: 1,
          );
      if (!mounted) return;
      ref.invalidate(dailySummaryProvider(meal.date));
      ref.invalidate(weeklySummaryProvider);
      showActionSnackBar(
        context,
        'Logged ${meal.displayName}',
        undoLabel: 'Undo',
        onUndo: () async {
          await ref.read(mealRepositoryProvider).deleteMeal(meal.id);
          ref.invalidate(dailySummaryProvider(meal.date));
          ref.invalidate(weeklySummaryProvider);
        },
      );
    } on Object catch (e) {
      if (!mounted) return;
      showAppSnackBar(context, 'Could not log: $e', isError: true);
    }
  }

  Widget _foodResult(
    Food food,
    int index,
    ComposerState s,
    ColorScheme scheme,
  ) {
    final editKey = 'food:${food.id}';
    final tag = 'food-${food.id}';
    final expanded = s.expanded == editKey;
    // Restored P4a-era row polish: identity line brand · weight, plus the
    // per-100 kcal readout — and the server-resolved thumbnail, degrading to
    // the same glyph the pre-P3 rows had (never a broken image).
    final identity = [
      if (food.brandLine != null) food.brandLine!,
      if (food.quantityLabel != null) food.quantityLabel!,
    ].join(' · ');
    return Card(
      key: TestKeys.composerFoodResult(index),
      margin: const EdgeInsets.only(bottom: 6),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            dense: true,
            leading: _ResultThumb(food: food, index: index),
            // a11y read order name → brand → weight → grams → kcal.
            title: Semantics(
              label:
                  '${food.description}'
                  '${food.brandLine == null ? '' : ', ${food.brandLine}'}'
                  '${food.quantityLabel == null ? '' : ', ${food.quantityLabel}'}, '
                  '${food.subtitle}',
              child: Text(
                food.description,
                style: AppText.ui(size: 14, weight: FontWeight.w600),
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (identity.isNotEmpty)
                  Text(
                    identity,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                Text(
                  food.subtitle,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            trailing: const Icon(Icons.add_circle_outline),
            // tap = expand IN PLACE (accordion: exactly one open).
            onTap: () => _controller.toggleExpand(
              editKey,
              seedGrams: ComposerController.trimGrams(
                ComposerController.defaultGramsFor(food),
              ),
            ),
            // P7d: only the user's OWN customs are deletable (the server
            // answers 404 for everything else, worded).
            onLongPress: food.source == 'custom'
                ? () => _deleteCustomFood(food)
                : null,
          ),
          _ExpansionReveal(
            open: expanded,
            motion: ComposerMotion.of(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: GramsEditor(
                key: ValueKey('food-edit-${food.id}'),
                tag: tag,
                initialText: s.gramsDrafts[editKey],
                food: food,
                onDraft: (v) => _controller.setGramsDraft(editKey, v),
                // After add the expansion STAYS OPEN; (+) pulses; a second
                // tap produces a second line (the controller never merges).
                onAdd: (text) => _controller.addFoodLine(food, text),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _customCard(ComposerState s) => CustomFoodForm(
    key: const ValueKey('custom-form'),
    prefillName: s.customPrefillName,
    busy: s.busy,
    onSubmit: (form) async {
      final food = await _controller.createCustomFood(
        name: form.name,
        caloriesText: form.calories,
        protein: form.protein,
        carbs: form.carbs,
        fat: form.fat,
        fiber: form.fiber,
        sugar: form.sugar,
        brand: form.brand,
        portionLabel: form.portionLabel,
        portionGrams: form.portionGrams,
      );
      if (food == null || !mounted) return;
      // Same re-route as a scan HIT: the product lands at its DEFAULT
      // portion (serving grams, else 100 g) with the editor primed open.
      _controller.prefillFromFood(food);
      // P7d: creation is CANCELLABLE — undo drops the line AND deletes the
      // row while it is still unreferenced (nothing else can point at a
      // food created four seconds ago, so the 409 path cannot fire here).
      showActionSnackBar(
        context,
        'Created and added ${food.description}',
        undoLabel: 'Undo',
        onUndo: () async {
          if (mounted) _controller.undoLastAdd();
          try {
            await ref.read(foodRepositoryProvider).deleteFood(food.id);
          } on Object catch (e) {
            if (!mounted) return;
            showAppSnackBar(
              context,
              e is ApiException ? e.message : 'The food could not be deleted',
              isError: true,
            );
          }
        },
      );
    },
    onCancel: _controller.closeCustomForm,
  );

  /// P7d: long-press a CUSTOM row in the results — the catalog stays tidy
  /// without leaving the sheet. Refusals (409 food_in_use, 404) surface the
  /// server's worded message; staged lines for the food drop on success.
  Future<void> _deleteCustomFood(Food food) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete custom food?',
      message:
          '“${food.description}” leaves your catalog. Logged meals keep '
          'their history.',
      confirmLabel: 'Delete',
      confirmKey: TestKeys.customDeleteConfirm,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(foodRepositoryProvider).deleteFood(food.id);
    } on Object catch (e) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        e is ApiException ? e.message : 'The food could not be deleted',
        isError: true,
      );
      return;
    }
    _controller.dropLinesForFood(food.id);
    if (!mounted) return;
    showAppSnackBar(context, 'Deleted ${food.description}');
    // runSearch is self-gated (empty/short queries answer without a call).
    _controller.runSearch();
  }

  Widget _totalsBar(
    ComposerState s,
    ColorScheme scheme,
    ComposerMotionScale motion,
  ) {
    return Material(
      key: TestKeys.composerTotalsBar,
      color: scheme.surface,
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        Text(
                          key: TestKeys.composerCount,
                          '${s.lines.length} '
                          '${s.lines.length == 1 ? 'item' : 'items'} ·',
                          style: AppText.ui(size: 13, weight: FontWeight.w600),
                        ),
                        const SizedBox(width: 6),
                        // 250 ms count-roll per the motion table (zero under
                        // reduced motion via ComposerMotionScale).
                        TweenAnimationBuilder<double>(
                          key: TestKeys.composerKcal,
                          tween: Tween(begin: 0, end: s.previewKcal),
                          duration: motion.totalsRoll,
                          curve: Curves.easeOutCubic,
                          builder: (_, value, _) => Text(
                            '${value.round()} kcal',
                            style: AppText.display(
                              size: 16,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  // At zero lines (EDIT mode only) the macro strip would
                  // read the pure noise "P 0 · C 0 · F 0" — the hint takes
                  // its place and EXPLAINS the disabled save button instead.
                  if (s.lines.isEmpty)
                    Text(
                      key: TestKeys.composerEmptyHint,
                      'Add at least one item to save',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  else
                    Text(
                      key: TestKeys.composerMacros,
                      'P ${s.previewMacro('protein').round()} · '
                      'C ${s.previewMacro('carbs').round()} · '
                      'F ${s.previewMacro('fat').round()}',
                      style: AppText.ui(
                        size: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              key: TestKeys.composerSave,
              onPressed: s.busy || s.lines.isEmpty ? null : _save,
              icon: s.busy
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check),
              label: Text(s.isTemplate ? 'Save meal' : 'Log meal'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Result-row thumbnail (restored from the P3 polish): `front_200` (else
/// `front_400`), loading/error degrading to the food glyph placeholder.
class _ResultThumb extends StatelessWidget {
  const _ResultThumb({required this.food, required this.index});

  final Food food;
  final int index;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      key: TestKeys.composerFoodImagePlaceholder(index),
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.restaurant_outlined,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
    );
    final url = food.frontImageUrl;
    if (url == null) return placeholder;
    return SizedBox(
      width: 44,
      height: 44,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Image.network(
          url,
          key: TestKeys.composerFoodImage(index),
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder,
          loadingBuilder: (context, child, progress) =>
              progress == null ? child : placeholder,
        ),
      ),
    );
  }
}

/// Expansion open/close (motion table: 250 ms decelerate in, 200 ms accelerate
/// out) via SizeTransition; the child is HELD while collapsing so the animation
/// has something to size. Reduced motion → zero-length → appears/vanishes.
class _ExpansionReveal extends StatefulWidget {
  const _ExpansionReveal({
    required this.open,
    required this.motion,
    required this.child,
  });

  final bool open;
  final ComposerMotionScale motion;
  final Widget child;

  @override
  State<_ExpansionReveal> createState() => _ExpansionRevealState();
}

class _ExpansionRevealState extends State<_ExpansionReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.motion.expandOpen,
    value: widget.open ? 1 : 0,
  );
  Widget? _held;

  @override
  void initState() {
    super.initState();
    if (widget.open) _held = widget.child;
  }

  @override
  void didUpdateWidget(_ExpansionReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open == oldWidget.open) return;
    if (widget.open) {
      _held = widget.child;
      _c.duration = widget.motion.expandOpen;
      _c.forward(from: 0);
    } else {
      _c.duration = widget.motion.expandClose;
      _c.reverse().whenCompleteOrCancel(() {
        if (mounted) setState(() => _held = null);
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.open ? widget.child : _held;
    _held = child;
    if (child == null) return const SizedBox.shrink();
    return ClipRect(
      child: SizeTransition(
        sizeFactor: CurvedAnimation(
          parent: _c,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        ),
        alignment: const Alignment(-1.0, -1.0),
        child: child,
      ),
    );
  }
}

/// Item slide+fade into the list (200 ms, motion table) plus the one-shot
/// pulse of the line a fresh (+) produced (scale 0.96 → 1 over the + pulse).
/// The pulse flag is CONSUMED (cleared) so a later rebuild replays nothing.
class _LineEntrance extends StatefulWidget {
  const _LineEntrance({
    super.key,
    required this.motion,
    required this.pulse,
    required this.onPulseConsumed,
    required this.child,
  });

  final ComposerMotionScale motion;
  final bool pulse;
  final VoidCallback onPulseConsumed;
  final Widget child;

  @override
  State<_LineEntrance> createState() => _LineEntranceState();
}

class _LineEntranceState extends State<_LineEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.motion.itemSlide,
  );
  bool _consumed = false;

  @override
  void initState() {
    super.initState();
    _c.forward();
    if (widget.pulse) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_consumed) {
          _consumed = true;
          widget.onPulseConsumed();
        }
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slide = Tween<Offset>(
      begin: const Offset(0, -0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic));
    final scale = Tween<double>(
      begin: widget.pulse ? ComposerMotion.plusPulseScale : 1,
      end: 1,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeOut));
    return FadeTransition(
      opacity: _c,
      child: SlideTransition(
        position: slide,
        child: ScaleTransition(scale: scale, child: widget.child),
      ),
    );
  }
}

/// "Dec 18" from a wire date; null on malformed input (the caller degrades to
/// whatever single field it has).
String? dayHint(String isoDate) => formatMonthDay(parseDateOnly(isoDate));

/// Client-side type label for the LIVE time chip (the STORED meal_type always
/// comes from the server — docs/STACK.md §6).
String composerTypeLabel(String time) =>
    mealTypeLabelFor(mealTypeForTimePreview(time));
