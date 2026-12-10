import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/widgets/pager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpPager(
    WidgetTester tester, {
    required int page,
    required int total,
    required int limit,
    ValueChanged<int>? onPageChanged,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Pager(
          page: page,
          total: total,
          limit: limit,
          onPageChanged: onPageChanged ?? (_) {},
        ),
      ),
    ),
  );

  testWidgets('disables Next when total == page * limit', (tester) async {
    await pumpPager(tester, page: 2, total: 40, limit: 20);

    final next = tester.widget<IconButton>(find.byKey(TestKeys.adminPageNext));
    expect(next.onPressed, isNull);

    final prev = tester.widget<IconButton>(find.byKey(TestKeys.adminPagePrev));
    expect(prev.onPressed, isNotNull);
  });

  testWidgets('enables Next while another page remains', (tester) async {
    var requested = 0;
    await pumpPager(
      tester,
      page: 2,
      total: 41,
      limit: 20,
      onPageChanged: (page) => requested = page,
    );

    final next = tester.widget<IconButton>(find.byKey(TestKeys.adminPageNext));
    expect(next.onPressed, isNotNull);

    await tester.tap(find.byKey(TestKeys.adminPageNext));
    expect(requested, 3);
  });
}
