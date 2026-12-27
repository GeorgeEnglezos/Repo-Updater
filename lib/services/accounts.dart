import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/project.dart';
import 'hosts.dart';

/// A sign-in on one host.
class Account {
  const Account(this.token, this.login, {this.expired = false});

  final String token;

  /// The host refused the token. Kept across runs, so a dead token isn't
  /// tried and announced again by every background check.
  final bool expired;

  /// The name the host knows the token's owner by.
  final String login;
}

/// Keeps accounts in the system's keychain, never in library.json. Nothing
/// here throws: a keychain that fails reads as signed out, and a write that
/// fails answers false.
class AccountStore {
  const AccountStore();

  // The data protection keychain needs a signing team, which the app has no
  // use for otherwise.
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static String _key(Host host) => 'account-${host.name}';

  Future<Map<Host, Account>> load() async {
    final accounts = <Host, Account>{};
    for (final host in Host.values) {
      try {
        final raw = await _storage.read(key: _key(host));
        if (raw == null) continue;
        final j = jsonDecode(raw) as Map<String, Object?>;
        accounts[host] = Account(
          j['token']! as String,
          j['login']! as String,
          expired: j['expired'] == true,
        );
      } on Object {
        continue;
      }
    }
    return accounts;
  }

  Future<bool> save(Host host, Account account) async {
    try {
      await _storage.write(
        key: _key(host),
        value: jsonEncode({
          'token': account.token,
          'login': account.login,
          'expired': account.expired,
        }),
      );
      return true;
    } on Object {
      return false;
    }
  }

  Future<bool> remove(Host host) async {
    try {
      await _storage.delete(key: _key(host));
      return true;
    } on Object {
      return false;
    }
  }
}

/// Who the app is signed in as on each host. Nothing here throws for a host
/// that has a sign-in: what goes wrong comes back as a message or goes to
/// [onProblem].
class Accounts extends ChangeNotifier {
  Accounts({
    this.store,
    this.checkToken,
    required this.onRejected,
    required this.onProblem,
  });

  /// Null in tests that do not need accounts.
  final AccountStore? store;

  /// Asks a host who a token belongs to.
  final Future<TokenCheck> Function(Host, String)? checkToken;

  /// A host refused the sign-in. Called once per host per run.
  final void Function(Host) onRejected;

  /// Something the user should read went wrong.
  final void Function(String) onProblem;

  final _byHost = <Host, Account>{};
  final _warned = <Host>{};

  Future<void> load() async => _byHost.addAll(await store?.load() ?? const {});

  /// A host refused the sign-in. Warns once per host per run, since each
  /// check would hit it again.
  void tokenRejected(Host host) {
    if (_warned.add(host)) onRejected(host);
  }

  /// A host refused [token]. It stays stored until a fix replaces it, but
  /// isn't sent again. A check still running may answer for a token that has
  /// since been replaced or removed, which changes nothing.
  void accountRejected(Host host, String token) {
    final account = _byHost[host];
    if (account == null || account.token != token || account.expired) return;
    final expired = Account(token, account.login, expired: true);
    _byHost[host] = expired;
    unawaited(store?.save(host, expired));
    tokenRejected(host);
    notifyListeners();
  }

  Account? of(Host host) => _byHost[host];

  /// The token to sign in to [host] with, if it has a working one.
  String? tokenFor(Host host) =>
      tokenExpired(host) ? null : _byHost[host]?.token;

  bool tokenExpired(Host host) => _byHost[host]?.expired ?? false;

  /// The hosts whose token was refused.
  List<Host> get expired => [
    for (final host in Host.values)
      if (tokenExpired(host)) host,
  ];

  /// Saves [token] once [host] accepts it. Returns what went wrong, or null.
  Future<String?> connect(Host host, String token) async {
    final check = await checkToken?.call(host, token);
    final login = check?.login;
    if (login == null) {
      final error = check?.error;
      return error?.kind == HostErrorKind.unauthorized
          ? '${hostName(host)} refused this token.'
          : "Couldn't check the token. "
                "${error?.plain ?? 'Check your connection, then try again.'}";
    }
    final account = Account(token, login);
    if (!await (store?.save(host, account) ?? Future.value(true))) {
      return "Couldn't save the token in this device's keychain.";
    }
    _byHost[host] = account;
    _warned.remove(host);
    notifyListeners();
    return null;
  }

  Future<void> disconnect(Host host) async {
    if (!await (store?.remove(host) ?? Future.value(true))) {
      return onProblem(
        "Couldn't remove the ${hostName(host)} token from this device.",
      );
    }
    _byHost.remove(host);
    notifyListeners();
  }
}
