import 'package:flutter/material.dart';

/// The composer's motion table (P6b interaction spec, condensed):
///
/// | moment                        | duration | curve          |
/// |-------------------------------|----------|----------------|
/// | sheet in                      | 300 ms   | emphasizedDecelerate |
/// | sheet out / save dismiss    | 250 ms   | emphasizedAccelerate |
/// | item row slide into the list  | 200 ms   | decelerate     |
/// | expansion open / close        | 250/200  | decel / accel  |
/// | expansion content fade        | 150 ms   | linear-ish     |
/// | stagger between sections      | 50 ms    | —              |
/// | chip select bounce            | 120 ms   | easeOutBack    |
/// | grams number tween            | 150 ms   | easeOut        |
/// | totals count-roll             | 250 ms   | easeOutCubic   |
/// | first-load skeleton shimmer   | 800 ms   | loop           |
/// | query-change crossfade        | 150 ms   | —              |
/// | plus-button pulse             | 100 ms   | scale 0.96     |
///
/// Consumed by: the expansion reveal (`expandOpen`/`expandClose`,
/// `composer_view.dart`), the item slide+fade+pulse (`itemSlide`,
/// `plusPulse*`), the portion-chip bounce (`chipBounce`) and the totals roll
/// (`totalsRoll`). The SHEET entrance/dismiss pair runs on the framework's
/// modal-route transitions (`showModalBottomSheet`/`showDialog`), which this
/// resolver cannot reach — the documented exception, matching the table's
/// values closely enough that the reduced-motion contract holds for
/// everything the app itself animates. `stagger`, `shimmerLoop`, `crossfade`
/// and `gramsTween` are reserved for the skeleton/section choreography
/// (TODO P6c) and unused here on purpose.
///
/// EVERY duration collapses to [Duration.zero] under the system reduced-motion
/// flag — the state changes stay (things appear/disappear), only the animation
/// goes. All composer widgets resolve durations through [ComposerMotion.of] so
/// the rule lives once; the resolver is what the widget tests pin.
class ComposerMotion {
  const ComposerMotion._();

  static const sheetIn = Duration(milliseconds: 300);
  static const sheetOut = Duration(milliseconds: 250);
  static const dismissAfterSave = Duration(milliseconds: 250);
  static const itemSlide = Duration(milliseconds: 200);
  static const expandOpen = Duration(milliseconds: 250);
  static const expandClose = Duration(milliseconds: 200);
  static const contentFade = Duration(milliseconds: 150);
  static const stagger = Duration(milliseconds: 50);
  static const chipBounce = Duration(milliseconds: 120);
  static const gramsTween = Duration(milliseconds: 150);
  static const totalsRoll = Duration(milliseconds: 250);
  static const shimmerLoop = Duration(milliseconds: 800);
  static const crossfade = Duration(milliseconds: 150);
  static const plusPulse = Duration(milliseconds: 100);
  static const plusPulseScale = 0.96;

  /// Undo snackbars: 4 s per the spec (delete-undo, add-undo, draft-kept).
  static const undoSnack = Duration(seconds: 4);

  /// The reduced-motion-aware view of the table. When the platform reports
  /// "remove animations" every duration is zero — widgets still transition,
  /// they just do it instantly.
  static ComposerMotionScale of(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return ComposerMotionScale(reduced: reduced);
  }
}

/// A resolved duration bundle: [reduced] is true when the system asked for no
/// animation, and every getter then returns [Duration.zero].
class ComposerMotionScale {
  const ComposerMotionScale({required this.reduced});

  final bool reduced;

  Duration _d(Duration value) => reduced ? Duration.zero : value;

  Duration get sheetIn => _d(ComposerMotion.sheetIn);
  Duration get sheetOut => _d(ComposerMotion.sheetOut);
  Duration get dismissAfterSave => _d(ComposerMotion.dismissAfterSave);
  Duration get itemSlide => _d(ComposerMotion.itemSlide);
  Duration get expandOpen => _d(ComposerMotion.expandOpen);
  Duration get expandClose => _d(ComposerMotion.expandClose);
  Duration get contentFade => _d(ComposerMotion.contentFade);
  Duration get stagger => reduced ? Duration.zero : ComposerMotion.stagger;
  Duration get chipBounce => _d(ComposerMotion.chipBounce);
  Duration get gramsTween => _d(ComposerMotion.gramsTween);
  Duration get totalsRoll => _d(ComposerMotion.totalsRoll);
  Duration get crossfade => _d(ComposerMotion.crossfade);
  Duration get plusPulse => _d(ComposerMotion.plusPulse);

  /// Zero under reduced motion so a pulse is a plain tap with no scale.
  double get plusPulseScale => reduced ? 1.0 : ComposerMotion.plusPulseScale;
}
