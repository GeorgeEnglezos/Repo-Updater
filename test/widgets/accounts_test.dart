import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/github_sign_in.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/accounts.dart';
import 'package:repo_updater/widgets/github_code_dialog.dart';

import '../fixtures.dart';

void main() {
  AppState make(TokenCheck answer) => AppState(
    checkerFor: (_) => throw UnimplementedError(),
    checkToken: (_, _) async => answer,
  );

  Future<void> pump(WidgetTester tester, AppState state) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (_, _) => AccountsSection(state: state),
          ),
        ),
      ),
    );
  }

  Finder rowButton(String label) => find.widgetWithText(OutlinedButton, label);

  Future<void> connect(WidgetTester tester, String token) async {
    await tester.tap(rowButton('Connect').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), token);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('every host starts not connected', (tester) async {
    await pump(tester, make((login: 'me', error: null)));
    // Self-hosted servers have no sign-in, so no row.
    expect(find.text('Not connected'), findsNWidgets(Host.values.length - 1));
    expect(find.text('Forgejo'), findsNothing);
    expect(find.text('Stored securely on this device only.'), findsOneWidget);
  });

  testWidgets('connecting closes the dialog and names the account', (
    tester,
  ) async {
    final state = make((login: 'me', error: null));
    await pump(tester, state);
    await connect(tester, '  t0k  ');

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('@me, token ok'), findsOneWidget);
    expect(state.accounts.tokenFor(Host.github), 't0k');
  });

  testWidgets('above a phone keyboard the buttons stay clear of the field', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    addTearDown(tester.view.reset);
    await pump(tester, make((login: 'me', error: null)));
    await tester.tap(rowButton('Connect').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.widgetWithText(FilledButton, 'Connect')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(TextField)).dy),
    );
  });

  testWidgets('Connect waits for a token', (tester) async {
    await pump(tester, make((login: 'me', error: null)));
    await tester.tap(rowButton('Connect').first);
    await tester.pumpAndSettle();

    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Connect'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a refused token stays in the dialog with the reason', (
    tester,
  ) async {
    final state = make((
      login: null,
      error: const HostError(HostErrorKind.unauthorized, 'access denied'),
    ));
    await pump(tester, state);
    await connect(tester, 'bad');

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('GitHub refused this token.'), findsOneWidget);
    expect(state.accounts.of(Host.github), isNull);
  });

  testWidgets('with no connection the whole reason shows, in plain words', (
    tester,
  ) async {
    const error = HostError(HostErrorKind.network, "Failed host lookup: 'x'");
    await pump(tester, make((login: null, error: error)));
    await connect(tester, 'any');

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.decoration!.errorText, contains(error.plain));
    expect(field.decoration!.errorText, isNot(contains('host lookup')));
    expect(field.decoration!.errorMaxLines, greaterThan(1));
  });

  testWidgets('the dialog can not be left while a token is being checked', (
    tester,
  ) async {
    final answer = Completer<TokenCheck>();
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      checkToken: (_, _) => answer.future,
    );
    await pump(tester, state);
    await connect(tester, 't0k');

    expect(find.text('Checking...'), findsOneWidget);
    final cancel = tester.widget<OutlinedButton>(rowButton('Cancel'));
    expect(cancel.onPressed, isNull);
    await tester.tapAt(Offset.zero);
    await tester.pump();
    expect(find.byType(AlertDialog), findsOneWidget);

    answer.complete((login: 'me', error: null));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('disconnecting asks first', (tester) async {
    final state = make((login: 'me', error: null));
    await pump(tester, state);
    await connect(tester, 't0k');

    await tester.tap(rowButton('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(rowButton('Cancel'));
    await tester.pumpAndSettle();
    expect(state.accounts.of(Host.github), isNotNull);

    await tester.tap(rowButton('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(rowButton('Disconnect').last);
    await tester.pumpAndSettle();
    expect(state.accounts.of(Host.github), isNull);
  });

  testWidgets(
    'an expired token shows the banner, and Reconnect reopens the dialog',
    (tester) async {
      final state = make((login: 'me', error: null));
      await pump(tester, state);
      await connect(tester, 'old');

      state.accounts.accountRejected(Host.github, 'old');
      await tester.pump();
      expect(find.text('@me, token expired'), findsOneWidget);
      expect(find.textContaining('Checks continue signed out'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Reconnect'));
      await tester.pumpAndSettle();
      expect(find.text('Connect GitHub'), findsOneWidget);
    },
  );

  testWidgets('on a phone an expired account keeps the width for its text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = make((login: 'someone-with-a-name', error: null));
    await pump(tester, state);
    await connect(tester, 'old');
    state.accounts.accountRejected(Host.github, 'old');
    await tester.pump();

    final login = tester.getRect(
      find.text('@someone-with-a-name, token expired'),
    );
    for (final button in ['Reconnect', 'Disconnect']) {
      expect(tester.getRect(rowButton(button)).top, greaterThan(login.bottom));
    }
  });

  group('anonymous GitHub quota', () {
    final reset = fixedNow.add(const Duration(minutes: 40));

    Future<AppState> checked(Map<String, HostError> fail) async {
      final state = stateWith(
        host: FakeHost({}, fail: fail),
        data: LibraryData(projects: [fixtureProject('alpha')]),
        clock: () => fixedNow,
        checkToken: (_, _) async => (login: 'me', error: null),
      );
      await state.checkAll(announce: false);
      return state;
    }

    String line() {
      final at = reset.toLocal();
      return "Anonymous: GitHub's limit of 60 requests an hour is used up. "
          'Resets at ${const DefaultMaterialLocalizations().formatTimeOfDay(TimeOfDay.fromDateTime(at))}.';
    }

    testWidgets('a used-up limit shows the reset and a filled Connect', (
      tester,
    ) async {
      final state = await checked({
        'alpha': HostError(
          HostErrorKind.rateLimited,
          'rate limit reached',
          resetAt: reset,
        ),
      });
      await pump(tester, state);
      expect(find.text(line()), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 't0k');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect').last);
      await tester.pumpAndSettle();
      expect(state.accounts.tokenFor(Host.github), 't0k');
      expect(find.text(line()), findsNothing);
    });

    testWidgets('no rate limit keeps the row as it was', (tester) async {
      final state = await checked({
        'alpha': const HostError(HostErrorKind.notFound, 'gone'),
      });
      await pump(tester, state);
      expect(find.textContaining('Anonymous:'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Connect'), findsNothing);
    });
  });

  group('GitHub with a code', () {
    /// GitHub approves at the first question.
    AppState withCode({Future<TokenCheck>? answer}) => AppState(
      checkerFor: (_) => throw UnimplementedError(),
      checkToken: (_, _) async => await answer ?? (login: 'me', error: null),
      githubSignIn: GitHubSignIn(
        MockClient(
          (r) async => Response(
            jsonEncode(
              r.url.path.endsWith('code')
                  ? {
                      'user_code': 'WDJB-MJHT',
                      'device_code': 'dev',
                      'verification_uri': 'https://github.com/login/device',
                    }
                  : {'access_token': 't0k'},
            ),
            200,
          ),
        ),
        'id',
      ),
    );

    for (final size in [const Size(360, 740), const Size(1000, 800)]) {
      testWidgets('shows it, and connects once approved, at $size', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final state = withCode();
        await pump(tester, state);
        await tester.tap(rowButton('Connect').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('WDJB-MJHT'), findsOneWidget);
        expect(
          find.text('Waiting for your approval on GitHub...'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(GitHubCodeDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(state.accounts.tokenFor(Host.github), 't0k');
      });
    }

    testWidgets('once approved it is too late to cancel', (tester) async {
      final answer = Completer<TokenCheck>();
      await pump(tester, withCode(answer: answer.future));
      await tester.tap(rowButton('Connect').first);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(find.text('Approved. Connecting...'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(GitHubCodeDialog), findsOneWidget);
      answer.complete((
        login: null,
        error: const HostError(HostErrorKind.network, 'no connection'),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text('Get a new code'), findsOneWidget);
      expect(find.text('WDJB-MJHT'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(GitHubCodeDialog), findsNothing);
    });

    testWidgets('an approval leaves a dialog on top of it open', (
      tester,
    ) async {
      await pump(tester, withCode());
      await tester.tap(rowButton('Connect').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(GitHubCodeDialog)),
          builder: (_) => const AlertDialog(title: Text('Install?')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(GitHubCodeDialog), findsNothing);
      expect(find.text('Install?'), findsOneWidget);
    });

    testWidgets('a token still works, for private projects', (tester) async {
      await pump(tester, withCode());
      await tester.tap(rowButton('Connect').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.textContaining('Use a token'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(GitHubCodeDialog), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });
  });
}
