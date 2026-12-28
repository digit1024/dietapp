import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/core/theme/color_theme.dart';
import 'package:dietapp/data/repositories/settings_repository.dart';
import 'package:dietapp/domain/models/goals.dart';
import 'package:dietapp/domain/models/user_preferences.dart';
import 'package:dietapp/domain/models/user_settings.dart';
import 'package:dietapp/features/settings/appearance_provider.dart';
import 'package:dietapp/features/settings/appearance_screen.dart';
import 'package:dietapp/features/settings/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_harness.dart';

/// A server that stores preferences. [knownKeys] null accepts everything;
/// otherwise any other key makes it refuse the whole request, as the real one
/// does.
class FakeServer implements SettingsRepository {
  FakeServer({Map<String, dynamic>? stored, this.knownKeys})
    : stored = {'theme_mode': 'system', ...?stored};

  final Map<String, dynamic> stored;
  Set<String>? knownKeys;
  bool offline = false;
  Completer<void>? fetchGate;
  final saves = <Map<String, dynamic>>[];

  UserSettings get _answer =>
      UserSettings(preferences: UserPreferences.fromJson(stored));

  @override
  Future<UserSettings> fetch() async {
    if (offline) throw ApiException('offline');
    final answer = _answer;
    await fetchGate?.future;
    return answer;
  }

  @override
  Future<UserSettings> save({
    Goals? goals,
    Map<String, dynamic>? preferences,
  }) async {
    if (offline) throw ApiException('offline');
    saves.add(preferences!);
    if (knownKeys != null && !knownKeys!.containsAll(preferences.keys)) {
      throw ApiException('no', code: 'validation_error', statusCode: 422);
    }
    stored.addAll(preferences);
    return _answer;
  }
}

void main() {
  const session = AuthState(baseUrl: 'http://test.local', token: 'a-token');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  ProviderContainer start(
    FakeServer server, {
    StoredAppearance? stored,
    AuthState auth = session,
  }) {
    final container = ProviderContainer(
      overrides: [
        authStorageProvider.overrideWithValue(
          MemoryAuthStorage(baseUrl: auth.baseUrl, token: auth.token),
        ),
        authStateProvider.overrideWith(() => AuthNotifier(auth)),
        settingsRepositoryProvider.overrideWithValue(server),
        appearanceProvider.overrideWith(() => AppearanceNotifier(stored)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(settingsProvider, (_, _) {});
    container.listen(appearanceProvider, (_, _) {});
    return container;
  }

  Future<StoredAppearance> reload() =>
      const AppearanceStore().load(fallback: const UserPreferences());

  const emberDark = Appearance(
    mode: ThemeMode.dark,
    theme: ColorTheme.ember,
    pureBlack: true,
  );

  group('storage', () {
    test('a change applies at once, is sent, and survives a restart', () async {
      final server = FakeServer();
      final container = start(server);
      await pumpEventQueue();
      final sent = container
          .read(appearanceProvider.notifier)
          .change(theme: ColorTheme.ember);
      expect(container.read(appearanceProvider).theme, ColorTheme.ember);
      expect(await sent, isTrue);
      expect(server.saves, [
        {'color_theme': 'ember'},
      ]);
      final stored = await reload();
      expect(stored.look.theme, ColorTheme.ember);
      expect(stored.pending, isEmpty);
    });

    test('the account brings its look to a new device', () async {
      final container = start(FakeServer(stored: emberDark.toPreferences()));
      await pumpEventQueue();
      expect(container.read(appearanceProvider), emberDark);
      expect((await reload()).look, emberDark);
    });

    test(
      'an old server keeps the mode; the theme stays on the device',
      () async {
        final server = FakeServer(knownKeys: {'theme_mode'});
        final container = start(server);
        await pumpEventQueue();
        final look = container.read(appearanceProvider.notifier);
        expect(
          await look.change(theme: ColorTheme.ember, pureBlack: true),
          false,
        );
        expect(await look.change(mode: ThemeMode.dark), isFalse);
        expect(server.stored['theme_mode'], 'dark');

        // Loading again (its answer has no theme) changes nothing here.
        await container.read(settingsProvider.notifier).sync();
        expect(container.read(appearanceProvider), emberDark);
        expect(container.read(settingsProvider).error, isNull);

        // After a restart the server has been updated, and answers its default.
        server
          ..knownKeys = null
          ..stored.addAll({'color_theme': 'garden', 'pure_black': false})
          ..saves.clear();
        final next = start(server, stored: await reload());
        await pumpEventQueue();
        expect(next.read(appearanceProvider), emberDark);
        expect(server.stored['color_theme'], 'ember');
        expect((await reload()).pending, isEmpty);
      },
    );

    test('a change made offline is sent after the next load', () async {
      final server = FakeServer()..offline = true;
      final container = start(server);
      await pumpEventQueue();
      expect(
        await container
            .read(appearanceProvider.notifier)
            .change(mode: ThemeMode.dark),
        isFalse,
      );
      expect((await reload()).pending, {'theme_mode'});
      server.offline = false;
      await container.read(settingsProvider.notifier).sync();
      await pumpEventQueue();
      expect(server.stored['theme_mode'], 'dark');
      expect(container.read(appearanceProvider).mode, ThemeMode.dark);
    });

    test('a load that started before a change does not undo it', () async {
      final server = FakeServer()..fetchGate = Completer();
      final container = start(server);
      await pumpEventQueue();
      await container
          .read(appearanceProvider.notifier)
          .change(theme: ColorTheme.rose);
      server.fetchGate!.complete();
      await pumpEventQueue();
      expect(container.read(appearanceProvider).theme, ColorTheme.rose);
    });

    test('quick taps end with the last choice on the server', () async {
      final server = FakeServer();
      final container = start(server);
      await pumpEventQueue();
      final look = container.read(appearanceProvider.notifier);
      unawaited(look.change(theme: ColorTheme.ocean));
      unawaited(look.change(theme: ColorTheme.rose));
      unawaited(look.change(theme: ColorTheme.mint));
      await pumpEventQueue();
      expect(server.stored['color_theme'], 'mint');
      expect((await reload()).pending, isEmpty);
    });

    test('signing out keeps the look but not what was unsent', () async {
      final container = start(
        FakeServer()..offline = true,
        stored: (look: emberDark, pending: {'color_theme'}),
      );
      await pumpEventQueue();
      await container.read(authStateProvider.notifier).signOut();
      await pumpEventQueue();
      expect(container.read(appearanceProvider), emberDark);
      expect((await reload()).look, emberDark);
      expect((await reload()).pending, isEmpty);
    });

    test('unknown names and broken data fall back', () async {
      final container = start(
        FakeServer(stored: {'color_theme': 'sunset', 'pure_black': false}),
      );
      await pumpEventQueue();
      expect(container.read(appearanceProvider).theme, ColorTheme.garden);

      SharedPreferences.setMockInitialValues({AppConfig.kAppearance: '{oops'});
      final stored = await const AppearanceStore().load(
        fallback: const UserPreferences(themeMode: 'dark'),
      );
      // The mode of an install from before this file existed is kept.
      expect(stored.look, const Appearance(mode: ThemeMode.dark));
    });

    test('stores the page colours web/index.html reads', () async {
      await const AppearanceStore().save((look: emberDark, pending: {}));
      final raw = (await SharedPreferences.getInstance()).getString(
        AppConfig.kAppearance,
      )!;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      expect(json['theme_mode'], 'dark');
      expect(json['page_dark'], '#000000');
      expect(json['page_light'], matches(r'^#[0-9a-f]{6}$'));
    });
  });

  group('screen', () {
    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byKey(TestKeys.appearanceScreen)),
        );

    testWidgets('a tap changes the running app at once', (tester) async {
      final server = FakeServer();
      await pumpApp(
        tester,
        settings: server,
        initialLocation: '/settings/appearance',
        surface: const Size(1280, 1200),
      );
      Color page() =>
          Theme.of(tester.element(find.byKey(TestKeys.appearanceScreen)))
              .scaffoldBackgroundColor;

      await tapFinder(
        tester,
        find.byKey(TestKeys.appearanceTheme(ColorTheme.ocean.name)),
      );
      await tapFinder(tester, find.text('Dark'));
      expect(page(), ColorTheme.ocean.scheme(Brightness.dark).surfaceDim);
      await tapFinder(tester, find.byKey(TestKeys.appearancePureBlack));
      expect(page(), Colors.black);
      expect(server.stored, {
        'theme_mode': 'dark',
        'color_theme': 'ocean',
        'pure_black': true,
      });
    });

    testWidgets('says so when the choice stays on this device', (tester) async {
      await pumpScreen(
        tester,
        const AppearanceScreen(),
        settings: FakeServer(knownKeys: {'theme_mode'}),
      );
      await tapFinder(
        tester,
        find.byKey(TestKeys.appearanceTheme(ColorTheme.rose.name)),
      );
      expect(find.text('Saved on this device only for now'), findsOneWidget);
      expect(
        containerOf(tester).read(appearanceProvider).theme,
        ColorTheme.rose,
      );
    });

    testWidgets('pure black cannot be switched in light mode', (tester) async {
      await pumpScreen(tester, const AppearanceScreen());
      await tapFinder(tester, find.text('Light'));
      final tile = tester.widget<SwitchListTile>(
        find.byKey(TestKeys.appearancePureBlack),
      );
      expect(tile.onChanged, isNull);
      expect(find.text('Only available in dark mode'), findsOneWidget);
    });

    testWidgets('the selection has a name, a state and a check mark', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpScreen(tester, const AppearanceScreen());
      final garden = tester.getSemantics(find.bySemanticsLabel('Garden theme'));
      expect(garden.flagsCollection.isSelected, Tristate.isTrue);
      expect(garden.flagsCollection.isButton, isTrue);
      final rose = tester.getSemantics(find.bySemanticsLabel('Rose theme'));
      expect(rose.flagsCollection.isSelected, Tristate.isFalse);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('fits a narrow phone with large text', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpScreen(
        tester,
        const AppearanceScreen(),
        surface: const Size(320, 640),
      );
      final graphite = find.byKey(
        TestKeys.appearanceTheme(ColorTheme.graphite.name),
      );
      await tester.scrollUntilVisible(
        graphite,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tapFinder(tester, graphite);
      // An overflow would have failed the test by itself.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
    });
  });
}
