import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth/auth_provider.dart';
import 'domain/models/food.dart';
import 'domain/models/recipe.dart';
import 'features/admin/admin_screen.dart';
import 'features/consent/health_consent.dart';
import 'features/login/login_screen.dart';
import 'features/login/reset_password_screen.dart';
import 'features/onboarding/gate_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/onboarding/profile_provider.dart';
import 'features/recipes/recipe_editor_screen.dart';
import 'features/recipes/recipes_screen.dart';
import 'features/recipes/template_composer_screen.dart';
import 'features/registration/confirm_email_screen.dart';
import 'features/registration/pending_approval_screen.dart';
import 'features/registration/registration_screen.dart';
import 'features/scan/barcode_miss_screen.dart';
import 'features/scan/review_product_screen.dart';
import 'features/scan/scan_context_lost_screen.dart';
import 'features/scan/scan_screen.dart';
import 'features/settings/appearance_screen.dart';
import 'features/settings/goals_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/today/today_screen.dart';
import 'features/tokens/tokens_screen.dart';
import 'features/trends/trends_screen.dart';
import 'shell.dart';
import 'widgets/page_frame.dart';

final _rootNavigatorKey = GlobalKey<NavigatorState>();

/// The first location, overridden by the widget harness to exercise deep links.
final routerInitialLocationProvider = Provider<String>((ref) => '/today');

/// A local path is safe to send `from` only when it cannot bounce the user back
/// into the auth/gate surfaces. External URLs are never accepted.
String sanitizeFrom(String? raw, {String fallback = '/today'}) {
  if (raw == null || raw.isEmpty) return fallback;
  if (!raw.startsWith('/') || raw.startsWith('//')) return fallback;
  final path = raw.split('?').first;
  if (_isAuthSurface(path) ||
      path == '/gate' ||
      path == '/onboarding' ||
      path.startsWith('/gate/') ||
      path.startsWith('/onboarding/')) {
    return fallback;
  }
  return raw;
}

/// The screens a signed-out user is allowed on — and the ones a signed-in user
/// must be sent off (`/today`), so a redirect can never loop.
bool _isAuthSurface(String path) =>
    path == '/login' ||
    path == '/register' ||
    path == '/registration' ||
    path.startsWith('/login/') ||
    path.startsWith('/register/') ||
    path.startsWith('/registration/');

/// Bumped when the session flips so [GoRouter] re-runs its redirect without
/// being rebuilt (rebuilding would drop the whole navigation stack).
final routerRefreshProvider = Provider<ValueNotifier<int>>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);
  return refresh;
});

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ref.watch(routerRefreshProvider);
  final initialLocation = ref.watch(routerInitialLocationProvider);

  return GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: initialLocation,
    refreshListenable: refresh,
    redirect: (context, state) {
      final loggedIn = ref.read(isLoggedInProvider);
      final location = state.matchedLocation;
      final onAuth = _isAuthSurface(location);
      final onGate = location == '/gate';
      final onOnboarding = location == '/onboarding';

      if (!loggedIn) {
        // Signing in, registering, and waiting for approval are all reachable
        // without a session; everything else is not.
        if (!onAuth) return '/login';
        return null;
      }
      // A live session never needs the auth surfaces; sending it to /today is
      // also what stops these public routes from looping the redirect.
      if (onAuth) return '/today';

      final profile = ref.read(profileProvider);
      final status = profile.status;
      final required = profile.required;
      final from = sanitizeFrom(state.uri.queryParameters['from']);
      // Where a gate/onboarding detour should return to. When already on the
      // gate/onboarding, keep the `from` it came with instead of nesting.
      String currentFrom() =>
          (onGate || onOnboarding) ? from : sanitizeFrom(state.uri.toString());

      final editing = state.uri.queryParameters['edit'] == '1';
      // The operator's ONBOARDING_REQUIRED switch (mirrored in the bundle)
      // disables the redirect, not the manual Update plan flow.
      if (!required) {
        if (onGate) return from;
        if (onOnboarding && !editing) return from;
        return null;
      }

      // Pending + offline must not enter a wizard that cannot save; keep the
      // connection-needed gate. A cached done is still allowed straight through.
      if (profile.offline && status != ProfileGateStatus.done) {
        if (!onGate) {
          return '/gate?from=${Uri.encodeQueryComponent(currentFrom())}';
        }
        return null;
      }

      // Unknown is not false: hold the user on the gate until the server
      // answers rather than dumping them into a wizard that cannot save.
      if ((status == ProfileGateStatus.unknown ||
              status == ProfileGateStatus.unavailable) &&
          !onGate) {
        return '/gate?from=${Uri.encodeQueryComponent(currentFrom())}';
      }
      if (status == ProfileGateStatus.pending && !onOnboarding) {
        return '/onboarding?from=${Uri.encodeQueryComponent(currentFrom())}';
      }
      if (status == ProfileGateStatus.done) {
        if (onGate) return from;
        if (onOnboarding && !editing) {
          return from;
        }
      }
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: '/login/reset',
        builder: (_, _) => const ResetPasswordScreen(),
      ),
      GoRoute(
        path: '/registration/confirm',
        builder: (_, _) => const ConfirmEmailScreen(),
      ),
      // Public: a signed-out user must be able to register (and wait for
      // approval) without a session. The password never travels in the URL;
      // only the username does, URL-encoded by `Uri`.
      GoRoute(path: '/register', builder: (_, _) => const RegistrationScreen()),
      GoRoute(
        path: '/registration/pending',
        builder: (_, state) => PendingApprovalScreen(
          source: ApprovalPendingSource.fromWire(
            state.uri.queryParameters['source'],
          ),
          username: state.uri.queryParameters['username'],
        ),
      ),
      GoRoute(
        path: '/gate',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, state) =>
            GateScreen(from: sanitizeFrom(state.uri.queryParameters['from'])),
      ),
      GoRoute(
        path: '/onboarding',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, state) => OnboardingScreen(
          from: state.uri.queryParameters['from'] == null
              ? null
              : sanitizeFrom(state.uri.queryParameters['from']),
          edit: state.uri.queryParameters['edit'] == '1',
        ),
      ),
      GoRoute(
        path: '/health-consent',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, state) => PageFrame(
          maxWidth: 560,
          child: HealthConsentScreen(
            from: sanitizeFrom(state.uri.queryParameters['from']),
          ),
        ),
      ),
      GoRoute(
        path: '/goals',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const PageFrame(child: GoalsScreen()),
      ),
      GoRoute(
        path: '/tokens',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const PageFrame(child: TokensScreen()),
      ),
      GoRoute(
        path: '/admin',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, _) => const PageFrame(
          child: AdminScreen(),
          maxWidth: AppShell.wideContentWidth,
        ),
        routes: [
          GoRoute(
            path: 'recipes/new',
            parentNavigatorKey: _rootNavigatorKey,
            builder: (_, _) => const PageFrame(child: RecipeEditorScreen()),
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
              return PageFrame(
                child: RecipeEditorScreen(
                  recipeId: id,
                  invalidId: rawId != null && id == null,
                  // Trust the path id over a stale `extra`: a deep link/reload
                  // arrives with no extra and must still edit the right row.
                  initialRecipe: extra?.id == id ? extra : null,
                ),
              );
            },
          ),
        ],
      ),
      // Scan journey (P3): root-level pushes so review/prefill sit above the
      // shell's bottom nav; extras are in-session (a payload-less deep link
      // lands on the honest "scan again" screen, never a broken card).
      GoRoute(
        path: '/scan',
        parentNavigatorKey: _rootNavigatorKey,
        // ?pick=1 (composer-initiated scan, P6b): a hit pops the Food instead
        // of opening the review card.
        builder: (_, state) => PageFrame(
          child: ScanScreen(pick: state.uri.queryParameters['pick'] == '1'),
        ),
      ),
      GoRoute(
        path: '/scan/review',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, state) {
          final extra = state.extra;
          return PageFrame(
            child: extra is Food
                ? ReviewProductScreen(food: extra)
                : const ScanContextLostScreen(),
          );
        },
      ),
      GoRoute(
        path: '/scan/manual',
        parentNavigatorKey: _rootNavigatorKey,
        builder: (_, state) {
          final extra = state.extra;
          return PageFrame(
            child: extra is ScanMissPayload
                ? BarcodeMissScreen(payload: extra)
                : const ScanContextLostScreen(),
          );
        },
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
              GoRoute(
                path: '/recipes',
                builder: (_, _) => const RecipesScreen(),
                routes: [
                  // P6b: the USER editor is the composer in its date-less
                  // template mode; the flat RecipeEditorScreen survives only
                  // under /admin (curated global templates).
                  GoRoute(
                    path: 'new',
                    builder: (_, _) => const TemplateComposerScreen(),
                  ),
                  GoRoute(
                    path: ':id',
                    builder: (_, state) {
                      final rawId = state.pathParameters['id'];
                      final id = int.tryParse(rawId ?? '');
                      return TemplateComposerScreen(
                        templateId: id,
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
                routes: [
                  GoRoute(
                    path: 'appearance',
                    builder: (_, _) => const AppearanceScreen(),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
