// Open Food Facts attribution constants and widgets (P3 legal requirement,
// docs/STACK.md §6a "OFF-aware reads"): every surface that renders imported
// product data attributes the source under ODbL.
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/config/test_keys.dart';
import '../theme.dart';
import 'common.dart';

const offHomeUrl = 'https://world.openfoodfacts.org';
const odblLicenseUrl = 'https://opendatacommons.org/licenses/odbl/1-0/';

/// The licence Open Food Facts publishes product PICTURES under (the ODbL only
/// covers the database): https://world.openfoodfacts.org/terms-of-use
const offImagesLicenseUrl = 'https://creativecommons.org/licenses/by-sa/3.0/';

/// Opens [url] externally; a device without any handler degrades to a toast
/// showing the URL instead of a silent no-op. Never throws to callers.
Future<void> openExternalUrl(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (launched) return;
  } on Object {
    // Fall through to the toast — a missing handler is not a crash.
  }
  if (context.mounted) {
    showAppSnackBar(context, 'Open in a browser: $url');
  }
}

/// A compact clickable attribution link (review card footer).
class OffAttributionLink extends StatelessWidget {
  const OffAttributionLink({super.key, required this.url, required this.label});

  final String url;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => openExternalUrl(context, url),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.link, size: 14, color: scheme.primary),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: AppText.ui(
                  size: 12,
                  weight: FontWeight.w600,
                  color: scheme.primary,
                ).copyWith(decoration: TextDecoration.underline),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The Settings → About attribution block: the ODbL statement, the two
/// clickable sources, and the data-vintage line supplied by the caller
/// (from `GET /api/v1/foods/meta`).
class OffAttributionCard extends StatelessWidget {
  const OffAttributionCard({super.key, this.vintageLine});

  /// e.g. `Data vintage: off-7ab18f2f-20261216 · loaded 16 Dec 2026 ·
  /// 4 182 products`. Null hides the line (no import yet / offline).
  final String? vintageLine;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      key: TestKeys.settingsAttribution,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.attribution_outlined, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Contains data from Open Food Facts (ODbL)',
                  style: AppText.ui(size: 14, weight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Product images and descriptions remain the property of their '
            'contributors.',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              OffAttributionLink(
                key: TestKeys.settingsAttributionOff,
                url: offHomeUrl,
                label: 'world.openfoodfacts.org',
              ),
              OffAttributionLink(
                key: TestKeys.settingsAttributionOdbl,
                url: odblLicenseUrl,
                label: 'ODbL 1.0 license',
              ),
              OffAttributionLink(
                key: TestKeys.settingsAttributionImages,
                url: offImagesLicenseUrl,
                label: 'Product images: CC BY-SA 3.0',
              ),
            ],
          ),
          if (vintageLine != null) ...[
            const SizedBox(height: 8),
            Text(
              vintageLine!,
              key: TestKeys.settingsDataVintage,
              style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

/// Formats `2026-12-16T03:30:00` (repo-wide UTC) as `16 Dec 2026`; junk and
/// null degrade to null so callers can hide the whole line.
String? formatVintageDate(String? isoUtc) {
  final parsed = isoUtc == null ? null : DateTime.tryParse(isoUtc);
  if (parsed == null) return null;
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${parsed.day} ${months[parsed.month - 1]} ${parsed.year}';
}
