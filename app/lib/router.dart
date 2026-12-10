import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth/auth_provider.dart';
import 'domain/models/recipe.dart';
import 'features/admin/admin_screen.dart';
import 'features/log_meal/log_meal_screen.dart';
import 'features/login/login_screen.dart';
import 'features/recipes/recipe_editor_screen.dart';
import 'features/recipes/recipes_screen.dart';
import 'features/settings/goals_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/today/today_screen.dart';
import 'features/tokens/tokens_screen.dart';
import 'features/trends/trends_screen.dart';
import 'shell.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();

/// Bumped when the session flips so [GoRouter] re-runs its redirect without
/// being rebuilt (rebuilding would drop the whole navigation stack).
final routerRefreshProvider = Provider<ValueNotifier<int>>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);
  return refresh;
});

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ref.watch(routerRefreshProvider);

  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: '/today',
    refreshListenable: refresh,
    redirect: (context, state) {
      final loggedIn = ref.read(isLoggedInProvider);
      final onLogin = state.matchedLocation == '/login';
      if (!loggedIn && !onLogin) return '/login';
      if (loggedIn && onLogin) return '/today';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: '/goals',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const GoalsScreen(),
      ),
      GoRoute(
        path: '/tokens',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const TokensScreen(),
      ),
      GoRoute(
        path: '/admin',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const AdminScreen(),
        routes: [
          GoRoute(
            path: 'recipes/new',
            parentNavigatorKey: _rootNavigatorKey,
            builder: (_, _) => const RecipeEditorScreen(adminGlobal: true),
          ),
          GoRoute(
            path: 'recipes/:id',
            parentNavigatorKey: _rootNavigatorKey,
            builder: (_, state) {
              final rawId = state.pathParameters['id'];
              final id = int.tryParse(rawId ?? '');
              final extra = state.extra is Recipe
                  ? state.extra as Recipe
                  : null;
              return RecipeEditorScreen(
                adminGlobal: true,
                recipeId: id,
                invalidId: rawId != null && id == null,
                // Trust the path id over a stale `extra`: a deep link/reload
                // arrives with no extra and must still edit the right row.
                initialRecipe: extra?.id == id ? extra : null,
              );
            },
          ),
        ],
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            AppShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/today',
                builder: (_, state) =>
                    TodayScreen(initialDate: state.uri.queryParameters['date']),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/log', builder: (_, _) => const LogMealScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/recipes',
                builder: (_, _) => const RecipesScreen(),
                routes: [
                  GoRoute(
                    path: 'new',
                    builder: (_, _) => const RecipeEditorScreen(),
                  ),
                  GoRoute(
                    path: ':id',
                    builder: (_, state) {
                      final rawId = state.pathParameters['id'];
                      final id = int.tryParse(rawId ?? '');
                      return RecipeEditorScreen(
                        recipeId: id,
                        invalidId: rawId != null && id == null,
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/week', builder: (_, _) => const TrendsScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (_, _) => const SettingsScreen(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
