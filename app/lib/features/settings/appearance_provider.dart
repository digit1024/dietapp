import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../config.dart';
import '../../core/api/api_exception.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/theme/color_theme.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/user_preferences.dart';

/// Light, dark or system; the colour theme; black instead of dark grey.
@immutable
class Appearance {
  const Appearance({
    this.mode = ThemeMode.system,
    this.theme = ColorTheme.fallback,
    this.pureBlack = false,
  });

  final ThemeMode mode;
  final ColorTheme theme;

  /// Only affects the dark version.
  final bool pureBlack;

  /// Unknown names mean the defaults.
  factory Appearance.of(UserPreferences p) => Appearance(
    mode: ThemeMode.values.asNameMap()[p.themeMode] ?? ThemeMode.system,
    theme: ColorTheme.byName(p.colorTheme),
    pureBlack: p.pureBlack ?? false,
  );

  Appearance copyWith({ThemeMode? mode, ColorTheme? theme, bool? pureBlack}) =>
      Appearance(
        mode: mode ?? this.mode,
        theme: theme ?? this.theme,
        pureBlack: pureBlack ?? this.pureBlack,
      );

  /// In the server's names and values.
  Map<String, dynamic> toPreferences() => {
    'theme_mode': mode.name,
    'color_theme': theme.name,
    'pure_black': pureBlack,
  };

  @override
  bool operator ==(Object other) =>
      other is Appearance &&
      other.mode == mode &&
      other.theme == theme &&
      other.pureBlack == pureBlack;

  @override
  int get hashCode => Object.hash(mode, theme, pureBlack);
}

/// The device's copy, plus the keys the server has not confirmed yet.
typedef StoredAppearance = ({Appearance look, Set<String> pending});

class AppearanceStore {
  const AppearanceStore();

  /// [fallback] is the settings cache, where the mode used to live.
  Future<StoredAppearance> load({required UserPreferences fallback}) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(
        AppConfig.kAppearance,
      );
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is Map) {
        final pending = decoded['pending'];
        return (
          look: Appearance.of(
            UserPreferences.fromJson(Map<String, dynamic>.from(decoded)),
          ),
          pending: pending is List
              ? pending.whereType<String>().toSet()
              : <String>{},
        );
      }
    } catch (_) {
      // Unreadable: start from the fallback rather than not at all.
    }
    return (look: Appearance.of(fallback), pending: <String>{});
  }

  Future<void> save(StoredAppearance stored) async {
    String page(Brightness brightness) {
      final color = stored.look.theme
          .scheme(brightness, pureBlack: stored.look.pureBlack)
          .surfaceDim;
      final rgb = color.toARGB32() & 0xFFFFFF;
      return '#${rgb.toRadixString(16).padLeft(6, '0')}';
    }

    try {
      await (await SharedPreferences.getInstance()).setString(
        AppConfig.kAppearance,
        jsonEncode({
          ...stored.look.toPreferences(),
          'pending': stored.pending.toList(),
          // For web/index.html, which paints the page before the app loads.
          'page_light': page(Brightness.light),
          'page_dark': page(Brightness.dark),
        }),
      );
    } catch (_) {
      // Only the next start is affected.
    }
  }
}

/// The look of the app: applied at once, kept on the device, and stored on the
/// server so that it follows the account.
///
/// A choice the server has not accepted (offline, or a server that does not know
/// the key) is `pending`: it stays in force here, survives a restart, and is sent
/// again after the next successful load from a server that knows the key.
/// Signing out keeps the look for the login screen but drops what is pending,
/// so that it never ends up in somebody else's account.
class AppearanceNotifier extends Notifier<Appearance> {
  AppearanceNotifier([this._seed]);

  final StoredAppearance? _seed;
  late Set<String> _pending = {...?_seed?.pending};
  bool _sending = false;

  /// Grows with every change made here. A load that started before a change
  /// must not undo it.
  int revision = 0;

  @override
  Appearance build() {
    ref.listen(authStateProvider.select((session) => session.token), (
      previous,
      token,
    ) {
      if (previous == null || _pending.isEmpty) return;
      _pending = {};
      unawaited(_store());
    });
    return _seed?.look ?? const Appearance();
  }

  Future<void> _store() =>
      const AppearanceStore().save((look: state, pending: _pending));

  /// Applies a change now. False when it could only be kept on this device.
  Future<bool> change({ThemeMode? mode, ColorTheme? theme, bool? pureBlack}) {
    state = state.copyWith(mode: mode, theme: theme, pureBlack: pureBlack);
    revision++;
    if (mode != null) _pending.add('theme_mode');
    if (theme != null) _pending.add('color_theme');
    if (pureBlack != null) _pending.add('pure_black');
    unawaited(_store());
    return _send();
  }

  /// Takes over what the server just answered, except for newer local changes.
  void adopt(UserPreferences server, {required int revision}) {
    if (revision != this.revision) return;
    final theirs = Appearance.of(server);
    state = Appearance(
      mode: _pending.contains('theme_mode') ? state.mode : theirs.mode,
      theme: server.colorTheme == null || _pending.contains('color_theme')
          ? state.theme
          : theirs.theme,
      pureBlack: server.pureBlack == null || _pending.contains('pure_black')
          ? state.pureBlack
          : theirs.pureBlack,
    );
    unawaited(_store());
    final knowsThemes = server.colorTheme != null;
    if (_pending.contains('theme_mode') ||
        (knowsThemes && _pending.isNotEmpty)) {
      unawaited(_send());
    }
  }

  /// One request at a time, always with the latest values, so that quick taps
  /// cannot arrive in the wrong order.
  Future<bool> _send() async {
    if (_sending) return true; // the running loop picks the change up
    if (!ref.read(isLoggedInProvider)) return false;
    _sending = true;
    // An older server refuses a request as a whole when it contains a key it
    // does not know, so the old key travels alone.
    final refused = <String>{};
    try {
      while (true) {
        final open = _pending.difference(refused);
        if (open.isEmpty) return refused.isEmpty;
        final keys = open.contains('theme_mode') ? {'theme_mode'} : open;
        final all = state.toPreferences();
        final patch = {for (final key in keys) key: all[key]};
        try {
          await ref.read(settingsRepositoryProvider).save(preferences: patch);
        } on ApiException {
          refused.addAll(keys);
          continue;
        }
        final now = state.toPreferences();
        _pending = _pending
            .where((key) => !patch.containsKey(key) || patch[key] != now[key])
            .toSet();
        await _store();
      }
    } finally {
      _sending = false;
    }
  }
}

final appearanceProvider = NotifierProvider<AppearanceNotifier, Appearance>(
  AppearanceNotifier.new,
);
