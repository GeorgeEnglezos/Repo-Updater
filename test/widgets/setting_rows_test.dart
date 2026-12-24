import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/setting_rows.dart';

void main() {
  Future<void> pump(WidgetTester tester, double width, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );
  }

  const row = SettingRow(label: 'Label', control: Text('Control'));
  double labelTop(WidgetTester tester) =>
      tester.getTopLeft(find.text('Label')).dy;
  double controlTop(WidgetTester tester) =>
      tester.getTopLeft(find.text('Control')).dy;

  testWidgets('a row keeps its control beside the text when there is room', (
    tester,
  ) async {
    await pump(tester, 700, row);
    expect(controlTop(tester), labelTop(tester));
  });

  testWidgets('a narrow row puts its control under the text', (tester) async {
    await pump(tester, 360, row);
    expect(controlTop(tester), greaterThan(labelTop(tester)));
  });

  testWidgets('a stacked row stays stacked at any width', (tester) async {
    await pump(
      tester,
      700,
      const SettingRow(label: 'Label', control: Text('Control'), stacked: true),
    );
    expect(controlTop(tester), greaterThan(labelTop(tester)));
  });

  testWidgets('a card draws a line only between rows', (tester) async {
    await pump(tester, 700, const SettingsCard(children: [row, row, row]));
    expect(find.byType(Divider), findsNWidgets(2));
  });

  testWidgets('a row names its control for screen readers', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(
      tester,
      700,
      const SettingRow(label: 'From', control: SizedBox(width: 10, height: 10)),
    );
    // Once: the visible text is left out, since the control carries it.
    expect(find.bySemanticsLabel('From'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a choice reports the option picked', (tester) async {
    int? picked;
    await pump(
      tester,
      700,
      SettingChoice<int>(
        options: const {1: 'One', 2: 'Two'},
        value: 1,
        onChanged: (v) => picked = v,
      ),
    );
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Two').last);
    await tester.pumpAndSettle();
    expect(picked, 2);
  });

  testWidgets('the last ticked platform stays ticked', (tester) async {
    List<String>? changed;
    await pump(
      tester,
      800,
      PlatformChecks(chosen: const ['windows'], onChanged: (c) => changed = c),
    );
    final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    final ticked = boxes.where((b) => b.value!).toList();
    expect(ticked.single.onChanged, isNull);

    await tester.tap(find.byWidget(boxes.firstWhere((b) => !b.value!)));
    expect(changed, hasLength(2));
    expect(changed, contains('windows'));
  });

  group('theme switch', () {
    /// Pumped at the width the settings sidebar gives it, holding its own
    /// pick the way the settings do.
    Future<List<bool>> pumpSwitch(WidgetTester tester) async {
      final picked = <bool>[];
      var dark = false;
      await pump(
        tester,
        184,
        StatefulBuilder(
          builder: (context, setState) => ThemeSwitch(
            dark: dark,
            onChanged: (v) => setState(() => picked.add(dark = v)),
          ),
        ),
      );
      return picked;
    }

    double outline(WidgetTester tester) {
      final box = tester.widget<Container>(
        find.descendant(
          of: find.byType(ThemeSwitch),
          matching: find.byType(Container),
        ),
      );
      return ((box.decoration! as BoxDecoration).border! as Border).top.width;
    }

    testWidgets('a click on either side flips the theme', (tester) async {
      final picked = await pumpSwitch(tester);
      await tester.tap(find.text('Light'));
      await tester.pump();
      await tester.tap(find.text('Light'));
      await tester.pump();
      await tester.tap(find.text('Dark'));
      expect(picked, [true, false, true]);
    });

    testWidgets('it is as wide as its slot and as tall as a page tile', (
      tester,
    ) async {
      await pump(
        tester,
        184,
        Column(
          children: [
            ThemeSwitch(dark: false, onChanged: (_) {}),
            const ListTile(title: Text('Accounts')),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
      final size = tester.getSize(find.byType(ThemeSwitch));
      expect(size.width, 184);
      expect(size.height, tester.getSize(find.byType(ListTile)).height);
      expect(
        tester.getCenter(find.text('Light')).dy,
        tester.getCenter(find.byType(ThemeSwitch)).dy,
      );
    });

    testWidgets('Tab rings it and Enter or Space flips it', (tester) async {
      final picked = await pumpSwitch(tester);
      final rest = outline(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(outline(tester), greaterThan(rest));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(picked, [true, false]);
    });

    testWidgets('screen readers hear one switch and whether it is on', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpSwitch(tester);
      expect(
        tester.getSemantics(find.byType(ThemeSwitch)),
        isSemantics(
          label: 'Dark theme',
          hasToggledState: true,
          isToggled: false,
          isFocusable: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });
  });
}
