/// A Personal Access Token as listed by `GET /api/v1/me/tokens` (docs/STACK.md
/// §4, "Personal Access Tokens"): display metadata only — never the token hash
/// or the plaintext.
///
/// Parsing is defensive (docs/STACK.md §4): every field tolerates a missing key,
/// a `null`, or a wrong type. Timestamps are genuinely optional on the wire and
/// stay nullable; `active` uses `== true` so a missing/non-bool value degrades to
/// `false` (a revoked token is the safe default).
class PersonalAccessToken {
  const PersonalAccessToken({
    required this.id,
    required this.name,
    required this.tokenPrefix,
    this.scopes = const [],
    this.createdAt,
    this.lastUsedAt,
    this.expiresAt,
    this.revokedAt,
    this.active = false,
  });

  final int id;
  final String name;

  /// A display-only leading slice of the token (e.g. `pat_9f3a1b2c`).
  final String tokenPrefix;

  /// Always `["*"]` in v1 (full access); a list so a future scope feature needs
  /// no client change.
  final List<String> scopes;

  final String? createdAt;
  final String? lastUsedAt;

  /// Reserved: v1 never expires a token, so this is always `null` today.
  final String? expiresAt;

  final String? revokedAt;

  /// `revoked_at IS NULL AND (expires_at IS NULL OR expires_at > now())`.
  final bool active;

  factory PersonalAccessToken.fromJson(Map<String, dynamic> j) =>
      PersonalAccessToken(
        id: _int(j['id'], 0),
        name: j['name']?.toString() ?? '',
        tokenPrefix: j['token_prefix']?.toString() ?? '',
        scopes: _stringList(j['scopes']),
        createdAt: j['created_at']?.toString(),
        lastUsedAt: j['last_used_at']?.toString(),
        expiresAt: j['expires_at']?.toString(),
        revokedAt: j['revoked_at']?.toString(),
        active: j['active'] == true,
      );
}

/// The standard offset pagination block attached to a token page.
class TokenPagination {
  const TokenPagination({
    this.page = 1,
    this.limit = 50,
    this.total = 0,
    this.totalPages = 0,
    this.hasNext = false,
    this.hasPrev = false,
  });

  final int page;
  final int limit;
  final int total;
  final int totalPages;
  final bool hasNext;
  final bool hasPrev;

  factory TokenPagination.fromJson(Map<String, dynamic> j) => TokenPagination(
    page: _int(j['page'], 1),
    limit: _int(j['limit'], 50),
    total: _int(j['total'], 0),
    totalPages: _int(j['total_pages'], 0),
    hasNext: j['has_next'] == true,
    hasPrev: j['has_prev'] == true,
  );
}

/// A page of the caller's tokens, revoked rows included (they are retained for
/// history, so `total` counts every row the caller owns).
class PersonalAccessTokenPage {
  const PersonalAccessTokenPage({
    this.total = 0,
    this.items = const [],
    this.pagination = const TokenPagination(),
  });

  final int total;
  final List<PersonalAccessToken> items;
  final TokenPagination pagination;

  factory PersonalAccessTokenPage.fromJson(Map<String, dynamic> j) {
    final rawItems = j['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map>()
              .map(
                (e) =>
                    PersonalAccessToken.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
        : <PersonalAccessToken>[];
    final pagination = j['pagination'];
    return PersonalAccessTokenPage(
      total: _int(j['total'], items.length),
      items: items,
      pagination: pagination is Map
          ? TokenPagination.fromJson(Map<String, dynamic>.from(pagination))
          : const TokenPagination(),
    );
  }
}

/// The `201` answer to `POST /api/v1/me/tokens`: the created token's metadata
/// PLUS the one-time plaintext `token` (`pat_…`). The plaintext appears in this
/// response only — never in a list, and it must never be persisted by a client.
class PersonalAccessTokenCreated {
  const PersonalAccessTokenCreated({required this.token, required this.pat});

  /// The full plaintext credential, shown to the user exactly once.
  final String token;

  /// The same row as it will be listed from now on (minus the plaintext).
  final PersonalAccessToken pat;

  factory PersonalAccessTokenCreated.fromJson(Map<String, dynamic> j) =>
      PersonalAccessTokenCreated(
        token: j['token']?.toString() ?? '',
        pat: PersonalAccessToken.fromJson(j),
      );
}

/// Defensive integer read: a missing/non-numeric value uses [fallback] instead
/// of throwing, matching the "tolerate a wrong type" contract of every parser
/// in this file.
int _int(Object? value, int fallback) =>
    value is num ? value.toInt() : fallback;

List<String> _stringList(Object? value) => value is List
    ? value.map((e) => e.toString()).toList(growable: false)
    : const [];
