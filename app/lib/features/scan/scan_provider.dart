import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/utils/barcode.dart';
import '../../data/repositories/food_repository.dart';
import '../../domain/models/food.dart';
import '../../domain/models/food_meta.dart';

/// Every state the scan journey can be in (the journey design is the spec):
///
/// * `idle`      — camera view live (mobile_scanner renders initializing/
///                 scanning itself; on web no camera is mounted at all and
///                 the screen starts in `keyboard`);
/// * `denied`    — camera permission refused → keyboard path + explanation;
/// * `keyboard`  — barcode-by-keyboard entry (web's only path, Android's
///                 equal fallback, always reachable from the scanner UI);
/// * `decoding`  — one in-flight `/foods/barcode/{code}` request;
/// * `hit`       — enriched product → the screen routes to the review card;
/// * `miss`      — 404 `unknown_barcode` → scan-miss fired, the screen routes
///                 to the manual-prefill screen (NEVER a dead toast);
/// * `invalid`   — input is not a code (client-side `off_rules` mirror) —
///                 fix the input, no retry;
/// * `error`     — network failure / timeout / 5xx — retry stays in scan.
enum ScanPhase { idle, denied, keyboard, decoding, hit, miss, invalid, error }

/// What the UI should show, plus the payload the next screen needs.
class ScanState {
  const ScanState({
    this.phase = ScanPhase.idle,
    this.code,
    this.food,
    this.error,
    this.typedName,
    this.fromKeyboard = false,
  });

  final ScanPhase phase;

  /// The code being (or last) resolved — normalized; per D2 the miss screen
  /// shows exactly what was scanned.
  final String? code;

  /// Set when [phase] is [ScanPhase.hit]: the enriched product to review.
  final Food? food;

  /// Server/human message for [ScanPhase.error], [ScanPhase.invalid] and
  /// [ScanPhase.denied].
  final String? error;

  /// A product name the user typed alongside a keyboard-entered code; seeds
  /// the miss→prefill screen's meal name (empty otherwise — never invented).
  final String? typedName;

  /// True while the CURRENT resolution came from the keyboard form: the
  /// screen keeps the form visible through `decoding`/`error`/`invalid`
  /// instead of the camera body (web never shows a camera at all — D1/N5).
  final bool fromKeyboard;

  /// Same code again inside this window is ignored: camera detectors fire
  /// many times a second on a steady frame, so repeats are expected.
  static const dedupeWindow = Duration(seconds: 2);
}

/// Owns the resolution ladder for scanned/typed codes (docs/STACK.md §4).
///
/// Riverpod 3: a `Notifier`, constructor-injected [now] so the dedupe window
/// is testable without wall-clock waits (same seed pattern as
/// `SettingsNotifier`). The screen renders state and calls
/// [scan]/[retry]/[openKeyboard]; navigation on `hit`/`miss` happens in the
/// screen — a provider never routes.
///
/// Invariants:
/// * one in-flight request at a time — later detections are dropped, never
///   queued (a queue would replay stale codes after a slow answer);
/// * the same code within [ScanState.dedupeWindow] is ignored;
/// * a 404 `unknown_barcode` fires `POST /foods/scan-miss` (fire-and-forget,
///   a 429 stays silent) and reports [ScanPhase.miss];
/// * timeouts/transport errors/5xx report [ScanPhase.error] so the screen
///   can retry while staying inside the scanner.
class ScanController extends Notifier<ScanState> {
  // P5 lint round: the optional seed state is an INITIALIZING FORMAL now
  // (`prefer_initializing_formals` — CI treats infos as fatal). Public like
  // the constructor parameter it mirrors; tests seed it.
  ScanController({DateTime Function()? now, this.initial = const ScanState()})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// The state `build()` starts from (default: the empty scan state).
  final ScanState initial;

  String? _lastCode;
  DateTime? _lastAt;
  bool _inFlight = false;

  /// Bumped on dispose so an answer that arrives after the screen (and with
  /// it the autoDispose notifier) is gone cannot write to a dead state.
  int _generation = 0;

  @override
  ScanState build() {
    ref.onDispose(() => _generation++);
    return initial;
  }

  /// Kick off a resolution. [fromKeyboard] marks where the code came from,
  /// so the keyboard form stays visible (with a spinner) through
  /// decoding/error instead of swapping back to the camera. Returns the
  /// resulting state so a caller (test or screen) can branch without racing
  /// the provider stream.
  Future<ScanState> scan(
    String rawCode, {
    String? typedName,
    bool fromKeyboard = false,
  }) async {
    final keyboard =
        fromKeyboard ||
        state.fromKeyboard ||
        state.phase == ScanPhase.keyboard ||
        state.phase == ScanPhase.denied;
    final code = normalizeBarcode(rawCode);
    if (code == null) {
      state = ScanState(
        phase: ScanPhase.invalid,
        code: rawCode.trim(),
        error: 'That is not a product code — barcodes are 8–14 digits.',
        typedName: typedName,
        fromKeyboard: keyboard,
      );
      return state;
    }
    final now = _now();
    // The dedupe window exists for CAMERA detector echoes; a deliberate
    // keyboard resubmit (e.g. after a failed lookup) is an explicit action
    // and must go through — single-flight still applies.
    final repeat =
        _inFlight ||
        (!fromKeyboard &&
            code == _lastCode &&
            _lastAt != null &&
            now.difference(_lastAt!) < ScanState.dedupeWindow);
    if (repeat) return state;

    final generation = _generation;
    _inFlight = true;
    _lastCode = code;
    _lastAt = now;
    state = ScanState(
      phase: ScanPhase.decoding,
      code: code,
      typedName: typedName,
      fromKeyboard: keyboard,
    );
    ScanState next;
    try {
      final food = await ref.read(foodRepositoryProvider).fetchByBarcode(code);
      next = ScanState(
        phase: ScanPhase.hit,
        code: code,
        food: food,
        fromKeyboard: keyboard,
      );
    } on ApiException catch (e) {
      if (e.code == 'unknown_barcode' || e.statusCode == 404) {
        // Fire-and-forget capture; the prefill screen lands the meal whether
        // or not this POST ever made it (STACK §4, D2).
        _reportMissQuietly(code);
        next = ScanState(
          phase: ScanPhase.miss,
          code: _detailsCode(e, code),
          error: e.message,
          typedName: typedName,
          fromKeyboard: keyboard,
        );
      } else {
        next = ScanState(
          phase: ScanPhase.error,
          code: code,
          error: e.message,
          typedName: typedName,
          fromKeyboard: keyboard,
        );
      }
    } on Object catch (_) {
      // N5: this string lands in the user-facing banner, so it is human
      // copy — the raw exception is technical text (and would leak types
      // like `SocketException: ...` into the UI). The screen still offers
      // retry, which is all the user can act on here.
      next = ScanState(
        phase: ScanPhase.error,
        code: code,
        error:
            'Something unexpected went wrong during the lookup. '
            'Retry, or type the digits under the bars instead.',
        typedName: typedName,
        fromKeyboard: keyboard,
      );
    }
    _inFlight = false;
    // A disposed controller keeps nobody waiting; nobody wants the answer.
    if (generation == _generation) state = next;
    return next;
  }

  /// Re-run the last code after a failure — the scanner stays open. Clears
  /// the dedupe marker: a deliberate retry is not a detector echo.
  Future<ScanState> retry() async {
    final code = state.code;
    if (code == null || _inFlight) return state;
    final keyboard = state.fromKeyboard;
    _lastCode = null;
    return scan(code, typedName: state.typedName, fromKeyboard: keyboard);
  }

  /// Camera permission refused: explain and hand the user the keyboard path
  /// (the invariant — every journey ends in a logged meal — never allows a
  /// dead end here).
  void permissionDenied() => cameraUnavailable(
    'Camera access is unavailable. Type the digits under the bars instead — '
    'it works exactly the same.',
  );

  /// Any other camera failure (no camera, plugin error): same keyboard
  /// fallback, different explanation.
  void cameraUnavailable(String message) => state = ScanState(
    phase: ScanPhase.denied,
    code: state.code,
    error: message,
    typedName: state.typedName,
  );

  /// Fresh camera view: clears a resolved/failed state so the next detection
  /// starts clean. The 2-second dedupe window deliberately SURVIVES — camera
  /// detectors fire the same code many times per second; that is what this
  /// window exists for.
  void resumeScanning() => state = const ScanState();

  /// The always-available "enter code" affordance on the scanner UI, and the
  /// only entry on web.
  void openKeyboard() => state = ScanState(
    phase: ScanPhase.keyboard,
    error: state.phase == ScanPhase.denied ? state.error : null,
    typedName: state.typedName,
    fromKeyboard: true,
  );

  /// Back to the camera (Android). On web the screen pops instead — the
  /// caller decides; this just clears the machine.
  void closeKeyboard() => state = const ScanState();

  /// The normalized code echoed in the 404 envelope (`details.code`) when the
  /// server sent one — the probe width can differ from the stored width, and
  /// D2 says the prefill shows what the lookup actually answered for.
  static String _detailsCode(ApiException e, String fallback) =>
      e.details['code']?.toString() ?? fallback;

  /// N2 capture; every failure — incl. the 429 budget — is ignored silently
  /// (a refused capture must never look like a failed scan to the user). The
  /// try/catch covers even a synchronous throw from the repository edge.
  void _reportMissQuietly(String code) {
    try {
      ref
          .read(foodRepositoryProvider)
          .reportScanMiss(code)
          .catchError((Object _) {});
    } on Object {
      // Deliberately swallowed: capture is a bonus, the meal is the contract.
    }
  }
}

final scanControllerProvider =
    NotifierProvider.autoDispose<ScanController, ScanState>(ScanController.new);

/// The repo-wide product-data vintage (P3): drives the Recipes-tab
/// recalculated-totals hint and the Settings → About attribution line.
/// All-null answers (no import yet) render nothing anywhere.
final foodMetaProvider = FutureProvider.autoDispose<FoodMeta>(
  (ref) => ref.watch(foodRepositoryProvider).fetchMeta(),
);
