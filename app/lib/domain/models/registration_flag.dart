/// How a server handles self-registration: the answer of both
/// `GET /api/v1/registration/status` and `/api/v1/admin/registration`.
class RegistrationFlag {
  const RegistrationFlag({required this.enabled, this.automatic});

  final bool enabled;

  /// Whether a new account works at once (`approval: "automatic"`) or waits for
  /// an administrator (`"manual"`). Null when the server predates the setting;
  /// such a server always asks for approval.
  final bool? automatic;

  bool get needsApproval => automatic != true;

  /// Defensive: anything unexpected reads as closed, and as needing approval.
  factory RegistrationFlag.fromJson(Map<String, dynamic> j) => RegistrationFlag(
    enabled: switch (j['enabled']) {
      bool enabled => enabled,
      num count => count != 0,
      String text => text.toLowerCase() == 'true',
      _ => false,
    },
    automatic: switch (j['approval']) {
      'automatic' => true,
      'manual' => false,
      _ => null,
    },
  );
}
