import 'package:dietapp/domain/models/admin_user.dart';
import 'package:dietapp/domain/models/audit_entry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AdminUser', () {
    test('parses the full account shape', () {
      final user = AdminUser.fromJson({
        'id': 7,
        'username': 'alice',
        'email': 'alice@example.com',
        'role': 'admin',
        'status': 'suspended',
        'created_at': '2026-12-01T09:00:00',
        'approved_at': '2026-12-02T09:00:00',
        'suspended_at': '2026-12-03T09:00:00',
        'max_private_recipes': 5,
        'meal_count': 42,
      });

      expect(user.id, 7);
      expect(user.username, 'alice');
      expect(user.email, 'alice@example.com');
      expect(user.isAdmin, isTrue);
      expect(user.isSuspended, isTrue);
      expect(user.maxPrivateRecipes, 5);
      expect(user.mealCount, 42);
      expect(user.createdAt, '2026-12-01T09:00:00');
      expect(user.suspendedAt, '2026-12-03T09:00:00');
    });

    test(
      'tolerates a null email, null timestamps and a missing meal count',
      () {
        final user = AdminUser.fromJson({
          'id': 1,
          'username': 'bob',
          'email': null,
          'role': 'user',
          'status': 'pending',
          'created_at': null,
          'approved_at': null,
          'suspended_at': null,
          'max_private_recipes': null,
        });

        expect(user.email, isNull);
        expect(user.createdAt, isNull);
        expect(user.approvedAt, isNull);
        expect(user.maxPrivateRecipes, isNull);
        expect(user.mealCount, 0);
        expect(user.isPending, isTrue);
        expect(user.isAdmin, isFalse);
      },
    );

    test('survives missing keys and wrong types', () {
      final user = AdminUser.fromJson({
        'id': 'not-a-number',
        'meal_count': 'many',
        'max_private_recipes': 'unset',
      });

      expect(user.id, 0);
      expect(user.username, '');
      expect(user.role, '');
      expect(user.status, '');
      expect(user.mealCount, 0);
      expect(user.maxPrivateRecipes, isNull);
    });

    test('parses the derived onboarding setup value', () {
      final user = AdminUser.fromJson({
        'id': 1,
        'username': 'alice',
        'status': 'active',
        'setup': 'legacy',
      });
      expect(user.setup, 'legacy');
    });

    test(
      'status and role stay strings for values the client does not know',
      () {
        final user = AdminUser.fromJson({
          'username': 'future',
          'role': 'superuser',
          'status': 'archived',
        });

        expect(user.role, 'superuser');
        expect(user.status, 'archived');
        expect(user.isAdmin, isFalse);
        expect(user.isPending, isFalse);
        expect(user.isSuspended, isFalse);
      },
    );
  });

  group('AuditEntry', () {
    test('parses the server audit item shape', () {
      final entry = AuditEntry.fromJson({
        'id': 9,
        'actor_user_id': 1,
        'actor_username': 'admin',
        'action': 'user.suspend',
        'target_user_id': 2,
        'target_username': 'alice',
        'detail': 'spamming',
        'created_at': '2026-12-10T12:00:00',
      });

      expect(entry.id, 9);
      expect(entry.actorUserId, 1);
      expect(entry.actorUsername, 'admin');
      expect(entry.action, 'user.suspend');
      expect(entry.targetUserId, 2);
      expect(entry.targetUsername, 'alice');
      expect(entry.detail, 'spamming');
      expect(entry.createdAt, '2026-12-10T12:00:00');
    });

    test('handles a null actor/target (system or global recipe action)', () {
      final entry = AuditEntry.fromJson({
        'id': 3,
        'actor_user_id': null,
        'actor_username': null,
        'action': 'recipe.create',
        'target_user_id': null,
        'target_username': null,
        'detail': null,
        'created_at': null,
      });

      expect(entry.actorUserId, isNull);
      expect(entry.actorUsername, isNull);
      expect(entry.targetUserId, isNull);
      expect(entry.targetUsername, isNull);
      expect(entry.detail, isNull);
      expect(entry.createdAt, isNull);
    });

    test('survives missing keys and wrong types', () {
      final entry = AuditEntry.fromJson({
        'id': 'bad',
        'actor_user_id': 'bad',
        'target_user_id': 2.9,
      });

      expect(entry.id, 0);
      expect(entry.actorUserId, isNull);
      expect(entry.targetUserId, 2);
      expect(entry.action, '');
    });
  });
}
