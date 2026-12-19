import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/utils/barcode.dart';
import 'package:dietapp/data/repositories/food_repository.dart';
import 'package:dietapp/domain/models/food.dart';
import 'package:dietapp/features/scan/scan_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// The scanner state machine, tested at the provider boundary (the repository
/// is the mocked HTTP edge, exactly like every other suite here): the camera
/// widget itself needs a device and lives in the `e2e` suites.
void main() {
  late MockFoodRepository foods;

  /// A settable fake clock: the 2-second dedupe window must be verified
  /// without wall-clock waits (CONTRIBUTING §3: deterministic tests).
  late DateTime moment;

  /// Records scan-miss POSTs and can fail them (429) to prove the journey
  /// never blocks on capture.
  final missCalls = <String>[];

  setUpAll(() {
    registerFallbackValue('');
    registerFallbacks();
  });

  late ApiException unknownBarcode;
  late ApiException invalidBarcode;

  setUp(() {
    moment = DateTime(2026, 12, 17, 9);
    foods = MockFoodRepository();
    missCalls.clear();
    unknownBarcode = ApiException(
      'No product for this barcode',
      code: 'unknown_barcode',
      statusCode: 404,
      details: {'code': '4001234500008'},
    );
    invalidBarcode = ApiException(
      'Barcode must be 8–14 digits',
      code: 'invalid_barcode',
      statusCode: 400,
      details: {'code': 'abc'},
    );
    when(() => foods.reportScanMiss(any())).thenAnswer((invocation) async {
      missCalls.add(invocation.positionalArguments.first as String);
    });
  });

  ProviderContainer container() {
    final container = ProviderContainer(
      overrides: [
        foodRepositoryProvider.overrideWithValue(foods),
        scanControllerProvider.overrideWith(
          () => ScanController(now: () => moment),
        ),
      ],
    );
    // Keep the autoDispose notifier alive for the whole test: an unread
    // autoDispose provider is recreated (idle) on every read otherwise.
    final subscription = container.listen(scanControllerProvider, (_, _) {});
    addTearDown(subscription.close);
    addTearDown(container.dispose);
    return container;
  }

  ScanController controller(ProviderContainer c) =>
      c.read(scanControllerProvider.notifier);

  ScanState state(ProviderContainer c) => c.read(scanControllerProvider);

  group('normalizeBarcode (client mirror of off_rules)', () {
    test('accepts real widths and trims scanner whitespace', () {
      expect(normalizeBarcode(' 5901234500001\n'), '5901234500001');
      expect(normalizeBarcode('18562712'), '18562712'); // EAN-8
      expect(normalizeBarcode('12345678901234'), '12345678901234'); // 14
    });

    test('rejects junk the server would 400/422 anyway', () {
      expect(normalizeBarcode(''), isNull);
      expect(normalizeBarcode('1234567'), isNull); // 7 digits
      expect(normalizeBarcode('123456789012345'), isNull); // 15
      expect(normalizeBarcode('https://x.example/'), isNull);
      expect(normalizeBarcode('０１２３４５６７'), isNull); // fullwidth
      expect(normalizeBarcode('00000000'), isNull); // all-zero N9
      expect(normalizeBarcode('000000000063'), isNull); // <8 significant
      expect(normalizeBarcode('0000012345'), isNull); // 10 chars, 5 significant
      expect(normalizeBarcode('0012345678'), '0012345678'); // 8 significant
      expect(normalizeBarcode('00012345678'), '00012345678'); // 8 significant
    });
  });

  group('resolution ladder', () {
    test('barcode hit lands the review state with the enriched food', () async {
      final product = Food.fromJson({
        'id': 7,
        'description': 'Fruit musli',
        'source': 'off',
        'source_id': '5901234500001',
      });
      when(() => foods.fetchByBarcode('5901234500001'))
          .thenAnswer((_) async => product);
      final c = container();

      final next = await controller(c).scan('5901234500001');

      expect(next.phase, ScanPhase.hit);
      expect(next.food, same(product));
      expect(state(c).food?.description, 'Fruit musli');
      verifyNever(() => foods.reportScanMiss(any()));
    });

    test('404 unknown_barcode goes to the miss path and fires scan-miss '
        'with the server-normalized code', () async {
      when(() => foods.fetchByBarcode('4001234500008'))
          .thenThrow(unknownBarcode);
      final c = container();

      final next = await controller(c).scan('4001234500008');

      expect(next.phase, ScanPhase.miss);
      // D2: the details.code echo (what the lookup answered for) is carried.
      expect(next.code, '4001234500008');
      await Future<void>.delayed(Duration.zero); // let the fire-and-forget run
      expect(missCalls, ['4001234500008']);
      verify(() => foods.reportScanMiss('4001234500008')).called(1);
    });

    test(
      'a 429 (or any failure) on the miss POST never changes the journey',
      () async {
        when(() => foods.reportScanMiss(any())).thenAnswer(
          (_) => Future<void>.error(
            ApiException(
              'Too many requests',
              code: 'rate_limited',
              statusCode: 429,
            ),
          ),
        );
        when(() => foods.fetchByBarcode(any())).thenThrow(unknownBarcode);
        final c = container();

        final missed = await controller(c).scan('4001234500008');
        expect(missed.phase, ScanPhase.miss); // still lands the prefill
        await Future<void>.delayed(Duration.zero);
        // The rejected POST is silent: miss stands, no error state anywhere.
        expect(state(c).phase, ScanPhase.miss);
      },
    );

    test('a server 400 invalid_barcode is an error, never a miss', () async {
      when(() => foods.fetchByBarcode(any())).thenThrow(invalidBarcode);
      final c = container();

      final next = await controller(c).scan('5901234500001');
      expect(next.phase, ScanPhase.error);
      expect(state(c).phase, isNot(ScanPhase.miss));
    });

    test('a 404 whose details.code differs from the scanned input shows '
        'the server-normalized code (D2, padded-vs-exact width)', () async {
      // A UPC-A scanned as 12 digits can be answered by the 0-padded GTIN-13
      // row: the prefill must carry what the lookup actually answered for,
      // not what the phone fed it.
      final padded = ApiException(
        'No product for this barcode',
        code: 'unknown_barcode',
        statusCode: 404,
        details: {'code': '0123456789012'},
      );
      when(() => foods.fetchByBarcode('123456789012')).thenThrow(padded);
      final c = container();

      final next = await controller(c).scan('123456789012');

      expect(next.phase, ScanPhase.miss);
      expect(next.code, '0123456789012'); // NOT the scanned '123456789012'
      // The capture POST still reports the code the user actually scanned.
      verify(() => foods.reportScanMiss('123456789012')).called(1);
    });

    test(
      'transport errors land the retryable error state (stay in scanner)',
      () async {
        when(() => foods.fetchByBarcode(any())).thenThrow(
          ApiException('Server timed out — is it running and reachable?'),
        );
        final c = container();

        final next = await controller(c).scan('5901234500001');
        expect(next.phase, ScanPhase.error);
        expect(next.code, '5901234500001');
        expect(next.error, contains('timed out'));
      },
    );

    test('N5: a non-ApiException failure shows a human banner, never raw '
        'error text', () async {
      when(() => foods.fetchByBarcode(any()))
          .thenThrow(StateError('unmasked internal detail 0x7f'));
      final c = container();

      final next = await controller(c).scan('5901234500001');

      expect(next.phase, ScanPhase.error);
      expect(next.error, contains('unexpected'));
      expect(next.error, isNot(contains('StateError')));
      expect(next.error, isNot(contains('0x7f')));
    });

    test('a 5xx lands the retryable error state', () async {
      when(
        () => foods.fetchByBarcode(any()),
      ).thenThrow(ApiException('Server error', code: '500', statusCode: 500));
      final c = container();

      final next = await controller(c).scan('5901234500001');
      expect(next.phase, ScanPhase.error);
    });

    test(
      'retry re-runs the failed code even inside the dedupe window',
      () async {
        final product = Food.fromJson({'id': 1, 'description': 'ok'});
        var attempts = 0;
        when(() => foods.fetchByBarcode('5901234500001')).thenAnswer((_) async {
          attempts++;
          if (attempts == 1) throw ApiException('boom');
          return product;
        });
        final c = container();

        final first = await controller(c).scan('5901234500001');
        expect(first.phase, ScanPhase.error);
        final second = await controller(c).retry();
        expect(second.phase, ScanPhase.hit);
        expect(attempts, 2);
      },
    );

    test('malformed keyboard input never reaches the network', () async {
      final c = container();

      final next = await controller(c).scan('12');
      expect(next.phase, ScanPhase.invalid);
      verifyNever(() => foods.fetchByBarcode(any()));
    });
  });

  group('dedupe window + single flight', () {
    test('the same code twice within 2 seconds fetches once', () async {
      final product = Food.fromJson({'id': 1, 'description': 'ok'});
      when(() => foods.fetchByBarcode('5901234500001'))
          .thenAnswer((_) async => product);
      final c = container();

      await controller(c).scan('5901234500001');
      moment = moment.add(const Duration(milliseconds: 1200));
      await controller(c).scan('5901234500001');

      verify(() => foods.fetchByBarcode('5901234500001')).called(1);
    });

    test('the same code after the window resolves again', () async {
      final product = Food.fromJson({'id': 1, 'description': 'ok'});
      when(() => foods.fetchByBarcode('5901234500001'))
          .thenAnswer((_) async => product);
      final c = container();

      await controller(c).scan('5901234500001');
      moment = moment.add(const Duration(seconds: 3));
      await controller(c).scan('5901234500001');

      verify(() => foods.fetchByBarcode('5901234500001')).called(2);
    });

    test('a different code is never swallowed by the window', () async {
      final product = Food.fromJson({'id': 1, 'description': 'ok'});
      when(() => foods.fetchByBarcode(any())).thenAnswer((_) async => product);
      final c = container();

      await controller(c).scan('5901234500001');
      await controller(c).scan('4001234500008');

      verify(() => foods.fetchByBarcode('5901234500001')).called(1);
      verify(() => foods.fetchByBarcode('4001234500008')).called(1);
    });

    test(
      'a DIFFERENT code arriving mid-flight is dropped, not queued',
      () async {
        // The dedupe window cannot explain this drop (different code, and the
        // window is deliberately aged out below): ONLY the _inFlight guard
        // does it. Deleting that guard fails this test — that is the point of
        // isolating single-flight from the window (close-out item 5).
        final gate = Completer<Food>();
        final first = Food.fromJson({'id': 1, 'description': 'first'});
        when(() => foods.fetchByBarcode('5901234500001'))
            .thenAnswer((_) => gate.future);
        final c = container();

        unawaited(controller(c).scan('5901234500001'));
        await Future<void>.delayed(Duration.zero);
        expect(state(c).phase, ScanPhase.decoding);

        // A new product on the same steady frame, far outside any window:
        moment = moment.add(const Duration(minutes: 5));
        final dropped = await controller(c).scan('4001234500008');
        expect(dropped.phase, ScanPhase.decoding); // state untouched...
        expect(dropped.code, '5901234500001'); // ...still answering the first
        verifyNever(() => foods.fetchByBarcode('4001234500008'));
        expect(state(c).phase, ScanPhase.decoding);

        // The in-flight lookup finishes normally — nothing was queued either.
        gate.complete(first);
        await Future<void>.delayed(Duration.zero);
        expect(state(c).phase, ScanPhase.hit);
        expect(state(c).food?.id, 1);

        // With the flight over, the next detection resolves for real.
        final product2 = Food.fromJson({'id': 2, 'description': 'second'});
        when(() => foods.fetchByBarcode('4001234500008'))
            .thenAnswer((_) async => product2);
        final second = await controller(c).scan('4001234500008');
        expect(second.phase, ScanPhase.hit);
        expect(second.food?.id, 2);
        verify(() => foods.fetchByBarcode('4001234500008')).called(1);
      },
    );

    test(
      'the same code mid-flight is dropped even inside the window',
      () async {
        // Belt pin for the camera-burst case: same code twice while in flight
        // must not double the fetch either.
        final gate = Completer<Food>();
        final product = Food.fromJson({'id': 1, 'description': 'ok'});
        when(() => foods.fetchByBarcode(any())).thenAnswer((_) => gate.future);
        final c = container();

        unawaited(controller(c).scan('5901234500001'));
        await Future<void>.delayed(Duration.zero);
        expect(state(c).phase, ScanPhase.decoding);

        await controller(c).scan('5901234500001');
        gate.complete(product);
        await Future<void>.delayed(Duration.zero);

        verify(() => foods.fetchByBarcode('5901234500001')).called(1);
        expect(state(c).phase, ScanPhase.hit);
      },
    );
  });

  group('permission + keyboard paths', () {
    test('permission denial switches to the keyboard state with an '
        'explanation', () {
      final c = container();
      controller(c).permissionDenied();

      final next = state(c);
      expect(next.phase, ScanPhase.denied);
      expect(next.error, isNotEmpty); // explains WHY (journey design)
      expect(next.fromKeyboard, isFalse); // the screen decides the fallback
    });

    test('openKeyboard keeps the denial explanation', () {
      final c = container();
      controller(c).permissionDenied();
      final message = state(c).error;
      controller(c).openKeyboard();

      expect(state(c).phase, ScanPhase.keyboard);
      expect(state(c).fromKeyboard, isTrue);
      expect(state(c).error, message);
    });

    test(
      'keyboard submissions keep the form visible through decoding',
      () async {
        final gate = Completer<Food>();
        when(() => foods.fetchByBarcode(any())).thenAnswer((_) => gate.future);
        final c = container();
        controller(c).openKeyboard();

        unawaited(
          controller(c)
              .scan('5901234500001', typedName: 'Musli', fromKeyboard: true),
        );
        await Future<void>.delayed(Duration.zero);
        expect(state(c).phase, ScanPhase.decoding);
        expect(state(c).fromKeyboard, isTrue);
        expect(state(c).typedName, 'Musli'); // seeds the miss screen later
        gate.complete(Food.fromJson({'id': 1, 'description': 'ok'}));
      },
    );

    test(
      'resumeScanning clears a resolved state for the next detection',
      () async {
        final product = Food.fromJson({'id': 1, 'description': 'ok'});
        when(() => foods.fetchByBarcode(any()))
            .thenAnswer((_) async => product);
        final c = container();

        await controller(c).scan('5901234500001');
        expect(state(c).phase, ScanPhase.hit);
        controller(c).resumeScanning();
        expect(state(c).phase, ScanPhase.idle);
        expect(state(c).food, isNull);
      },
    );
  });
}
