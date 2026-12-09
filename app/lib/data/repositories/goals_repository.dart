import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../domain/models/goals.dart';

/// Local-only persistence of the daily targets.
class GoalsRepository {
  const GoalsRepository();

  Future<Goals> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppConfig.kGoals);
    if (raw == null) {
      return const Goals();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Goals.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on FormatException {
      // A corrupt blob falls back to the defaults rather than blocking startup.
    }
    return const Goals();
  }

  Future<void> save(Goals goals) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConfig.kGoals, jsonEncode(goals.toJson()));
  }
}

/// Riverpod 3: `StateNotifierProvider` is gone, so goals are a `Notifier`.
/// The persisted value is injected through the constructor by `bootstrapApp()`,
/// which keeps `build()` synchronous.
class GoalsNotifier extends Notifier<Goals> {
  GoalsNotifier([this._initial, this._repo]);

  final Goals? _initial;
  final GoalsRepository? _repo;

  @override
  Goals build() => _initial ?? const Goals();

  Future<void> update(Goals goals) async {
    state = goals;
    await (_repo ?? const GoalsRepository()).save(goals);
  }
}

final goalsProvider = NotifierProvider<GoalsNotifier, Goals>(GoalsNotifier.new);
