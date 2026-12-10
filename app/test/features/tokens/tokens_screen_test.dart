import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/personal_access_token.dart';
import 'package:dietapp/features/tokens/tokens_provider.dart';
import 'package:dietapp/features/tokens/tokens_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/tokens_fakes.dart';

/// The one-time token the create tests mint. Long and unique enough that a
/// leaked copy shows up in any storage/log snapshot.
const _mintedToken = 'pat_1234567890abcdefSECRET';
const _sessionToken = 'jwt-token';

void main() {
  late MemoryAuthStorage storage;

  setUp(() {
    storage = MemoryAuthStorage(
      baseUrl: 'http://test.local',
      token: _sessionToken,
    );
  });

  Future<void> pumpTokens(
    WidgetTester tester,
    FakeTokensRepository repository, {
    AuthState? authState,
    bool settle = true,
  }) => pumpScreen(
    tester,
    const TokensScreen(),
    tokens: repository,
    authState:
        authState ??
        const AuthState(
          baseUrl: 'http://test.local',
          token: _sessionToken,
          username: 'admin',
          role: 'admin',
        ),
    authStorage: storage,
    settle: settle,
  );

  Future<void> openCreateDialog(
    WidgetTester tester,
    FakeTokensRepository repository,
  ) async {
    await tapFinder(tester, find.byKey(TestKeys.tokensAdd));
    expect(find.text('New API token'), findsOneWidget);
  }

  Future<void> fillCreate(
    WidgetTester tester, {
    String name = 'ci',
    String password = 'hunter2',
  }) async {
    await enterTextAt(tester, TestKeys.tokensCreateName, name);
    await enterTextAt(tester, TestKeys.tokensCreatePassword, password);
    await tapFinder(tester, find.byKey(TestKeys.tokensCreateSubmit));
  }

  group('list', () {
    testWidgets('renders active + revoked rows with chips, prefix and dates', (
      tester,
    ) async {
      final repository = FakeTokensRepository(
        tokens: [
          tokenFixture(
            id: 1,
            name: 'deploy',
            tokenPrefix: 'pat_9f3a1b2c',
            createdAt: '2026-12-10T09:00:00',
            lastUsedAt: null,
            active: true,
          ),
          tokenFixture(
            id: 2,
            name: 'old laptop',
            tokenPrefix: 'pat_old12345',
            createdAt: '2026-12-01T09:00:00',
            lastUsedAt: '2026-12-02T09:30:00',
            revokedAt: '2026-12-03T09:00:00',
            active: false,
          ),
        ],
      );
      await pumpTokens(tester, repository);

      expect(find.byKey(TestKeys.tokenCard(1)), findsOneWidget);
      expect(find.byKey(TestKeys.tokenCard(2)), findsOneWidget);
      expect(find.text('deploy'), findsOneWidget);
      expect(find.text('old laptop'), findsOneWidget);
      // Status chips.
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Revoked'), findsOneWidget);
      // Prefix + "Last used never" for the null timestamp.
      expect(find.text('pat_9f3a1b2c…'), findsOneWidget);
      expect(find.textContaining('Last used never'), findsOneWidget);
      expect(find.textContaining('Last used 2026-12-02 09:30'), findsOneWidget);
      // No token hash or plaintext token leaks into the list.
      expect(find.textContaining('token_hash'), findsNothing);
      expect(find.textContaining('pat_1234567890abcdefSECRET'), findsNothing);
    });

    testWidgets('per-row Revoke is offered only for active tokens', (
      tester,
    ) async {
      final repository = FakeTokensRepository(
        tokens: [
          tokenFixture(id: 1, name: 'active', active: true),
          tokenFixture(id: 2, name: 'gone', active: false, revokedAt: 'x'),
        ],
      );
      await pumpTokens(tester, repository);

      expect(find.byKey(TestKeys.tokenRevoke(1)), findsOneWidget);
      expect(find.byKey(TestKeys.tokenRevoke(2)), findsNothing);
    });

    testWidgets('Revoke confirms, then calls the action and toasts', (
      tester,
    ) async {
      final repository = FakeTokensRepository(
        tokens: [tokenFixture(id: 1, name: 'deploy')],
      );
      await pumpTokens(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokenRevoke(1)));
      expect(find.text('Revoke token?'), findsOneWidget);
      // Confirming is required.
      expect(repository.revokeCalls, isEmpty);

      await tapFinder(tester, find.byKey(TestKeys.tokensRevokeConfirm));
      expect(repository.revokeCalls, [1]);
      expect(find.text('Token revoked'), findsOneWidget);
    });

    testWidgets('cancelling a revoke does not call the action', (tester) async {
      final repository = FakeTokensRepository(
        tokens: [tokenFixture(id: 1, name: 'deploy')],
      );
      await pumpTokens(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokenRevoke(1)));
      await tapFinder(tester, find.text('Cancel'));

      expect(repository.revokeCalls, isEmpty);
    });

    testWidgets('Revoke-all confirms, then reports the count', (tester) async {
      final repository = FakeTokensRepository(
        tokens: [tokenFixture(id: 1, name: 'deploy')],
      )..revokeAllResult = 2;
      await pumpTokens(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokensRevokeAll));
      expect(find.text('Revoke all tokens?'), findsOneWidget);
      expect(repository.revokeAllCalls, 0);

      await tapFinder(tester, find.byKey(TestKeys.tokensRevokeAllConfirm));
      expect(repository.revokeAllCalls, 1);
      expect(find.text('Revoked 2 tokens'), findsOneWidget);
    });

    testWidgets('Revoke-all with nothing active says so', (tester) async {
      final repository = FakeTokensRepository(
        tokens: [tokenFixture(id: 1, name: 'deploy')],
      )..revokeAllResult = 0;
      await pumpTokens(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokensRevokeAll));
      await tapFinder(tester, find.byKey(TestKeys.tokensRevokeAllConfirm));

      expect(find.text('No active tokens to revoke'), findsOneWidget);
    });

    testWidgets('the pager appears only when total > 50', (tester) async {
      final atLimit = FakeTokensRepository(tokens: [tokenFixture()], total: 50);
      await pumpTokens(tester, atLimit);
      expect(find.byKey(TestKeys.tokensPageNext), findsNothing);

      final overLimit = FakeTokensRepository(
        tokens: [tokenFixture()],
        total: 51,
      );
      await pumpTokens(tester, overLimit);
      expect(find.byKey(TestKeys.tokensPageNext), findsOneWidget);
      expect(find.text('Page 1 · 51 total'), findsOneWidget);
    });

    testWidgets('Next moves to page 2 and requests it', (tester) async {
      final repository = FakeTokensRepository(
        tokens: [for (var i = 1; i <= 60; i++) tokenFixture(id: i)],
      );
      await pumpTokens(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokensPageNext));

      expect(repository.lastPage, 2);
      expect(find.text('Page 2 · 60 total'), findsOneWidget);
    });

    testWidgets('a later page keeps the pager visible even when it is empty', (
      tester,
    ) async {
      // 20 rows is below one page, but the page number can still be left over
      // (e.g. after a shrink); page > 1 must keep a way back visible.
      final repository = FakeTokensRepository(
        tokens: [tokenFixture(id: 1)],
        total: 20,
      );
      await pumpTokens(tester, repository);
      expect(find.byKey(TestKeys.tokensPageNext), findsNothing);

      ProviderScope.containerOf(tester.element(find.byType(TokensScreen)))
          .read(tokensPageProvider.notifier)
          .setPage(3);
      await tester.pumpAndSettle();

      expect(repository.lastPage, 3);
      expect(find.byKey(TestKeys.tokensEmpty), findsOneWidget);
      expect(find.byKey(TestKeys.tokensPagePrev), findsOneWidget);
      expect(find.byKey(TestKeys.tokensPageNext), findsOneWidget);
      expect(find.text('Page 3 · 20 total'), findsOneWidget);
    });
  });

  group('create / show-once', () {
    testWidgets('blocks submission until both name and password are present', (
      tester,
    ) async {
      final repository = FakeTokensRepository(createResult: _created());
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);

      await tapFinder(tester, find.byKey(TestKeys.tokensCreateSubmit));
      expect(repository.createCalls, isEmpty);
      expect(find.text('Enter a name for the token'), findsOneWidget);

      await enterTextAt(tester, TestKeys.tokensCreateName, 'ci');
      await tapFinder(tester, find.byKey(TestKeys.tokensCreateSubmit));
      expect(repository.createCalls, isEmpty);
      expect(find.text('Enter your current password'), findsOneWidget);
    });

    testWidgets(
      'shows the token once, copies it, and loses it on dismiss without '
      'persisting it',
      (tester) async {
        // Capture anything the app logs during this test. Restored in `finally`
        // because the test binding verifies foundation debug vars are unset
        // before tearDowns run.
        final logs = <String>[];
        final originalDebugPrint = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) logs.add(message);
        };
        try {
          // Capture platform method-channel traffic (Clipboard.setData).
          final platformCalls = <MethodCall>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              platformCalls.add(call);
              return null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );

          final repository = FakeTokensRepository(
            tokens: [tokenFixture(id: 1, name: 'deploy')],
            createResult: _created(),
          );
          await pumpTokens(tester, repository);

          // Snapshot the device store after startup settles, so we can prove
          // the create path adds nothing.
          final prefs = await SharedPreferences.getInstance();
          final before = {
            for (final key in prefs.getKeys()) key: prefs.get(key),
          };

          await openCreateDialog(tester, repository);
          await fillCreate(tester, name: 'ci', password: 'hunter2');

          // The show-once panel carries the FULL plaintext token.
          expect(find.byKey(TestKeys.tokensShowOnce), findsOneWidget);
          final shown = tester.widget<SelectableText>(
            find.byKey(TestKeys.tokensShowOnceToken),
          );
          expect(shown.data, _mintedToken);
          expect(find.textContaining('you won’t see it again'), findsOneWidget);
          expect(repository.createCalls.single.name, 'ci');
          expect(repository.createCalls.single.password, 'hunter2');

          // Copy pushes exactly the token into the clipboard.
          await tapFinder(tester, find.byKey(TestKeys.tokensCopy));
          final copy = platformCalls.where(
            (c) => c.method == 'Clipboard.setData',
          );
          expect(copy, isNotEmpty);
          expect((copy.last.arguments as Map)['text'], _mintedToken);
          expect(find.text('Copied'), findsOneWidget);

          // Dismissing loses the plaintext: it is gone from the UI.
          await tapFinder(tester, find.text('Done'));
          expect(find.byKey(TestKeys.tokensShowOnce), findsNothing);
          expect(find.text(_mintedToken), findsNothing);

          // It was never persisted to shared_preferences...
          final after = {
            for (final key in prefs.getKeys()) key: prefs.get(key),
          };
          expect(after, before);
          for (final value in after.values) {
            expect(value.toString(), isNot(contains(_mintedToken)));
          }

          // ...and never logged.
          expect(logs.any((line) => line.contains(_mintedToken)), isFalse);
        } finally {
          debugPrint = originalDebugPrint;
        }
      },
    );

    testWidgets('a create failure keeps the dialog open inline', (
      tester,
    ) async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Current password is incorrect',
          code: 'bad_current_password',
          statusCode: 403,
        );
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);
      await fillCreate(tester, password: 'wrong');

      expect(find.text('New API token'), findsOneWidget);
      expect(find.byKey(TestKeys.tokensCreateError), findsOneWidget);
      expect(find.text('Current password is incorrect'), findsOneWidget);
    });

    testWidgets('cannot be dismissed while minting; Cancel is disabled', (
      tester,
    ) async {
      final gate = Completer<void>();
      final repository = FakeTokensRepository(createResult: _created())
        ..createGate = gate;
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);

      // Idle: the explicit Cancel is available.
      TextButton cancel() =>
          tester.widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'));
      expect(cancel().onPressed, isNotNull);

      await enterTextAt(tester, TestKeys.tokensCreateName, 'ci');
      await enterTextAt(tester, TestKeys.tokensCreatePassword, 'hunter2');
      await tester.tap(find.byKey(TestKeys.tokensCreateSubmit));
      await tester.pump();

      // In-flight: the POST is not answered yet, so barrier and back must not
      // drop the dialog (the plaintext token would be lost).
      expect(repository.createCalls, hasLength(1));
      expect(cancel().onPressed, isNull);

      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      expect(find.text('New API token'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('New API token'), findsOneWidget);

      // Once the mint completes it advances to the show-once panel.
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(TestKeys.tokensShowOnce), findsOneWidget);
    });
  });

  group('create errors', () {
    testWidgets('403 does not sign the user out or navigate to login', (
      tester,
    ) async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Current password is incorrect',
          code: 'bad_current_password',
          statusCode: 403,
        );
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);
      await fillCreate(tester, password: 'wrong');

      expect(find.text('Current password is incorrect'), findsOneWidget);
      // Session intact: token still stored, screen still mounted, no redirect.
      expect(await storage.getToken(), _sessionToken);
      expect(find.byKey(TestKeys.tokensScreen), findsOneWidget);
      expect(find.text('stub:/login'), findsNothing);
      // And no stuck spinner.
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('409 token_limit_exceeded shows the friendly cap', (
      tester,
    ) async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Limit',
          code: 'token_limit_exceeded',
          statusCode: 409,
          details: {'limit': 5},
        );
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);
      await fillCreate(tester);

      expect(
        find.text('Token limit reached (5). Revoke one to make room.'),
        findsOneWidget,
      );
    });

    testWidgets('429 shows a retry message', (tester) async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Too many',
          code: 'rate_limited',
          statusCode: 429,
        );
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);
      await fillCreate(tester);

      expect(find.text('Too many attempts — retry later.'), findsOneWidget);
    });

    testWidgets('422 surfaces the server validation message', (tester) async {
      final repository = FakeTokensRepository()
        ..createError = ApiException(
          'Name is required',
          code: 'validation_error',
          statusCode: 422,
        );
      await pumpTokens(tester, repository);
      await openCreateDialog(tester, repository);
      await fillCreate(tester);

      expect(find.text('Name is required'), findsOneWidget);
    });
  });

  group('states', () {
    testWidgets('loading → list', (tester) async {
      final gate = Completer<void>();
      final repository = FakeTokensRepository(tokens: [tokenFixture()])
        ..listGate = gate;
      await pumpTokens(tester, repository, settle: false);

      expect(find.byKey(TestKeys.loading), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(TestKeys.loading), findsNothing);
      expect(find.byKey(TestKeys.tokenCard(1)), findsOneWidget);
    });

    testWidgets('an error shows a retry view and retrying refetches', (
      tester,
    ) async {
      final repository = FakeTokensRepository()
        ..listError = ApiException('Cannot reach the server (network or URL)');
      await pumpTokens(tester, repository);

      expect(find.text('Cannot load API tokens'), findsOneWidget);
      expect(
        find.text('Cannot reach the server (network or URL)'),
        findsOneWidget,
      );
      expect(find.byKey(TestKeys.loading), findsNothing);
      final before = repository.listCalls;

      await tapFinder(tester, find.text('Retry'));

      expect(repository.listCalls, greaterThan(before));
    });

    testWidgets('an empty page shows the empty state, not a spinner', (
      tester,
    ) async {
      final repository = FakeTokensRepository();
      await pumpTokens(tester, repository);

      expect(find.byKey(TestKeys.tokensEmpty), findsOneWidget);
      expect(find.text('No API tokens yet'), findsOneWidget);
      expect(find.byKey(TestKeys.loading), findsNothing);
    });
  });
}

PersonalAccessTokenCreated _created() => PersonalAccessTokenCreated(
  token: _mintedToken,
  pat: tokenFixture(id: 9, name: 'ci'),
);
