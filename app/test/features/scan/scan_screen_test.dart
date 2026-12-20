import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/features/composer/composer_common.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/composer/composer_controller.dart';
import 'package:dietapp/features/composer/composer_sheet.dart';
import 'package:dietapp/features/scan/camera_handle.dart';
import 'package:dietapp/features/scan/scan_provider.dart';
import 'package:dietapp/features/scan/scan_screen.dart';
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart' show MaterialApp, Scaffold, TextButton;
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// The scanner screen's UI contract, verified WITHOUT the camera plugin:
/// every keyboard-reachable state (denied → form, hit → review, miss →
/// prefill) renders off-device, and the camera-lifecycle contract (B1/B2:
/// stop on navigation, stop on background, restart on resume) is pinned
/// against the [CameraHandle] fake — the live plugin feed itself stays a
/// device-only concern (`e2e`). Fallback states still assert the plugin
/// widget never mounts.
void main() {
  late MockFoodRepository foods;
  final miss = ApiException(
    'No product for this barcode',
    code: 'unknown_barcode',
    statusCode: 404,
    details: {'code': '4001234500008'},
  );

  setUpAll(registerFallbacks);

  setUp(() {
    foods = MockFoodRepository();
    when(() => foods.reportScanMiss(any())).thenAnswer((_) async {});
  });

  Future<void> pumpScan(
    WidgetTester tester, {
    ScanState? initial,
    bool keyboardStart = true,
    bool pick = false,
  }) => pumpScreen(
    tester,
    ScanScreen(startWithKeyboard: keyboardStart, pick: pick),
    foods: foods,
    overrides: [
      // Seed the keyboard phase (what web/denial land on) so no camera frame
      // is ever built: the plugin instance belongs to the device suites.
      scanControllerProvider.overrideWith(
        () => ScanController(
          initial:
              initial ??
              const ScanState(phase: ScanPhase.keyboard, fromKeyboard: true),
        ),
      ),
    ],
  );

  testWidgets('permission denial explains and hands over the keyboard — no '
      'camera widget is mounted', (tester) async {
    await pumpScan(
      tester,
      // Denied is reached FROM the camera path; no keyboard auto-open may
      // clobber the seeded phase.
      keyboardStart: false,
      initial: const ScanState(
        phase: ScanPhase.denied,
        error: 'Camera access is unavailable.',
      ),
    );

    expect(find.byKey(TestKeys.scanDenied), findsOneWidget);
    expect(find.text('Camera access is unavailable.'), findsOneWidget);
    expect(find.byKey(TestKeys.scanCodeField), findsOneWidget);
    expect(
      find.byKey(TestKeys.scanSettings),
      findsOneWidget,
    ); // settings shortcut
    // The fallback renders WITHOUT touching the camera platform.
    expect(find.byType(MobileScanner), findsNothing);
  });

  testWidgets('the keyboard path is the web entry: form, not camera', (
    tester,
  ) async {
    await pumpScan(tester);
    // startWithKeyboard (== what web uses) lands on the form directly.
    expect(find.byKey(TestKeys.scanCodeField), findsOneWidget);
    expect(find.byKey(TestKeys.scanNameField), findsOneWidget);
    expect(find.byKey(TestKeys.scanSubmit), findsOneWidget);
  });

  testWidgets('a typed hit navigates to the review card carrying the food', (
    tester,
  ) async {
    final product = Food.fromJson({
      'id': 7,
      'description': 'Fruit musli',
      'source': 'off',
    });
    when(() => foods.fetchByBarcode('5901234500001'))
        .thenAnswer((_) async => product);
    await pumpScan(tester);

    await enterTextAt(tester, TestKeys.scanCodeField, '5901234500001');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();

    // The stub /scan/review route echoes the food id from the passed extra.
    expect(find.text('stub:/scan/review/7'), findsOneWidget);
  });

  testWidgets('a 404 miss navigates to the prefill screen, not a dead toast, '
      'and captures the code', (tester) async {
    when(() => foods.fetchByBarcode(any())).thenThrow(miss);
    await pumpScan(tester);

    await enterTextAt(tester, TestKeys.scanCodeField, '4001234500008');
    await enterTextAt(tester, TestKeys.scanNameField, 'Oat crunch');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();

    // The stub echoes the normalized details.code from the 404 envelope (D2).
    expect(find.text('stub:/scan/manual/4001234500008'), findsOneWidget);
    verify(() => foods.reportScanMiss('4001234500008')).called(1);
  });

  testWidgets('F3: pick=true is FORWARDED into the miss payload (route map)', (
    tester,
  ) async {
    when(() => foods.fetchByBarcode(any())).thenThrow(miss);
    await pumpScan(tester, pick: true);
    await enterTextAt(tester, TestKeys.scanCodeField, '4001234500008');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();
    // The harness stub echoes the payload: the ladder below the miss screen
    // (custom-food rung) pops ComposerMissCustom back, not into review.
    expect(find.text('stub:/scan/manual/4001234500008:pick'), findsOneWidget);
  });

  testWidgets('B2: pick mode FORWARDS the child screen pop payload to the '
      'composer caller (no discard + re-arm)', (tester) async {
    when(() => foods.fetchByBarcode(any())).thenThrow(miss);
    Object? forwarded = 'nothing';
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (homeCtx, _) => Scaffold(
            body: TextButton(
              key: const Key('pusher'),
              onPressed: () async {
                forwarded = await homeCtx.push<Object?>('/scan?pick=1');
              },
              child: const Text('push'),
            ),
          ),
        ),
        GoRoute(
          path: '/scan',
          builder: (ctx, state) => ScanScreen(
            // exactly the production mapping (router.dart reads pick=1)
            pick: state.uri.queryParameters['pick'] == '1',
            startWithKeyboard: true,
          ),
        ),
        GoRoute(
          path: '/scan/manual',
          builder: (ctx, _) => Scaffold(
            body: TextButton(
              key: const Key('emit'),
              onPressed: () => Navigator.pop(
                ctx,
                const ComposerMissCustom(name: 'Weird bar'),
              ),
              child: const Text('emit'),
            ),
          ),
        ),
        GoRoute(
          path: '/scan/review',
          builder: (_, _) => const StubScreen('stub:/scan/review'),
        ),
      ],
    );
    setSurface(tester, const Size(460, 1200));
    await tester.pumpWidget(
      wrapWithProviders(MaterialApp.router(routerConfig: router), foods: foods),
    );
    await tester.pumpAndSettle();

    await tapFinder(tester, find.byKey(const Key('pusher')));
    await enterTextAt(tester, TestKeys.scanCodeField, '4001234500008');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('emit')), findsOneWidget);

    // The miss screen pops with the sentinel; the SCAN screen must forward it
    // to its own caller instead of re-arming (the old bug swallowed it).
    await tapFinder(tester, find.byKey(const Key('emit')));
    await tester.pumpAndSettle();
    expect(forwarded, isA<ComposerMissCustom>());
    expect((forwarded as ComposerMissCustom).name, 'Weird bar');
    expect(find.byKey(TestKeys.scanCodeField), findsNothing); // screen exited
  });

  testWidgets('malformed input reports inline and never hits the network', (
    tester,
  ) async {
    await pumpScan(tester);

    await enterTextAt(tester, TestKeys.scanCodeField, '12ab');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.scanInvalid), findsOneWidget);
    expect(find.textContaining('8–14 digits'), findsOneWidget);
    verifyNever(() => foods.fetchByBarcode(any()));
  });

  testWidgets('the composer scan entry opens the scan screen in PICK mode', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      const ComposerHost(
        args: ComposerOpenArgs(mode: ComposerMode.create, date: '2026-12-09'),
      ),
      foods: foods,
      meals: MockMealRepository(),
    );
    await tapFinder(tester, find.byKey(TestKeys.composerScan));
    await tester.pumpAndSettle();
    // P7a: the composer header is the ONLY scan entry in the app, and it
    // picks a food back into the open composer instead of running the
    // standalone log-a-meal journey.
    expect(find.text('stub:/scan?pick=1'), findsOneWidget);
  });

  testWidgets('a network failure keeps the form and offers retry that hits '
      'the lookup again', (tester) async {
    final product = Food.fromJson({'id': 3, 'description': 'ok'});
    var calls = 0;
    when(() => foods.fetchByBarcode(any())).thenAnswer((_) async {
      calls++;
      if (calls == 1) throw ApiException('Cannot reach the server');
      return product;
    });
    await pumpScan(tester);

    await enterTextAt(tester, TestKeys.scanCodeField, '5901234500001');
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();

    // Still on the scan screen with the failure visible (no navigation).
    expect(find.byKey(TestKeys.scanError), findsOneWidget);
    expect(find.text('stub:/scan/review/3'), findsNothing);

    // An explicit resubmit inside the dedupe window must still go through.
    await tapFinder(tester, find.byKey(TestKeys.scanSubmit));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('stub:/scan/review/3'), findsOneWidget);
  });

  group('camera lifecycle via the handle seam (B1/B2 pinned off-device)', () {
    late _FakeCameraHandle camera;
    late Food musli;
    late ApiException miss12;

    setUp(() {
      camera = _FakeCameraHandle();
      musli = Food.fromJson({
        'id': 7,
        'description': 'Fruit musli',
        'source': 'off',
      });
      miss12 = ApiException(
        'No product for this barcode',
        code: 'unknown_barcode',
        statusCode: 404,
        details: {'code': '0123456789012'},
      );
      when(() => foods.fetchByBarcode('5901234500001'))
          .thenAnswer((_) async => musli);
    });

    /// Mounts the LIVE scanner: idle phase, no keyboard seeding, fake handle.
    Future<void> pumpCamera(WidgetTester tester) => pumpScreen(
      tester,
      ScanScreen(cameraHandleFactory: () => camera),
      foods: foods,
      overrides: [
        scanControllerProvider.overrideWith(
          () => ScanController(initial: const ScanState()),
        ),
      ],
    );

    testWidgets('a hit stops the feed BEFORE review opens and restarts it '
        'after the pop', (tester) async {
      await pumpCamera(tester);
      expect(find.byKey(_FakeCameraHandle.previewKey), findsOneWidget);
      expect(find.byType(MobileScanner), findsNothing); // fake, no plugin

      camera.detect('5901234500001');
      await tester.pumpAndSettle();

      // Review is up and the feed is stopped — nothing started it again.
      expect(find.text('stub:/scan/review/7'), findsOneWidget);
      expect(camera.log, ['stop']);

      await leaveRoute(tester, 'stub:/scan/review/7');

      // Back on the scanner: re-armed for the next product.
      expect(camera.log, ['stop', 'start']);
      expect(find.byKey(_FakeCameraHandle.previewKey), findsOneWidget);
      verify(() => foods.fetchByBarcode('5901234500001')).called(1);
    });

    testWidgets('a miss stops the feed too, and the prefill carries the '
        'details.code (D2 through the camera path)', (tester) async {
      when(() => foods.fetchByBarcode('123456789012')).thenThrow(miss12);
      await pumpCamera(tester);

      camera.detect('123456789012');
      await tester.pumpAndSettle();

      // The padded code the LOOKUP answered for, not the scanned width.
      expect(find.text('stub:/scan/manual/0123456789012'), findsOneWidget);
      expect(camera.log, ['stop']);
    });

    testWidgets('no second route stacks while the first review is open', (
      tester,
    ) async {
      when(() => foods.fetchByBarcode('4001234500008')).thenAnswer(
        (_) async => Food.fromJson({'id': 8, 'description': 'Other'}),
      );
      await pumpCamera(tester);

      camera.detect('5901234500001');
      await tester.pumpAndSettle();
      expect(find.text('stub:/scan/review/7'), findsOneWidget);

      // The fake keeps handing over detections — exactly the in-flight/
      // echo case the plugin would replay behind a pushed route.
      camera.detect('5901234500001');
      camera.detect('4001234500008');
      await tester.pumpAndSettle();

      expect(find.text('stub:/scan/review/7'), findsOneWidget); // no stack
      expect(find.text('stub:/scan/review/8'), findsNothing);
      verifyNever(() => foods.fetchByBarcode('4001234500008'));
      verify(() => foods.fetchByBarcode('5901234500001')).called(1);
    });

    testWidgets('backgrounding stops the feed and resume restarts it', (
      tester,
    ) async {
      await pumpCamera(tester);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(camera.log, ['stop']); // camera (and privacy indicator) off

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(camera.log, ['stop', 'start']); // scanner is up → re-armed
    });

    testWidgets('resume during a lookup does NOT restart the feed; the pop '
        'after it does', (tester) async {
      final gate = Completer<Food>();
      when(() => foods.fetchByBarcode('5901234500001'))
          .thenAnswer((_) => gate.future);
      await pumpCamera(tester);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      camera.detect('5901234500001');
      await tester.pump();
      expect(find.byKey(TestKeys.scanDecoding), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      // Resolution still in flight: a restart here could race the hit.
      expect(camera.log, ['stop']);

      gate.complete(musli);
      await tester.pumpAndSettle();
      expect(find.text('stub:/scan/review/7'), findsOneWidget);

      await leaveRoute(tester, 'stub:/scan/review/7');
      expect(camera.log.last, 'start'); // re-armed with the route gone
    });

    testWidgets('a permission denial reported by the plugin routes to the '
        'keyboard and reports only once', (tester) async {
      await pumpCamera(tester);

      camera.fail(MobileScannerErrorCode.permissionDenied);
      await tester.pumpAndSettle();

      expect(find.byKey(TestKeys.scanDenied), findsOneWidget);
      expect(find.byKey(TestKeys.scanCodeField), findsOneWidget);

      // A second error must not clobber or re-arm the one-shot report.
      camera.fail(MobileScannerErrorCode.genericError);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Camera access is unavailable'),
        findsOneWidget,
      );
    });

    testWidgets('B3: an error callback that lands after the screen is gone '
        'does nothing (post-frame guard)', (tester) async {
      await pumpCamera(tester);
      // Unmount the whole screen, then let a queued plugin error arrive.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(camera.log, contains('dispose'));

      camera.fail(MobileScannerErrorCode.permissionDenied);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}

/// Leaves a pushed stub screen the way the app does: the router pops it, the
/// scan screen's post-pop continuation (re-arm) lands right after.
Future<void> leaveRoute(WidgetTester tester, String stubText) async {
  tester.element(find.text(stubText)).pop();
  await tester.pumpAndSettle();
  await tester.pump(); // flush the awaited push continuation (restart)
}

/// The [CameraHandle] fake: records start/stop/torch/dispose and keeps the
/// callbacks the screen passed to `buildPreview`, so a test can deliver
/// detections and plugin errors at exact moments — no camera plugin, no
/// device, no timing games.
class _FakeCameraHandle implements CameraHandle {
  static const previewKey = Key('fake_camera_preview');

  final log = <String>[];
  final _state = ValueNotifier(const MobileScannerState.uninitialized());
  void Function(BarcodeCapture)? _onDetect;
  void Function(MobileScannerException)? _onError;

  @override
  ValueListenable<MobileScannerState> get cameraState => _state;

  @override
  Widget buildPreview({
    required void Function(BarcodeCapture capture) onDetect,
    required void Function(MobileScannerException error) onError,
  }) {
    _onDetect = onDetect;
    _onError = onError;
    return const ColoredBox(key: previewKey, color: Color(0xFF101010));
  }

  @override
  Future<void> start() async => log.add('start');

  @override
  Future<void> stop() async => log.add('stop');

  @override
  Future<void> toggleTorch() async => log.add('torch');

  @override
  Future<void> dispose() async => log.add('dispose');

  void detect(String raw) =>
      _onDetect?.call(BarcodeCapture(barcodes: [Barcode(rawValue: raw)]));

  void fail(MobileScannerErrorCode code) =>
      _onError?.call(MobileScannerException(errorCode: code));
}
