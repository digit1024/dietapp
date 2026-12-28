/// Whether the server's outgoing mail works (`GET /api/v1/admin/mail`).
class MailStatus {
  const MailStatus({
    this.state = 'off',
    this.verificationRequired = false,
    this.lastError,
    this.sentToday = 0,
    this.dailyMax = 0,
  });

  /// `off` | `unknown` (nothing sent since the server started) | `ok` |
  /// `failing`.
  final String state;

  /// New accounts must prove their address.
  final bool verificationRequired;
  final String? lastError;
  final int sentToday;
  final int dailyMax;

  bool get isOff => state == 'off';
  bool get isFailing => state == 'failing';

  factory MailStatus.fromJson(Map<String, dynamic> j) => MailStatus(
    state: j['state']?.toString() ?? 'off',
    verificationRequired: j['verification_required'] == true,
    lastError: j['last_error']?.toString(),
    sentToday: (j['sent_last_24h'] as num?)?.toInt() ?? 0,
    dailyMax: (j['daily_max'] as num?)?.toInt() ?? 0,
  );
}
