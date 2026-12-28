import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'core/config/test_keys.dart';

/// One bottom-nav destination: label, icons and the key tests tap.
class NavDestination {
  const NavDestination(this.label, this.icon, this.selectedIcon, this.key);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Key key;
}

const destinations = [
  NavDestination('Today', Icons.today_outlined, Icons.today, TestKeys.navToday),
  NavDestination(
    // P6b: the word "recipe" is retired from user-visible surfaces; the
    // domain name is template, the tab is My Meals.
    'My Meals',
    Icons.menu_book_outlined,
    Icons.menu_book,
    TestKeys.navRecipes,
  ),
  NavDestination(
    'Week',
    Icons.show_chart_outlined,
    Icons.show_chart,
    TestKeys.navWeek,
  ),
  NavDestination(
    'Settings',
    Icons.settings_outlined,
    Icons.settings,
    TestKeys.navSettings,
  ),
];

/// Responsive scaffold around the four branches.
///
/// Logging a meal has ONE entry point: the "+" on a day slot in Today, which
/// opens the composer sheet primed for that date and meal type. The old
/// duplicate doors — the Log tab, the "Log meal" FAB — are gone: three
/// buttons for one action read as noise, not flow (owner UI pass).
///
/// A [NavigationRail] from [railBreakpoint] up (web/desktop width), a
/// [NavigationBar] below it. Content is width-capped so lines of text do not
/// stretch across a wide browser window.
///
/// Built on `StatefulShellRoute.indexedStack`, which keeps each branch's state
/// (scroll position, search results, selected week) alive while another tab is
/// shown — a plain `ShellRoute` would throw it away on every switch.
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const railBreakpoint = 860.0;
  static const narrowContentWidth = 760.0;
  static const wideContentWidth = 1000.0;

  Widget _content(bool wide) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: wide ? wideContentWidth : narrowContentWidth,
      ),
      child: navigationShell,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= railBreakpoint;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: navigationShell.currentIndex,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: navigationShell.goBranch,
                  backgroundColor: scheme.surface,
                  destinations: [
                    for (final destination in destinations)
                      NavigationRailDestination(
                        icon: Icon(destination.icon),
                        selectedIcon: Icon(destination.selectedIcon),
                        label: Text(destination.label),
                      ),
                  ],
                ),
                VerticalDivider(width: 1, color: scheme.outlineVariant),
                Expanded(child: _content(wide)),
              ],
            )
          : _content(wide),
      bottomNavigationBar: wide
          ? null
          : DecoratedBox(
              // The bar has the page's colour in dark mode: draw its edge.
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: scheme.outlineVariant)),
              ),
              child: NavigationBar(
                selectedIndex: navigationShell.currentIndex,
                onDestinationSelected: navigationShell.goBranch,
                destinations: [
                  for (final destination in destinations)
                    NavigationDestination(
                      key: destination.key,
                      icon: Icon(destination.icon),
                      selectedIcon: Icon(destination.selectedIcon),
                      label: destination.label,
                    ),
                ],
              ),
            ),
    );
  }
}
