import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/features/registration/pending_approval_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';

void main() {
  Future<void> pumpPending(
    WidgetTester tester, {
    ApprovalPendingSource source = ApprovalPendingSource.unknown,
    Brightness brightness = Brightness.light,
  }) => pumpScreen(
    tester,
    PendingApprovalScreen(source: source),
    brightness: brightness,
  );

  group('ApprovalPendingSource.fromWire', () {
    test('parses the two known entry points', () {
      expect(
        ApprovalPendingSource.fromWire('register'),
        ApprovalPendingSource.register,
      );
      expect(
        ApprovalPendingSource.fromWire('login'),
        ApprovalPendingSource.login,
      );
    });

    test('falls back to unknown for absent or unexpected values', () {
      expect(
        ApprovalPendingSource.fromWire(null),
        ApprovalPendingSource.unknown,
      );
      expect(ApprovalPendingSource.fromWire(''), ApprovalPendingSource.unknown);
      expect(
        ApprovalPendingSource.fromWire('deep-link'),
        ApprovalPendingSource.unknown,
      );
    });
  });

  testWidgets('source=register says the registration request was received', (
    tester,
  ) async {
    await pumpPending(tester, source: ApprovalPendingSource.register);

    expect(find.byKey(TestKeys.pendingScreen), findsOneWidget);
    expect(find.text('Approval pending'), findsOneWidget);
    expect(
      find.text(
        'Your registration request was received. An administrator needs to '
        'approve your account before you can sign in.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('No action is needed from you right now.'),
      findsOneWidget,
    );
    expect(find.byKey(TestKeys.pendingBackToLogin), findsOneWidget);
  });

  testWidgets('source=login says the credentials were accepted', (
    tester,
  ) async {
    await pumpPending(tester, source: ApprovalPendingSource.login);

    expect(find.text('Approval pending'), findsOneWidget);
    expect(
      find.text(
        'Your username and password are correct. An administrator still needs '
        'to approve your account before you can sign in.',
      ),
      findsOneWidget,
    );
    // The registration wording is not reused for a login attempt.
    expect(find.textContaining('registration request'), findsNothing);
  });

  testWidgets('a deep link with no source shows the generic copy', (
    tester,
  ) async {
    await pumpPending(tester);

    expect(find.text('Approval pending'), findsOneWidget);
    expect(
      find.text(
        'Your account is waiting for an administrator to approve it. You can '
        'sign in once it has been approved.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Back to sign in returns to the login route', (tester) async {
    await pumpPending(tester, source: ApprovalPendingSource.register);

    await tapFinder(tester, find.byKey(TestKeys.pendingBackToLogin));

    expect(find.text('stub:/login'), findsOneWidget);
  });

  testWidgets('never promises email, success or verification', (tester) async {
    for (final source in ApprovalPendingSource.values) {
      await pumpPending(tester, source: source);

      expect(
        find.textContaining(
          RegExp(
            'email|verified|all set|confirmation|confirmed|confetti',
            caseSensitive: false,
          ),
        ),
        findsNothing,
        reason: 'pending copy must not imply email/success ($source)',
      );
      // No success-check or verified-badge artwork.
      expect(find.byIcon(Icons.check_circle), findsNothing);
      expect(find.byIcon(Icons.verified), findsNothing);
      expect(find.byIcon(Icons.mark_email_read), findsNothing);
    }
  });

  testWidgets('the decorative artwork is excluded from semantics', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpPending(tester, source: ApprovalPendingSource.register);

      // The hero is wrapped in ExcludeSemantics ...
      expect(
        find.ancestor(
          of: find.byType(SvgPicture),
          matching: find.byType(ExcludeSemantics),
        ),
        findsOneWidget,
      );
      // ... the picture itself is marked decorative ...
      final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(svg.excludeFromSemantics, isTrue);
      // ... and no image node reaches the accessibility tree.
      final imageNodes = _semanticsNodes(tester)
          .where((node) => node.getSemanticsData().flagsCollection.isImage)
          .toList();
      expect(imageNodes, isEmpty);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('renders in light and dark without throwing', (tester) async {
    for (final brightness in Brightness.values) {
      await pumpPending(
        tester,
        source: ApprovalPendingSource.login,
        brightness: brightness,
      );

      final context = tester.element(find.byKey(TestKeys.pendingScreen));
      expect(Theme.of(context).brightness, brightness);
      expect(find.text('Approval pending'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('reduced motion renders everything on the first frame', (
    tester,
  ) async {
    useReducedMotion(tester);
    await pumpPending(tester, source: ApprovalPendingSource.register);

    expect(find.text('Approval pending'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// Every node in the live semantics tree, in depth-first order.
List<SemanticsNode> _semanticsNodes(WidgetTester tester) {
  final root = tester
      .binding
      .renderViews
      .first
      .owner!
      .semanticsOwner!
      .rootSemanticsNode!;
  final nodes = <SemanticsNode>[];
  void walk(SemanticsNode node) {
    nodes.add(node);
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  walk(root);
  return nodes;
}
