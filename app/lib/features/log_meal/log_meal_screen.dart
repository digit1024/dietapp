import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import '../composer/composer_controller.dart';
import '../composer/composer_sheet.dart';
import '../today/today_provider.dart';

/// The Log tab (P6b): the OLD search/manual screen is REPLACED by the
/// composer embedded full-height (spec: "existing v1 flows replaced — the
/// search/manual modes become the composer's add-item surfaces"). Same state
/// machine and keys as the modal sheet, no close affordance (a tab has no
/// dismiss); after a save the host rebuilds a fresh composer for the next
/// meal, mirroring the sheet's dismiss.
class LogMealScreen extends ConsumerStatefulWidget {
  const LogMealScreen({super.key});

  @override
  ConsumerState<LogMealScreen> createState() => _LogMealScreenState();
}

class _LogMealScreenState extends ConsumerState<LogMealScreen> {
  int _session = 0;

  @override
  Widget build(BuildContext context) {
    final date = ref.watch(selectedDateIsoProvider);
    return Scaffold(
      key: TestKeys.logScreen,
      appBar: AppBar(
        title: const Text('Log meal'),
        actions: [
          // Scan stays a peer entry (unchanged journey), one tap.
          IconButton(
            key: TestKeys.logScanAction,
            tooltip: 'Scan barcode',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: () => context.push('/scan'),
          ),
        ],
      ),
      body: SafeArea(
        child: ComposerHost(
          key: ValueKey('log-host-$_session'),
          args: ComposerOpenArgs(
            mode: ComposerMode.create,
            date: date,
            slot: '',
          ),
          onSaved: (saved) {
            showMealLoggedActions(context, saved);
            setState(() => _session++);
          },
        ),
      ),
    );
  }
}
