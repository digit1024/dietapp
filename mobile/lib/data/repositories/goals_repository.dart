import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/goals.dart';

class GoalsRepository {
  GoalsRepository(this._prefs);

  static const _key = 'user_goals';

  final SharedPreferences _prefs;

  Goals load() {
    final raw = _prefs.getString(_key);
    if (raw == null) return const Goals();
    return Goals.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<Goals> save(Goals goals) async {
    await _prefs.setString(_key, jsonEncode(goals.toJson()));
    return goals;
  }
}

final goalsRepositoryProvider = FutureProvider<GoalsRepository>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  return GoalsRepository(prefs);
});

final goalsProvider = StateNotifierProvider<GoalsNotifier, Goals>((ref) {
  final repo = ref.watch(goalsRepositoryProvider).valueOrNull;
  return GoalsNotifier(repo);
});

class GoalsNotifier extends StateNotifier<Goals> {
  GoalsNotifier(this._repo) : super(_repo?.load() ?? const Goals());

  final GoalsRepository? _repo;

  Future<void> update(Goals goals) async {
    state = goals;
    await _repo?.save(goals);
  }
}
