import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/admin_repository.dart';
import 'package:dietapp/features/admin/admin_providers.dart';
import 'package:dietapp/features/admin/admin_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/admin_fakes.dart';
import '../../helpers/app_harness.dart';

void main() {
  setUp(registerFallbacks);

  Future<void> pumpAdmin(WidgetTester tester, FakeAdminRepository admin) =>
      pumpScreen(
        tester,
        const AdminScreen(),
        admin: admin,
        authState: const AuthState(
          baseUrl: 'http://test.local',
          token: harnessToken,
          username: 'admin',
          role: 'admin',
        ),
      );

  Switch switchOf(WidgetTester tester) =>
      tester.widget<Switch>(find.byKey(TestKeys.adminRegistrationSwitch));

  bool switchValue(WidgetTester tester) => switchOf(tester).value;

  Future<void> tapSwitch(WidgetTester tester) =>
      tapFinder(tester, find.byKey(TestKeys.adminRegistrationSwitch));

  // --- Placement -----------------------------------------------------------

  testWidgets('the card sits outside the three-tab view', (tester) async {
    final admin = FakeAdminRepository();
    await pumpAdmin(tester, admin);

    // The control is a separate card, not a fourth tab.
    expect(find.byKey(TestKeys.adminRegistrationCard), findsOneWidget);
    final tabs = find.byType(Tab);
    expect(tabs, findsNWidgets(3));
    expect(tester.widgetList<Tab>(tabs).map((tab) => tab.text), [
      'Users',
      'Shared meals',
      'Audit log',
    ]);
    expect(find.text('Self-registration'), findsOneWidget);
    expect(
      find.text('Changes take effect immediately for new signups.'),
      findsOneWidget,
    );

    // It lives in the body above the tab CONTENT, never inside a tab page.
    expect(
      find.descendant(
        of: find.byType(TabBarView),
        matching: find.byKey(TestKeys.adminRegistrationCard),
      ),
      findsNothing,
    );
    expect(
      tester.getTopLeft(find.byKey(TestKeys.adminRegistrationCard)).dy,
      lessThan(tester.getTopLeft(find.byType(TabBarView)).dy),
    );
  });

  // --- Load states ---------------------------------------------------------

  testWidgets('shows a checking state while the flag loads', (tester) async {
    final admin = FakeAdminRepository()
      ..registrationFlagGate = Completer<void>();

    await pumpScreen(
      tester,
      const AdminScreen(),
      admin: admin,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
        username: 'admin',
        role: 'admin',
      ),
      settle: false,
    );
    await tester.pump();

    expect(find.text('Checking…'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationSwitch), findsNothing);
    // "Checking" must not be rendered as a confirmed "Off".
    expect(find.text('Off'), findsNothing);

    admin.registrationFlagGate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('Off'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationSwitch), findsOneWidget);
  });

  testWidgets('renders Off from the server-confirmed false', (tester) async {
    await pumpAdmin(tester, FakeAdminRepository(registrationEnabled: false));

    expect(find.text('Off'), findsOneWidget);
    expect(switchValue(tester), isFalse);
    expect(find.text('On'), findsNothing);
  });

  testWidgets('renders On from the server-confirmed true', (tester) async {
    await pumpAdmin(tester, FakeAdminRepository(registrationEnabled: true));

    expect(find.text('On'), findsOneWidget);
    expect(switchValue(tester), isTrue);
    expect(find.text('Off'), findsNothing);
  });

  testWidgets('a load failure is an error with Retry, never a confirmed Off', (
    tester,
  ) async {
    final admin = FakeAdminRepository()
      ..registrationFlagError = ApiException(
        'Server error',
        code: 'internal_error',
        statusCode: 500,
      );
    await pumpAdmin(tester, admin);

    expect(find.byKey(TestKeys.adminRegistrationError), findsOneWidget);
    expect(find.text('Server error'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationRetry), findsOneWidget);
    // A failed read cannot prove the switch is off.
    expect(find.text('Off'), findsNothing);
    expect(find.byKey(TestKeys.adminRegistrationSwitch), findsNothing);

    // Retry re-reads and only then paints a confirmed value.
    admin.registrationFlagError = null;
    await tapFinder(tester, find.byKey(TestKeys.adminRegistrationRetry));

    expect(find.byKey(TestKeys.adminRegistrationError), findsNothing);
    expect(find.text('Off'), findsOneWidget);
    expect(switchValue(tester), isFalse);
  });

  // --- Confirmation --------------------------------------------------------

  testWidgets('enabling asks first with the risky-deployment warning', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false);
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);

    expect(find.text('Enable self-registration?'), findsOneWidget);
    expect(
      find.text(
        'Anyone who can reach this server will be able to request an account. '
        'Captcha and email confirmation are not enabled. Continue only on a '
        'private or trusted deployment.',
      ),
      findsOneWidget,
    );
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationEnableConfirm), findsOneWidget);
    expect(find.text('Enable registration'), findsOneWidget);
    // The dialog alone never writes.
    expect(admin.setRegistrationFlagCalls, 0);
  });

  testWidgets('disabling asks first and notes pending accounts stay pending', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: true);
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);

    expect(find.text('Disable self-registration?'), findsOneWidget);
    expect(
      find.text(
        'New registrations will stop immediately. Accounts already pending '
        'approval remain pending.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(TestKeys.adminRegistrationDisableConfirm),
      findsOneWidget,
    );
    expect(find.text('Disable registration'), findsOneWidget);
    expect(admin.setRegistrationFlagCalls, 0);
  });

  testWidgets('cancelling sends nothing and leaves the switch alone', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false);
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(tester, find.text('Cancel'));

    expect(admin.setRegistrationFlagCalls, 0);
    expect(admin.lastRegistrationFlag, isNull);
    expect(switchValue(tester), isFalse);
    expect(find.text('Off'), findsOneWidget);
  });

  // --- Writes --------------------------------------------------------------

  testWidgets('confirming enable POSTs enabled:true and refetches', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false);
    final before = admin.getRegistrationFlagCalls;
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationEnableConfirm),
    );

    expect(admin.setRegistrationFlagCalls, 1);
    expect(admin.lastRegistrationFlag, isTrue);
    // The switch comes from the re-read, not from the request.
    expect(admin.getRegistrationFlagCalls, greaterThan(before));
    expect(switchValue(tester), isTrue);
    expect(find.text('On'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationError), findsNothing);
  });

  testWidgets('confirming disable POSTs enabled:false and refetches', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: true);
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationDisableConfirm),
    );

    expect(admin.setRegistrationFlagCalls, 1);
    expect(admin.lastRegistrationFlag, isFalse);
    expect(switchValue(tester), isFalse);
    expect(find.text('Off'), findsOneWidget);
  });

  testWidgets('the switch is disabled while the request is in flight', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false)
      ..registrationFlagGate = Completer<void>();
    // Let the initial read settle: the gate only holds the write.
    final gate = admin.registrationFlagGate!;
    admin.registrationFlagGate = null;
    await pumpAdmin(tester, admin);
    admin.registrationFlagGate = gate;

    await tapSwitch(tester);
    // The write is gated, so settle-free taps are required: the busy spinner
    // animates forever while the request is in flight.
    await tester.tap(find.byKey(TestKeys.adminRegistrationEnableConfirm));
    await tester.pump();
    await tester.pump();

    expect(admin.setRegistrationFlagCalls, 1);
    // In flight: the switch must not accept a second tap.
    expect(switchOf(tester).onChanged, isNull);

    gate.complete();
    await tester.pumpAndSettle();

    expect(switchOf(tester).onChanged, isNotNull);
    expect(switchValue(tester), isTrue);
  });

  testWidgets('the server-confirmed value wins over the requested one', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false)
      // The server resolves the flag to the OLD value despite the request.
      ..registrationFlagConfirmsTo = false;
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationEnableConfirm),
    );

    expect(admin.lastRegistrationFlag, isTrue); // what we asked for
    expect(switchValue(tester), isFalse); // what the server confirmed
    expect(find.text('Off'), findsOneWidget);
  });

  testWidgets('a write failure keeps the old value and offers Retry', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: false)
      ..registrationFlagSetError = ApiException(
        'Administrator access required',
        code: 'forbidden',
        statusCode: 403,
      );
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationEnableConfirm),
    );

    expect(find.byKey(TestKeys.adminRegistrationError), findsOneWidget);
    expect(find.text('Administrator access required'), findsOneWidget);
    expect(find.byKey(TestKeys.adminRegistrationRetry), findsOneWidget);
    // Nothing moved: the card still shows the last confirmed value.
    expect(switchValue(tester), isFalse);
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('On'), findsNothing);
  });

  testWidgets('Retry after a write failure re-reads the flag', (tester) async {
    final admin = FakeAdminRepository(registrationEnabled: true)
      ..registrationFlagSetError = ApiException(
        'Server error',
        code: 'internal_error',
        statusCode: 500,
      );
    await pumpAdmin(tester, admin);

    await tapSwitch(tester);
    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationDisableConfirm),
    );
    expect(find.byKey(TestKeys.adminRegistrationError), findsOneWidget);

    final reads = admin.getRegistrationFlagCalls;
    await tapFinder(tester, find.byKey(TestKeys.adminRegistrationRetry));

    expect(admin.getRegistrationFlagCalls, greaterThan(reads));
    expect(find.byKey(TestKeys.adminRegistrationError), findsNothing);
    expect(switchValue(tester), isTrue);
    expect(find.text('On'), findsOneWidget);
  });

  // --- Approval mode ---------------------------------------------------------

  testWidgets('an older server without the setting shows no approval choice', (
    tester,
  ) async {
    await pumpAdmin(tester, FakeAdminRepository(registrationEnabled: true));
    expect(find.byKey(TestKeys.adminRegistrationApproval), findsNothing);
  });

  testWidgets('switching to automatic asks first and keeps the switch', (
    tester,
  ) async {
    final admin = FakeAdminRepository(registrationEnabled: true)
      ..registrationAutomatic = false;
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.text('Work at once'));
    expect(find.textContaining('without your review'), findsOneWidget);
    expect(admin.setRegistrationFlagCalls, 0);

    await tapFinder(
      tester,
      find.byKey(TestKeys.adminRegistrationApprovalConfirm),
    );
    expect(admin.registrationAutomatic, isTrue);
    expect(admin.lastRegistrationFlag, isTrue); // still open
    expect(
      tester
          .widget<SegmentedButton<bool>>(
            find.byKey(TestKeys.adminRegistrationApproval),
          )
          .selected,
      {true},
    );
  });

  testWidgets('opening an automatic server warns that nobody reviews', (
    tester,
  ) async {
    await pumpAdmin(
      tester,
      FakeAdminRepository(registrationEnabled: false)
        ..registrationAutomatic = true,
    );
    await tapSwitch(tester);
    expect(find.textContaining('use it at once'), findsOneWidget);
  });

  // --- Audit invalidation --------------------------------------------------

  test('a successful toggle invalidates the audit list', () async {
    final repository = FakeAdminRepository(registrationEnabled: false);
    final container = ProviderContainer(
      overrides: [adminRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);

    final sub = container.listen(adminAuditProvider(1), (_, _) {});
    addTearDown(sub.close);
    await pumpEventQueue();
    final before = repository.listAuditCalls;

    final confirmed = await container
        .read(adminActionsProvider.notifier)
        .setRegistrationFlag(true);
    await pumpEventQueue();

    expect(confirmed?.enabled, isTrue);
    expect(repository.lastRegistrationFlag, isTrue);
    expect(repository.listAuditCalls, greaterThan(before));
  });
}
