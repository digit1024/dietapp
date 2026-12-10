import 'package:dietapp/domain/models/user_account.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UserAccount.fromJson', () {
    test('reads the full B2 account object', () {
      final account = UserAccount.fromJson({
        'id': 7,
        'username': 'alice',
        'email': 'alice@example.com',
        'role': 'admin',
        'status': 'active',
        'created_at': '2026-12-10T00:00:00',
      });

      expect(account.id, 7);
      expect(account.username, 'alice');
      expect(account.email, 'alice@example.com');
      expect(account.role, 'admin');
      expect(account.status, 'active');
      expect(account.isAdmin, isTrue);
    });

    test('tolerates a pre-B2 server that only sends username', () {
      final account = UserAccount.fromJson({'username': 'admin'});

      expect(account.username, 'admin');
      expect(account.id, 0);
      expect(account.email, isNull);
      expect(account.role, '');
      expect(account.status, '');
      expect(account.isAdmin, isFalse);
    });

    test('survives an empty map, nulls, and a wrong number type', () {
      expect(UserAccount.fromJson(const {}).username, '');
      expect(UserAccount.fromJson(const {}).isAdmin, isFalse);

      final nulls = UserAccount.fromJson({
        'id': null,
        'username': null,
        'email': null,
        'role': null,
        'status': null,
      });
      expect(nulls.id, 0);
      expect(nulls.username, '');
      expect(nulls.role, '');

      // A JSON number may arrive as int or double.
      expect(UserAccount.fromJson({'id': 3.0}).id, 3);
    });
  });
}
