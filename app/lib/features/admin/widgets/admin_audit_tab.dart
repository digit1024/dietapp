import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/test_keys.dart';
import '../../../domain/models/audit_entry.dart';
import '../../../theme.dart';
import '../../../widgets/common.dart';
import '../../../widgets/pager.dart';
import '../admin_providers.dart';
import 'admin_error_view.dart';

/// The Audit log tab: a read-only feed of account and global-recipe actions.
class AdminAuditTab extends ConsumerStatefulWidget {
  const AdminAuditTab({super.key});

  @override
  ConsumerState<AdminAuditTab> createState() => _AdminAuditTabState();
}

class _AdminAuditTabState extends ConsumerState<AdminAuditTab> {
  static const _limit = 20;
  int _page = 1;

  Future<void> _refresh() async {
    ref.invalidate(adminAuditProvider(_page));
    await ref.read(adminAuditProvider(_page).future);
  }

  @override
  Widget build(BuildContext context) {
    final auditAsync = ref.watch(adminAuditProvider(_page));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Recent admin actions',
              style: AppText.ui(size: 14, weight: FontWeight.w700),
            ),
          ),
        ),
        Expanded(
          child: auditAsync.when(
            loading: () => const Center(
              child: CircularProgressIndicator(key: TestKeys.loading),
            ),
            error: (error, _) => AdminErrorView(
              error: error,
              title: 'Cannot load the audit log',
              onRetry: () => ref.invalidate(adminAuditProvider(_page)),
            ),
            data: (page) => RefreshIndicator(
              onRefresh: _refresh,
              child: page.items.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(16),
                      children: const [
                        EmptyState(
                          key: TestKeys.adminAuditEmpty,
                          title: 'No admin actions yet',
                          icon: Icons.history,
                        ),
                      ],
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      itemCount: page.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, index) =>
                          _AuditCard(entry: page.items[index]),
                    ),
            ),
          ),
        ),
        if (auditAsync.hasValue)
          Pager(
            page: _page,
            total: auditAsync.value!.total,
            limit: _limit,
            onPageChanged: (page) => setState(() => _page = page),
          ),
      ],
    );
  }
}

class _AuditCard extends StatelessWidget {
  const _AuditCard({required this.entry});

  final AuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actor = entry.actorUsername ?? 'system';
    final target = entry.targetUsername;
    return AppCard(
      key: TestKeys.adminAuditRow(entry.id),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  entry.action,
                  style: AppText.ui(size: 14, weight: FontWeight.w700),
                ),
              ),
              Text(
                _dateTime(entry.createdAt),
                style: AppText.ui(size: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            target == null ? 'by $actor' : 'by $actor · target $target',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          if (entry.detail != null && entry.detail!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(entry.detail!, style: AppText.ui(size: 12)),
          ],
        ],
      ),
    );
  }

  String _dateTime(String? value) {
    if (value == null || value.isEmpty) return '';
    // `YYYY-MM-DDTHH:MM:SS…` → `YYYY-MM-DD HH:MM`.
    final clean = value.replaceFirst('T', ' ');
    return clean.length >= 16 ? clean.substring(0, 16) : clean;
  }
}
