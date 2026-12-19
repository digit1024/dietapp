import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/config/test_keys.dart';
import 'widgets/food_search_panel.dart';
import 'widgets/manual_meal_form.dart';

/// How the meal is being entered: by searching the food database, or by hand.
enum LogMode { search, manual }

class LogMealScreen extends ConsumerStatefulWidget {
  const LogMealScreen({super.key});

  @override
  ConsumerState<LogMealScreen> createState() => _LogMealScreenState();
}

class _LogMealScreenState extends ConsumerState<LogMealScreen> {
  LogMode _mode = LogMode.search;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: TestKeys.logScreen,
      appBar: AppBar(
        title: const Text('Log meal'),
        actions: [
          // Scan is a peer of search and manual entry, not a sub-mode: one
          // action here opens the camera (Android) or the code dialog (web).
          IconButton(
            key: TestKeys.logScanAction,
            tooltip: 'Scan barcode',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: () => context.push('/scan'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SegmentedButton<LogMode>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: LogMode.search,
                  icon: Icon(Icons.search),
                  label: Text('Search foods'),
                ),
                ButtonSegment(
                  value: LogMode.manual,
                  icon: Icon(Icons.edit_note),
                  label: Text('Log manually'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (selection) =>
                  setState(() => _mode = selection.first),
            ),
          ),
          Expanded(
            child: switch (_mode) {
              LogMode.search => const FoodSearchPanel(),
              LogMode.manual => const ManualMealForm(),
            },
          ),
        ],
      ),
    );
  }
}
