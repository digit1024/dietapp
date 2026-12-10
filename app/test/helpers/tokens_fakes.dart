import 'dart:async';

import 'package:dietapp/data/repositories/tokens_repository.dart';
import 'package:dietapp/domain/models/personal_access_token.dart';

/// A [PersonalAccessToken] fixture builder.
PersonalAccessToken tokenFixture({
  int id = 1,
  String name = 'deploy',
  String tokenPrefix = 'pat_9f3a1b2c',
  List<String> scopes = const ['*'],
  String? createdAt = '2026-12-10T09:00:00',
  String? lastUsedAt,
  String? expiresAt,
  String? revokedAt,
  bool active = true,
}) => PersonalAccessToken(
  id: id,
  name: name,
  tokenPrefix: tokenPrefix,
  scopes: scopes,
  createdAt: createdAt,
  lastUsedAt: lastUsedAt,
  expiresAt: expiresAt,
  revokedAt: revokedAt,
  active: active,
);

/// The call payload recorded by [FakeTokensRepository.create].
class CreateTokenCall {
  const CreateTokenCall({required this.name, required this.password});

  final String name;
  final String password;
}

/// In-memory repository that records every token call and can inject failures
/// or gate the list future (to exercise the loading state).
class FakeTokensRepository implements TokensRepository {
  FakeTokensRepository({
    List<PersonalAccessToken>? tokens,
    this.total,
    this.createResult,
  }) : tokens = tokens ?? [];

  List<PersonalAccessToken> tokens;

  /// Overrides the paged total when set (e.g. to exercise the pager threshold).
  int? total;

  int listCalls = 0;
  int lastPage = 0;
  int lastLimit = 0;
  Object? listError;

  /// When set, [list] waits on it before answering, so a widget test can hold
  /// the screen in its loading state.
  Completer<void>? listGate;

  Object? createError;
  PersonalAccessTokenCreated? createResult;
  final createCalls = <CreateTokenCall>[];

  /// When set, [create] waits on it before answering, so a widget test can hold
  /// the dialog in its in-flight (busy) state.
  Completer<void>? createGate;

  Object? revokeError;
  final revokeCalls = <int>[];

  Object? revokeAllError;
  int revokeAllResult = 0;
  int revokeAllCalls = 0;

  @override
  Future<PersonalAccessTokenPage> list({int page = 1, int limit = 50}) async {
    listCalls++;
    lastPage = page;
    lastLimit = limit;
    final gate = listGate;
    if (gate != null) await gate.future;
    if (listError != null) throw listError!;
    final start = (page - 1) * limit;
    final end = start + limit > tokens.length ? tokens.length : start + limit;
    final items = start >= tokens.length
        ? <PersonalAccessToken>[]
        : tokens.sublist(start, end);
    final count = total ?? tokens.length;
    return PersonalAccessTokenPage(
      total: count,
      items: items,
      pagination: TokenPagination(
        page: page,
        limit: limit,
        total: count,
        totalPages: (count / limit).ceil(),
        hasNext: page * limit < count,
        hasPrev: page > 1,
      ),
    );
  }

  @override
  Future<PersonalAccessTokenCreated> create({
    required String name,
    required String currentPassword,
  }) async {
    createCalls.add(CreateTokenCall(name: name, password: currentPassword));
    final gate = createGate;
    if (gate != null) await gate.future;
    if (createError != null) throw createError!;
    final result = createResult;
    if (result == null) {
      throw StateError('FakeTokensRepository.createResult is not set');
    }
    return result;
  }

  @override
  Future<void> revoke(int id) async {
    revokeCalls.add(id);
    if (revokeError != null) throw revokeError!;
  }

  @override
  Future<int> revokeAll() async {
    revokeAllCalls++;
    if (revokeAllError != null) throw revokeAllError!;
    return revokeAllResult;
  }
}
