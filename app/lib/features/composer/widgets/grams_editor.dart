import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/config/test_keys.dart';
import '../../../domain/models/food.dart';
import '../../../features/scan/widgets/review_logic.dart';
import '../../../theme.dart';
import '../composer_controller.dart';
import '../composer_motion.dart';

/// The shared "amount" editor: grams field (+ unit toggle for catalog lines,
/// portion chips, live kcal preview, big (+)). ONE widget backs BOTH the
/// search-row expansion and the inline item-row grams edit — the spec's
/// "same widget pattern" — and the pulse/bounce motion collapses to nothing
/// under reduced motion via [ComposerMotionScale].
class GramsEditor extends StatefulWidget {
  const GramsEditor({
    super.key,
    required this.tag,
    required this.initialText,
    required this.food,
    required this.onAdd,
    this.onDraft,
    this.lineUnit,
    this.onUnit,
    this.submitLabel = 'Add',
  });

  final String tag;

  /// Seed text for the amount field. The CALLER passes the live draft under
  /// the expansion key (re-expanding restores unsaved input — accordion rule),
  /// falling back to the line's stored amount. Null starts empty.
  final String? initialText;

  /// The catalog food behind the expansion (chips + preview); null for a
  /// manual/free-text line where calories are typed, not derived.
  final Food? food;

  /// (gramsText) → true when the line was taken; false keeps the editor open
  /// and marks the field invalid (never silently swallows the input).
  final bool Function(String gramsText) onAdd;

  /// Mirrors the unsaved text into the controller draft (accordion rule:
  /// re-expanding restores it).
  final ValueChanged<String>? onDraft;

  /// Set while editing an EXISTING catalog line: only g|ml toggles apply (B2
  /// — a food_id item must stay within the product's macro basis).
  final String? lineUnit;
  final ValueChanged<String>? onUnit;
  final String submitLabel;

  @override
  State<GramsEditor> createState() => _GramsEditorState();
}

class _GramsEditorState extends State<GramsEditor>
    with SingleTickerProviderStateMixin {
  late final TextEditingController _grams;
  final FocusNode _focus = FocusNode();
  bool _invalid = false;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: ComposerMotion.of(context).plusPulse,
  );
  late final Animation<double> _pulseScale = Tween(
    begin: ComposerMotion.plusPulseScale,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeOut));

  @override
  void initState() {
    super.initState();
    _grams = TextEditingController(text: widget.initialText ?? '');
    // NOTE: no onDraft here — mirroring the seed into the controller during
    // initState would MODIFY A PROVIDER WHILE BUILDING. The expansion already
    // seeded the draft when it opened (ComposerController.toggleExpand).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _grams.dispose();
    _focus.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _submit() {
    final ok = widget.onAdd(_grams.text);
    setState(() => _invalid = !ok);
    if (ok && mounted) {
      _pulse.forward(from: 0);
      // spec: add = pulse + haptic (haptics are a device-only channel)
      if (!kIsWeb) HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chips = widget.food == null
        ? const <FoodPortionOption>[]
        : ReviewQuantity.renderableChips(widget.food!.portionOptions);
    final grams = double.tryParse(_grams.text.trim().replaceAll(',', '.'));
    final per100 = widget.food?.calories;
    final preview = grams == null || grams <= 0 || per100 == null
        ? null
        : per100 * grams / 100;
    return Column(
      key: Key('grams_editor_${widget.tag}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                key: TestKeys.composerExpansionGrams(widget.tag),
                controller: _grams,
                focusNode: _focus,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: widget.lineUnit == 'ml' ? 'Millilitres' : 'Grams',
                  errorText: _invalid ? 'Enter more than 0 (≤ 5000)' : null,
                ),
                onChanged: (value) {
                  widget.onDraft?.call(value);
                  if (_invalid) setState(() => _invalid = false);
                },
                onSubmitted: (_) => _submit(),
              ),
            ),
            if (widget.onUnit != null) ...[
              const SizedBox(width: 10),
              _UnitToggle(
                unit: widget.lineUnit ?? 'g',
                onChanged: widget.onUnit!,
              ),
            ],
            const SizedBox(width: 10),
            // The big (+): after a successful add the expansion STAYS open
            // (second + = second line, no merge); the button pulses 100 ms.
            ScaleTransition(
              key: Key('plus_pulse_${widget.tag}'),
              scale: _pulseScale,
              child: FilledButton.icon(
                key: TestKeys.composerExpansionAdd(widget.tag),
                onPressed: _submit,
                icon: const Icon(Icons.add),
                label: Text(widget.submitLabel),
              ),
            ),
          ],
        ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final option in chips)
                _BouncyChip(
                  key: ValueKey('portion-${widget.tag}-${option.key}'),
                  chipKey: TestKeys.composerPortionChip(
                    '${widget.tag}_${option.key}',
                  ),
                  duration: ComposerMotion.of(context).chipBounce,
                  // scale bounce on select (motion table: 120 ms easeOutBack);
                  // zero under reduced motion via the resolver.
                  onTap: () {
                    final g = option.grams;
                    if (g == null) return;
                    setState(
                      () => _grams.text = ComposerController.trimGrams(g),
                    );
                    widget.onDraft?.call(_grams.text);
                  },
                  label: Text(option.chipLabel),
                ),
            ],
          ),
        ],
        if (preview != null) ...[
          const SizedBox(height: 8),
          // grams number tween (motion table: 150 ms easeOut), zero under
          // reduced motion via the resolver — the preview rolls with the
          // typed amount instead of snapping.
          TweenAnimationBuilder<int>(
            tween: IntTween(begin: 0, end: preview.round()),
            duration: ComposerMotion.of(context).gramsTween,
            curve: Curves.easeOut,
            builder: (_, value, _) => Text(
              '≈ $value kcal',
              key: TestKeys.composerExpansionPreview(widget.tag),
              style: AppText.ui(size: 13, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }
}

class _UnitToggle extends StatelessWidget {
  const _UnitToggle({required this.unit, required this.onChanged});

  final String unit;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<String>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(value: 'g', label: Text('g')),
        ButtonSegment(value: 'ml', label: Text('ml')),
      ],
      selected: {unit},
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

/// Portion chip with the spec'd 120 ms easeOutBack press bounce (the composer
/// motion table's "chip select"). [duration] is zero under reduced motion, so
/// the press then reads as an instant state change.
class _BouncyChip extends StatefulWidget {
  const _BouncyChip({
    super.key,
    required this.chipKey,
    required this.duration,
    required this.onTap,
    required this.label,
  });

  final Key chipKey;
  final Duration duration;
  final VoidCallback onTap;
  final Text label;

  @override
  State<_BouncyChip> createState() => _BouncyChipState();
}

class _BouncyChipState extends State<_BouncyChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      // keep the ActionChip's semantics/tap-target; drive only the scale
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: () {
        setState(() => _pressed = false);
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: widget.duration,
        curve: Curves.easeOutBack,
        child: ActionChip(
          key: widget.chipKey,
          label: widget.label,
          // the real tap stays on the chip for a11y (buttons, not gestures,
          // per the spec's accessibility rule)
          onPressed: () {
            setState(() => _pressed = false);
            widget.onTap();
          },
        ),
      ),
    );
  }
}
