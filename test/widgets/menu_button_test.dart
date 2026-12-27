import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/menu_button.dart';
import 'package:repo_updater/widgets/status.dart';

import '../fixtures.dart';

void main() {
  Future<void> openMenu(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MenuAnchor(
            menuChildren: [
              const MenuFocus(),
              SubmenuButton(
                menuChildren: [
                  MenuItemButton(onPressed: () {}, child: const Text('inner')),
                ],
                child: const Text('more'),
              ),
              MenuItemButton(onPressed: () {}, child: const Text('item')),
            ],
            builder: (_, menu, _) =>
                TextButton(onPressed: menu.open, child: const Text('open')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('item'), findsOneWidget);
  }

  testWidgets('Back closes an open menu, not the page under it', (
    tester,
  ) async {
    await openMenu(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('item'), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('on a phone a menu that starts with a submenu keeps it shut', (
    tester,
  ) async {
    asAndroid();
    await openMenu(tester);
    expect(find.text('inner'), findsNothing);
  });

  testWidgets('a banner that wraps keeps its text off the border', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: InfoBanner(
              text: 'Notifications are off.',
              color: Colors.orange,
              action: TextButton(onPressed: () {}, child: const Text('Allow')),
            ),
          ),
        ),
      ),
    );
    final gap =
        tester.getTopLeft(find.text('Notifications are off.')).dy -
        tester.getTopLeft(find.byType(InfoBanner)).dy;
    final side =
        tester.getTopLeft(find.text('Notifications are off.')).dx -
        tester.getTopLeft(find.byType(InfoBanner)).dx;
    expect(gap, greaterThanOrEqualTo(side - 5));
  });
}
