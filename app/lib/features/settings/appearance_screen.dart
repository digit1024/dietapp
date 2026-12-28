import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/test_keys.dart';
import '../../core/theme/color_theme.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'appearance_provider.dart';

/// Light/dark mode, the colour theme and the black background. Every choice is
/// applied at once, so the app itself is the preview.
class AppearanceScreen extends ConsumerWidget {
  const AppearanceScreen({super.key});

  Future<void> _change(
    BuildContext context,
    WidgetRef ref, {
    ThemeMode? mode,
    ColorTheme? theme,
    bool? pureBlack,
  }) async {
    final synced = await ref
        .read(appearanceProvider.notifier)
        .change(mode: mode, theme: theme, pureBlack: pureBlack);
    if (synced || !context.mounted) return;
    showAppSnackBar(context, 'Saved on this device only for now');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = ref.watch(appearanceProvider);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      key: TestKeys.appearanceScreen,
      appBar: AppBar(title: const Text('Appearance')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const SectionTitle('Mode'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<ThemeMode>(
                  key: TestKeys.appearanceMode,
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: ThemeMode.system,
                      icon: Icon(Icons.brightness_auto_outlined),
                      label: Text('Auto'),
                    ),
                    ButtonSegment(
                      value: ThemeMode.light,
                      icon: Icon(Icons.light_mode_outlined),
                      label: Text('Light'),
                    ),
                    ButtonSegment(
                      value: ThemeMode.dark,
                      icon: Icon(Icons.dark_mode_outlined),
                      label: Text('Dark'),
                    ),
                  ],
                  selected: {look.mode},
                  onSelectionChanged: (choice) =>
                      _change(context, ref, mode: choice.first),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: TestKeys.appearancePureBlack,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Pure black (AMOLED)'),
                  subtitle: Text(
                    look.mode == ThemeMode.light
                        ? 'Only available in dark mode'
                        : 'Black background when the app is dark',
                    style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
                  ),
                  value: look.pureBlack,
                  onChanged: look.mode == ThemeMode.light
                      ? null
                      : (value) => _change(context, ref, pureBlack: value),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const SectionTitle('Colour theme'),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 160,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              // Room for the name when the system font is enlarged.
              mainAxisExtent:
                  92 + MediaQuery.textScalerOf(context).scale(20) * 1.3,
            ),
            itemCount: ColorTheme.values.length,
            itemBuilder: (context, index) {
              final theme = ColorTheme.values[index];
              return _ThemeCard(
                key: TestKeys.appearanceTheme(theme.name),
                theme: theme,
                scheme: theme.scheme(
                  scheme.brightness,
                  pureBlack: look.pureBlack,
                ),
                selected: theme == look.theme,
                onTap: () => _change(context, ref, theme: theme),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// A miniature of the app in the theme's own colours: page, card, ring, bars.
class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    super.key,
    required this.theme,
    required this.scheme,
    required this.selected,
    required this.onTap,
  });

  final ColorTheme theme;
  final ColorScheme scheme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final current = Theme.of(context).colorScheme;
    Widget bar(Color color, double width) => FractionallySizedBox(
      widthFactor: width,
      alignment: Alignment.centerLeft,
      child: Container(
        height: 6,
        margin: const EdgeInsets.symmetric(vertical: 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: '${theme.label} theme',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: scheme.surfaceDim,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppColors.radius),
          side: BorderSide(
            color: selected ? current.primary : current.outlineVariant,
            width: selected ? 3 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 34,
                            child: CircularProgressIndicator(
                              value: 0.7,
                              strokeWidth: 5,
                              color: scheme.primary,
                              backgroundColor: scheme.track,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                bar(scheme.primary, 1),
                                bar(scheme.secondary, 0.75),
                                bar(scheme.tertiary, 0.5),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        theme.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.ui(
                          size: 14,
                          weight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (selected)
                      Icon(Icons.check_circle, size: 20, color: scheme.primary),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
