/// The `GET /api/v1/foods/meta` payload (P3): the data vintage of the
/// imported product tables.
///
/// Backed by the newest swapped `import_runs` row; all three fields are null
/// before the first import, so every consumer must treat the whole object as
/// optional information, never as a requirement for rendering.
///
/// Two uses, both P3: the Recipes tab compares [importBatch] against a
/// per-user cached last-seen value to surface the one-time "recipe totals
/// recalculated" chip, and Settings → About renders it as the ODbL data
/// vintage line.
class FoodMeta {
  const FoodMeta({this.importBatch, this.productCount, this.loadedAt});

  /// The `import_runs.batch` identifier, e.g. `off-7ab18f2f-20261216`.
  final String? importBatch;

  /// Usable products in that batch (`rows_ready`).
  final int? productCount;

  /// When the batch finished loading, repo-wide UTC format
  /// (`YYYY-MM-DDTHH:MM:SS`), null for a run that never finished.
  final String? loadedAt;

  /// An "imported nothing yet" answer — present, but carrying no vintage.
  bool get isEmpty =>
      importBatch == null && productCount == null && loadedAt == null;

  factory FoodMeta.fromJson(Map<String, dynamic> j) => FoodMeta(
    importBatch: j['import_batch']?.toString(),
    // Defensive: a wrong type must not throw (STACK §4).
    productCount: j['product_count'] is num
        ? (j['product_count'] as num).toInt()
        : null,
    loadedAt: j['loaded_at']?.toString(),
  );
}
