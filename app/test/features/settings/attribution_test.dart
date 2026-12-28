import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/food_meta.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/app_harness.dart';

/// ODbL attribution is a legal requirement for the imported product data and
/// must ship with the data itself (P3 close-out).
void main() {
  late MockFoodRepository foods;

  setUp(() {
    foods = MockFoodRepository();
    when(() => foods.fetchMeta()).thenAnswer(
      (_) async => const FoodMeta(
        importBatch: 'off-7ab18f2f-20261216',
        productCount: 4182,
        loadedAt: '2026-12-16T03:30:00',
      ),
    );
  });

  Future<void> pumpSettings(WidgetTester tester) => pumpScreen(
    tester,
    const SettingsScreen(),
    foods: foods,
    authState: const AuthState(
      baseUrl: 'http://test.local',
      token: 'jwt-token',
      username: 'admin',
      role: 'admin',
    ),
  );

  testWidgets('About states the ODbL attribution with both clickable sources', (
    tester,
  ) async {
    await pumpSettings(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.settingsAttribution), findsOneWidget);
    expect(
      find.text('Contains data from Open Food Facts (ODbL)'),
      findsOneWidget,
    );
    // Two links: the data source and the license (user-initiated only).
    final offLink = find.byKey(TestKeys.settingsAttributionOff);
    final odblLink = find.byKey(TestKeys.settingsAttributionOdbl);
    expect(offLink, findsOneWidget);
    expect(odblLink, findsOneWidget);
    expect(find.text('world.openfoodfacts.org'), findsOneWidget);
    expect(find.text('ODbL 1.0 license'), findsOneWidget);
    // Pictures carry their own licence, separate from the database's.
    expect(find.byKey(TestKeys.settingsAttributionImages), findsOneWidget);
    expect(find.text('Product images: CC BY-SA 3.0'), findsOneWidget);
    // Each is tappable (InkWell) — the links are affordances, not prose.
    expect(
      find.descendant(of: offLink, matching: find.byType(InkWell)),
      findsOneWidget,
    );
  });

  testWidgets('About shows the data vintage from /foods/meta', (tester) async {
    await pumpSettings(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.settingsDataVintage), findsOneWidget);
    expect(
      find.textContaining('Data vintage: off-7ab18f2f-20261216'),
      findsOneWidget,
    );
    expect(find.textContaining('loaded 16 Dec 2026'), findsOneWidget);
    expect(find.textContaining('4182 products'), findsOneWidget);
  });

  testWidgets('no import yet: attribution stands, vintage line hidden', (
    tester,
  ) async {
    when(() => foods.fetchMeta()).thenAnswer((_) async => const FoodMeta());
    await pumpSettings(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.settingsAttribution), findsOneWidget);
    expect(find.byKey(TestKeys.settingsDataVintage), findsNothing);
  });
}
