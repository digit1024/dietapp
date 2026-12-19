import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/common.dart';

/// Shown when a review/prefill route is reached without its payload (a
/// deep link or a reload — push extra does not survive either). The journey
/// must not white-screen: the action returns to the scanner.
class ScanContextLostScreen extends StatelessWidget {
  const ScanContextLostScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Scan')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          EmptyState(
            title: 'That scan is no longer open',
            icon: Icons.qr_code_scanner,
            message:
                'The product data lived only in this session. Scan again '
                'to pick up where you left off.',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => context.go('/scan'),
            icon: const Icon(Icons.refresh),
            label: const Text('Scan again'),
          ),
        ],
      ),
    );
  }
}
