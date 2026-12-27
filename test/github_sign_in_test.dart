import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:repo_updater/services/github_sign_in.dart';

const _code = SignInCode(
  userCode: 'WDJB-MJHT',
  deviceCode: 'dev',
  page: 'https://github.com/login/device',
  interval: Duration(seconds: 5),
  expiresIn: Duration(minutes: 15),
);

void main() {
  /// Answers each question with the next of [replies]; null drops the line.
  GitHubSignIn answering(List<Map<String, Object?>?> replies) {
    final left = [...replies];
    return GitHubSignIn(
      MockClient((_) async {
        final reply = left.removeAt(0);
        if (reply == null) throw ClientException('offline');
        return Response(jsonEncode(reply), 200);
      }),
      'id',
    );
  }

  test('start asks for a code with no scope', () async {
    late Request sent;
    final signIn = GitHubSignIn(
      MockClient((r) async {
        sent = r;
        return Response(
          jsonEncode({
            'user_code': 'WDJB-MJHT',
            'device_code': 'dev',
            'verification_uri': 'https://github.com/login/device',
            'interval': 7,
            'expires_in': 900,
          }),
          200,
        );
      }),
      'id',
    );
    final code = await signIn.start();
    expect(code.userCode, 'WDJB-MJHT');
    expect(code.interval, const Duration(seconds: 7));
    expect(sent.bodyFields, {'client_id': 'id'});
  });

  test('a refused start says so', () {
    expect(
      answering([
        {'error': 'device_flow_disabled'},
      ]).start(),
      throwsA(isA<SignInFailure>()),
    );
  });

  // Widget tests, for their clock.
  testWidgets('waits through pending, slow_down and a lost connection', (
    tester,
  ) async {
    String? token;
    unawaited(
      answering([
        {'error': 'authorization_pending'},
        {'error': 'slow_down'},
        null,
        {'access_token': 't0k'},
      ]).waitForToken(_code, cancelled: () => false).then((t) => token = t),
    );
    // 5 + 5, then 10 + 10 after being told to slow down.
    for (var i = 0; i < 29; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(token, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(token, 't0k');
  });

  testWidgets('stops asking once cancelled', (tester) async {
    var done = false;
    unawaited(
      answering(
        [],
      ).waitForToken(_code, cancelled: () => true).then((_) => done = true),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(done, isTrue);
  });

  for (final error in ['access_denied', 'expired_token', 'bad_client']) {
    testWidgets('$error ends the wait', (tester) async {
      final wait = expectLater(
        answering([
          {'error': error},
        ]).waitForToken(_code, cancelled: () => false),
        throwsA(isA<SignInFailure>()),
      );
      await tester.pump(const Duration(seconds: 5));
      await wait;
    });
  }
}
