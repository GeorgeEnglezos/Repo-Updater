import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/accounts.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';

void main() {
  const store = AccountStore();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('a saved account comes back, and removing it forgets it', () async {
    expect(await store.save(Host.gitlab, const Account('t0k', 'me')), isTrue);

    final loaded = await store.load();
    expect(loaded.keys, [Host.gitlab]);
    expect(loaded[Host.gitlab]?.token, 't0k');
    expect(loaded[Host.gitlab]?.login, 'me');

    await store.remove(Host.gitlab);
    expect(await store.load(), isEmpty);
  });

  test('an unreadable entry reads as signed out', () async {
    FlutterSecureStorage.setMockInitialValues({'account-github': 'not json'});
    expect(await store.load(), isEmpty);
  });

  group('AppState', () {
    AppState make({TokenCheck? answer}) => AppState(
      checkerFor: (_) => throw UnimplementedError(),
      accountStore: store,
      checkToken: (_, _) async => answer ?? (login: 'me', error: null),
    );

    test('a good token is saved and survives a restart', () async {
      final state = make();
      expect(await state.accounts.connect(Host.github, 't0k'), isNull);
      expect(state.accounts.tokenFor(Host.github), 't0k');

      final restarted = make();
      await restarted.load();
      expect(restarted.accounts.of(Host.github)?.login, 'me');
      expect(restarted.accounts.tokenFor(Host.github), 't0k');
    });

    test('a refused token says so and saves nothing', () async {
      final state = make(
        answer: (
          login: null,
          error: const HostError(HostErrorKind.unauthorized, 'access denied'),
        ),
      );
      expect(
        await state.accounts.connect(Host.gitlab, 'bad'),
        contains('refused'),
      );
      expect(state.accounts.of(Host.gitlab), isNull);
      expect(await store.load(), isEmpty);
    });

    test('a token that can not be checked gives the reason', () async {
      const error = HostError(HostErrorKind.network, 'network error: down');
      final state = make(answer: (login: null, error: error));
      // In plain words: the raw text is too long and technical for the field.
      expect(
        await state.accounts.connect(Host.github, 't'),
        contains(error.plain),
      );
    });

    test('a rejected token stops being sent until it is fixed', () async {
      final state = make();
      await state.accounts.connect(Host.github, 'old');

      state.accounts.accountRejected(Host.github, 'old');
      expect(state.accounts.tokenFor(Host.github), isNull);
      expect(state.accounts.expired, [Host.github]);
      expect(state.accounts.of(Host.github), isNotNull);

      await state.accounts.connect(Host.github, 'new');
      expect(state.accounts.tokenFor(Host.github), 'new');
      expect(state.accounts.expired, isEmpty);
    });

    test('an expired token stays expired after a restart', () async {
      final state = make();
      await state.accounts.connect(Host.github, 'old');
      state.accounts.accountRejected(Host.github, 'old');
      await pumpEventQueue();

      final restarted = make();
      await restarted.load();
      expect(restarted.accounts.expired, [Host.github]);
      expect(restarted.accounts.tokenFor(Host.github), isNull);
    });

    test('a late answer about an old token changes nothing', () async {
      final state = make();
      await state.accounts.connect(Host.github, 'new');
      state.accounts.accountRejected(Host.github, 'old');
      expect(state.accounts.tokenFor(Host.github), 'new');

      await state.accounts.disconnect(Host.github);
      state.accounts.accountRejected(Host.github, 'new');
      expect(state.accounts.expired, isEmpty);
    });

    test('disconnecting forgets the account here and on the device', () async {
      final state = make();
      await state.accounts.connect(Host.codeberg, 't');
      state.accounts.accountRejected(Host.codeberg, 't');

      await state.accounts.disconnect(Host.codeberg);
      expect(state.accounts.of(Host.codeberg), isNull);
      expect(state.accounts.expired, isEmpty);
      expect(await store.load(), isEmpty);
    });
  });
}
