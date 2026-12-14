import 'dart:async';

import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/domain/models/user_account.dart';
import 'package:dietapp/features/admin/admin_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/admin_fakes.dart';
import '../../helpers/app_harness.dart';

void main() {
  setUp(registerFallbacks);

  Future<void> pumpAdmin(
    WidgetTester tester,
    FakeAdminRepository admin, {
    String role = 'admin',
  }) => pumpScreen(
    tester,
    const AdminScreen(),
    admin: admin,
    authState: AuthState(
      baseUrl: 'http://test.local',
      token: harnessToken,
      username: 'admin',
      role: role,
    ),
  );

  testWidgets('a non-admin sees the access-required gate, not the tabs', (
    tester,
  ) async {
    await pumpAdmin(tester, FakeAdminRepository(), role: 'user');

    expect(find.byKey(TestKeys.adminAccessDenied), findsOneWidget);
    expect(find.text('Administrator access required'), findsOneWidget);
    expect(find.byKey(TestKeys.adminUsersTab), findsNothing);
  });

  testWidgets('shows loading, not access-denied, while /me is refetched', (
    tester,
  ) async {
    final admin = FakeAdminRepository(users: [adminUser()]);
    final auth = MockAuthRepository();
    final gate = Completer<UserAccount>();
    when(() => auth.me()).thenAnswer((_) => gate.future);

    // A cold start persists only the token, so currentAccountProvider calls
    // /me before it knows the role. The screen must not accuse the admin of
    // having no access while that request is still in flight.
    await pumpScreen(
      tester,
      const AdminScreen(),
      admin: admin,
      auth: auth,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
      ),
      settle: false,
    );

    expect(find.byKey(TestKeys.loading), findsOneWidget);
    expect(find.byKey(TestKeys.adminAccessDenied), findsNothing);

    gate.complete(const UserAccount(username: 'admin', role: 'admin'));
    await tester.pumpAndSettle();

    expect(find.byKey(TestKeys.adminAccessDenied), findsNothing);
    expect(find.byKey(TestKeys.adminUsersTab), findsOneWidget);
  });

  testWidgets('a transient /me failure shows Retry, not access denied', (
    tester,
  ) async {
    final admin = FakeAdminRepository();
    final auth = MockAuthRepository();
    when(() => auth.me()).thenThrow(
      ApiException('Server error', code: 'internal_error', statusCode: 500),
    );

    await pumpScreen(
      tester,
      const AdminScreen(),
      admin: admin,
      auth: auth,
      authState: const AuthState(
        baseUrl: 'http://test.local',
        token: harnessToken,
      ),
    );

    // A 5xx while loading the account is not proof the account is not admin.
    expect(find.byKey(TestKeys.adminAccessDenied), findsNothing);
    expect(find.text('Administrator access required'), findsNothing);
    expect(find.text('Cannot load your account'), findsOneWidget);
    expect(find.text('Server error'), findsOneWidget);

    // Retry refetches /me and, once it succeeds, opens the panel.
    when(() => auth.me()).thenAnswer(
      (_) async => const UserAccount(username: 'admin', role: 'admin'),
    );
    await tapFinder(tester, find.text('Retry'));

    expect(find.byKey(TestKeys.adminAccessDenied), findsNothing);
    expect(find.byKey(TestKeys.adminUsersTab), findsOneWidget);
  });

  testWidgets('renders the users list with status, quota and meal count', (
    tester,
  ) async {
    final admin = FakeAdminRepository(
      users: [
        adminUser(
          id: 1,
          username: 'alice',
          email: 'alice@example.com',
          status: 'active',
          maxPrivateRecipes: 5,
          mealCount: 12,
        ),
        adminUser(id: 2, username: 'bob', email: null, status: 'pending'),
        adminUser(id: 3, username: 'carol', email: null, status: 'suspended'),
      ],
    );
    await pumpAdmin(tester, admin);

    expect(find.text('alice'), findsOneWidget);
    expect(find.text('alice@example.com'), findsOneWidget);
    expect(find.byKey(TestKeys.adminUserStatus(1)), findsOneWidget);
    expect(find.textContaining('quota 5 · 12 meals'), findsOneWidget);
    expect(find.text('pending'), findsOneWidget);
    expect(find.text('suspended'), findsOneWidget);
  });

  testWidgets('renders the derived onboarding setup chip', (tester) async {
    final admin = FakeAdminRepository(
      users: [
        adminUser(id: 1, username: 'alice', status: 'active', setup: 'done'),
        adminUser(id: 2, username: 'bob', status: 'active', setup: 'pending'),
        adminUser(id: 3, username: 'carol', status: 'active', setup: 'legacy'),
      ],
    );
    await pumpAdmin(tester, admin);

    expect(find.byKey(TestKeys.adminUserSetup(1)), findsOneWidget);
    expect(find.byKey(TestKeys.adminUserSetup(2)), findsOneWidget);
    expect(find.byKey(TestKeys.adminUserSetup(3)), findsOneWidget);
    expect(find.text('done'), findsOneWidget);
    expect(find.text('legacy'), findsOneWidget);
  });

  testWidgets('approve issues the action for a pending user', (tester) async {
    final admin = FakeAdminRepository(
      users: [adminUser(id: 2, username: 'bob', status: 'pending')],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(2)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserApprove(2)));

    expect(admin.approvedId, 2);
    expect(find.text('Approved bob'), findsOneWidget);
  });

  testWidgets('suspend requires a reason and sends it', (tester) async {
    final admin = FakeAdminRepository(
      users: [adminUser(id: 1, username: 'alice')],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserSuspend(1)));

    // The submit button is disabled until a reason is typed.
    expect(
      tester
          .widget<FilledButton>(find.byKey(TestKeys.adminSuspendSubmit))
          .onPressed,
      isNull,
    );

    await enterTextAt(tester, TestKeys.adminSuspendReason, 'spamming');
    await tapFinder(tester, find.byKey(TestKeys.adminSuspendSubmit));

    expect(admin.suspendedId, 1);
    expect(admin.suspendedReason, 'spamming');
    expect(find.text('Suspended alice'), findsOneWidget);
  });

  testWidgets('reactivate is offered only for a suspended user', (
    tester,
  ) async {
    final admin = FakeAdminRepository(
      users: [adminUser(id: 3, username: 'carol', status: 'suspended')],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(3)));
    // A suspended user cannot be suspended again.
    expect(find.byKey(TestKeys.adminUserSuspend(3)), findsNothing);
    await tapFinder(tester, find.byKey(TestKeys.adminUserReactivate(3)));

    expect(admin.reactivatedId, 3);
  });

  testWidgets('hides suspend and change role on the admin\'s own row', (
    tester,
  ) async {
    final admin = FakeAdminRepository(
      users: [
        adminUser(id: 1, username: 'admin', role: 'admin'),
        adminUser(id: 2, username: 'alice'),
      ],
    );
    // The default harness session is the `admin` account, so row 1 is self.
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));

    // The server refuses these two self-operations, so they are not offered.
    expect(find.byKey(TestKeys.adminUserSuspend(1)), findsNothing);
    expect(find.byKey(TestKeys.adminUserRole(1)), findsNothing);
    // Self-safe actions (quota/password) remain available.
    expect(find.byKey(TestKeys.adminUserQuota(1)), findsOneWidget);
  });

  testWidgets('keeps suspend and change role for another account', (
    tester,
  ) async {
    final admin = FakeAdminRepository(
      users: [
        adminUser(id: 1, username: 'admin', role: 'admin'),
        adminUser(id: 2, username: 'alice'),
      ],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(2)));

    expect(find.byKey(TestKeys.adminUserSuspend(2)), findsOneWidget);
    expect(find.byKey(TestKeys.adminUserRole(2)), findsOneWidget);
  });

  testWidgets('changing the role sends the selected role', (tester) async {
    final admin = FakeAdminRepository(
      users: [adminUser(id: 1, username: 'alice', role: 'user')],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserRole(1)));
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Admin'),
      ),
    );
    await tester.pumpAndSettle();
    await tapFinder(tester, find.byKey(TestKeys.adminRoleSubmit));

    expect(admin.roleId, 1);
    expect(admin.roleValue, 'admin');
  });

  testWidgets('"Use default" clears the quota with a null', (tester) async {
    final admin = FakeAdminRepository(
      users: [adminUser(id: 1, maxPrivateRecipes: 5)],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserQuota(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminQuotaClear));

    expect(admin.quotaCalled, isTrue);
    expect(admin.quotaValue, isNull);
  });

  testWidgets('a numeric quota is sent as an integer', (tester) async {
    final admin = FakeAdminRepository(users: [adminUser(id: 1)]);
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserQuota(1)));
    await enterTextAt(tester, TestKeys.adminQuotaValue, '7');
    await tapFinder(tester, find.byKey(TestKeys.adminQuotaSubmit));

    expect(admin.quotaValue, 7);
  });

  testWidgets('reset password sends it but never echoes it', (tester) async {
    final admin = FakeAdminRepository(users: [adminUser(id: 1)]);
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUserMenu(1)));
    await tapFinder(tester, find.byKey(TestKeys.adminUserPassword(1)));
    await enterTextAt(tester, TestKeys.adminPasswordValue, 'newsecret1');
    await tapFinder(tester, find.byKey(TestKeys.adminPasswordSubmit));

    expect(admin.passwordId, 1);
    expect(admin.passwordValue, 'newsecret1');
    expect(find.text('newsecret1'), findsNothing);
    expect(find.text('Password reset for alice'), findsOneWidget);
  });

  testWidgets('create user validates the payload before sending', (
    tester,
  ) async {
    final admin = FakeAdminRepository();
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminUsersCreate));

    // Too-short username is rejected client-side (mirrors the server regex).
    await enterTextAt(tester, TestKeys.adminUserNewUsername, 'a');
    await enterTextAt(tester, TestKeys.adminUserNewPassword, 'password123');
    await tapFinder(tester, find.byKey(TestKeys.adminUserNewSubmit));
    expect(admin.createdUser, isNull);
    expect(find.textContaining('Username must be'), findsOneWidget);

    await enterTextAt(tester, TestKeys.adminUserNewUsername, 'bob');
    await enterTextAt(tester, TestKeys.adminUserNewEmail, 'bob@example.com');
    await tapFinder(tester, find.byKey(TestKeys.adminUserNewSubmit));

    expect(admin.createdUser?.username, 'bob');
    expect(admin.createdUser?.email, 'bob@example.com');
    expect(admin.createdUser?.password, 'password123');
    expect(admin.createdUser?.role, 'user');
  });

  testWidgets('a 403 on the users list is handled with a way back', (
    tester,
  ) async {
    final admin = FakeAdminRepository()
      ..listUsersError = ApiException(
        'Administrator access required',
        code: 'forbidden',
        statusCode: 403,
      );
    await pumpAdmin(tester, admin);

    expect(find.byKey(TestKeys.adminAccessDenied), findsOneWidget);
    expect(find.text('Administrator access required'), findsWidgets);
    expect(find.text('Back'), findsOneWidget);
  });

  testWidgets('the audit log renders action, actor, target and detail', (
    tester,
  ) async {
    final admin = FakeAdminRepository(
      audit: [
        auditEntry(
          id: 7,
          action: 'user.suspend',
          actor: 'admin',
          target: 'alice',
          detail: 'spamming',
        ),
      ],
    );
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminAuditTab));

    expect(find.byKey(TestKeys.adminAuditRow(7)), findsOneWidget);
    expect(find.text('user.suspend'), findsOneWidget);
    expect(find.text('by admin · target alice'), findsOneWidget);
    expect(find.text('spamming'), findsOneWidget);
  });

  testWidgets('the shared recipes tab lists global recipes', (tester) async {
    final admin = FakeAdminRepository(recipes: [sampleGlobalRecipe()]);
    await pumpAdmin(tester, admin);

    await tapFinder(tester, find.byKey(TestKeys.adminRecipesTab));

    expect(find.byKey(TestKeys.adminRecipeCard(1)), findsOneWidget);
    expect(find.text('Shared stew'), findsOneWidget);
    expect(admin.listRecipesCalls, greaterThan(0));
  });
}
