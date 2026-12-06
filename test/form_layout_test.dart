import 'package:ez_pos/core/theme/app_theme.dart';
import 'package:ez_pos/core/widgets/layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A Scaffold offers its bottom bar the whole screen height. The save bar used to grow to that height and cover the
  // form, so only the save button showed, at the top of a blank page.
  testWidgets('form scaffold keeps the form visible and the save bar only as tall as its button', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.7;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: FormScaffold(
        title: 'New customer',
        saveLabel: 'Add customer',
        onSave: () {},
        children: const [TextField(key: Key('name'), decoration: InputDecoration(labelText: 'Full name'))],
      ),
    ));

    expect(find.byKey(const Key('name')), findsOneWidget);
    expect(find.text('Full name'), findsOneWidget);
    expect(find.text('Add customer'), findsOneWidget);

    final screenHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final saveTop = tester.getTopLeft(find.text('Add customer')).dy;
    final fieldTop = tester.getTopLeft(find.byKey(const Key('name'))).dy;
    expect(saveTop, greaterThan(screenHeight / 2), reason: 'the save button sits near the bottom of the screen');
    expect(fieldTop, lessThan(saveTop), reason: 'the form sits above the save button');
  });
}
