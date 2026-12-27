import 'dart:convert';

import 'package:http/http.dart' as http;

/// Repo Updater's OAuth app on GitHub. Not a secret: the code sign-in has
/// none. While empty, connecting GitHub asks for a token instead.
const githubClientId = '';

/// What the user types on GitHub, and what the app asks about it.
class SignInCode {
  const SignInCode({
    required this.userCode,
    required this.deviceCode,
    required this.page,
    required this.interval,
    required this.expiresIn,
  });

  final String userCode;
  final String deviceCode;

  /// Where the user enters [userCode].
  final String page;

  /// The least time between two questions.
  final Duration interval;
  final Duration expiresIn;
}

/// The sign-in didn't work. [message] is for the user.
class SignInFailure implements Exception {
  const SignInFailure(this.message);
  final String message;
}

/// Signs in to GitHub without a token to copy: GitHub gives a short code, the
/// user approves it on GitHub, and the app is handed a token. It asks for no
/// scope, so the token reads public projects only.
class GitHubSignIn {
  const GitHubSignIn(this._client, this._clientId);

  final http.Client _client;
  final String _clientId;

  Future<SignInCode> start() async {
    final Map<String, Object?> json;
    try {
      json = await _post('device/code', {});
      return SignInCode(
        userCode: json['user_code']! as String,
        deviceCode: json['device_code']! as String,
        page: json['verification_uri']! as String,
        interval: Duration(seconds: json['interval'] as int? ?? 5),
        expiresIn: Duration(seconds: json['expires_in'] as int? ?? 900),
      );
    } on Object {
      throw const SignInFailure(
        "Couldn't get a code from GitHub. Check your connection and try "
        'again.',
      );
    }
  }

  /// The token once the user has approved [code], or null once [cancelled].
  Future<String?> waitForToken(
    SignInCode code, {
    required bool Function() cancelled,
  }) async {
    var interval = code.interval;
    var waited = Duration.zero;
    while (waited < code.expiresIn) {
      await Future<void>.delayed(interval);
      waited += interval;
      if (cancelled()) return null;
      final Map<String, Object?> json;
      try {
        json = await _post('oauth/access_token', {
          'device_code': code.deviceCode,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        });
      } on Object {
        // The connection may drop while the browser is in front.
        continue;
      }
      if (json['access_token'] case final String token) return token;
      switch (json['error']) {
        case 'authorization_pending':
          break;
        case 'slow_down':
          interval += const Duration(seconds: 5);
        case 'access_denied':
          throw const SignInFailure('The sign-in was cancelled on GitHub.');
        case 'expired_token':
          throw _expired;
        default:
          throw const SignInFailure("GitHub didn't accept the sign-in.");
      }
    }
    throw _expired;
  }

  static const _expired = SignInFailure('The code ran out. Get a new one.');

  Future<Map<String, Object?>> _post(
    String path,
    Map<String, String> fields,
  ) async {
    final res = await _client
        .post(
          Uri.parse('https://github.com/login/$path'),
          headers: const {'Accept': 'application/json'},
          body: {'client_id': _clientId, ...fields},
        )
        .timeout(const Duration(seconds: 20));
    return jsonDecode(res.body) as Map<String, Object?>;
  }
}
