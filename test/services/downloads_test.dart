import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/paused_download.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/downloads.dart';

import '../fixtures.dart';

const _url = 'https://dl/app.exe';
const _asset = Asset(fileName: 'app.exe', sizeBytes: 0, url: _url);

http.StreamedResponse _response(
  List<int> body, {
  int status = 200,
  int? length,
  Map<String, String> headers = const {},
}) => http.StreamedResponse(
  Stream.value(body),
  status,
  contentLength: length ?? body.length,
  headers: headers,
);

const _etag = {'etag': '"a"'};

/// What the real client returns: the address after any redirects.
class _Redirected extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _Redirected(this.url) : super(Stream.value([1]), 200);

  @override
  final Uri url;
}

/// MockClient rebuilds its responses, which would lose the address.
class _RedirectingClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      _Redirected(Uri.parse('http://dl/a'));
}

void main() {
  late Directory dir;
  late String target;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('downloads_test');
    target = p.join(dir.path, 'nested', 'app.exe');
  });
  tearDown(() => deleteWhenFree(dir));

  DownloadService service(MockClientStreamHandler handler) => DownloadService(
    newClient: () => MockClient.streaming(handler),
    retryWait: Duration.zero,
  );

  void start(
    DownloadService s, {
    String id = 'a',
    String tag = 'v2',
    Asset asset = _asset,
    String? file,
  }) => s.start(
    projectId: id,
    tag: tag,
    asset: asset,
    file: file ?? target,
    previousFile: null,
  );

  test('every redirect has to be https', () async {
    final asked = <String>[];
    DownloadService serve(String second) => DownloadService(
      retryWait: Duration.zero,
      newClient: () => MockClient.streaming((request, _) async {
        asked.add('${request.url}');
        return switch ('${request.url}') {
          _url => _response([], status: 302, headers: {'location': second}),
          'http://dl/hop' => _response(
            [],
            status: 302,
            headers: {'location': 'https://dl/end'},
          ),
          _ => _response([1, 2]),
        };
      }),
    );
    for (final (to, ok) in [('http://dl/hop', false), ('/end', true)]) {
      asked.clear();
      final s = serve(to);
      var saved = false;
      s.onFinished = (_) => saved = true;
      s.start(
        projectId: to,
        tag: 'v2',
        asset: _asset,
        file: p.join(dir.path, '${ok ? 'good' : 'bad'}.exe'),
        previousFile: null,
      );
      await until(() => saved || s.of(to)?.status == DownloadStatus.failed);
      expect(saved, ok, reason: to);
      expect(asked, ok ? [_url, 'https://dl/end'] : [_url]);
    }
  });

  test('a small text file follows the same rules, and stays small', () async {
    final asked = <String>[];
    final s = service((request, _) async {
      asked.add('${request.url}');
      return switch (request.url.path) {
        '/moved' => _response([], status: 302, headers: {'location': '/hash'}),
        '/plain' => _response(
          [],
          status: 302,
          headers: {'location': 'http://dl/hash'},
        ),
        '/hash' => _response('abc'.codeUnits),
        '/gone' => _response('abc'.codeUnits, status: 404),
        _ => _response(List.filled(1 << 20, 97)),
      };
    });

    expect(await s.readText('https://dl/moved'), 'abc');
    expect(await s.readText('https://dl/gone'), isNull);
    expect(await s.readText('https://dl/huge'), isNull);
    asked.clear();
    expect(await s.readText('http://dl/hash'), isNull);
    expect(await s.readText('https://dl/plain'), isNull);
    expect(asked, ['https://dl/plain'], reason: 'nothing over plain http');
  });

  test('a full disk is told apart from other file errors', () {
    FileSystemException failed(int? code) => FileSystemException(
      'write failed',
      target,
      code == null ? null : OSError('os text', code),
    );
    // ENOSPC on Linux and Android, ERROR_DISK_FULL on Windows.
    expect(isDiskFull(failed(28)), isTrue);
    expect(isDiskFull(failed(112)), isTrue);
    expect(isDiskFull(failed(5)), isFalse);
    expect(isDiskFull(failed(null)), isFalse);
  });

  test('saves the file under its final name, with no .part left', () async {
    final s = service((_, _) async => _response([1, 2, 3]));
    Download? finished;
    s.onFinished = (d) => finished = d;

    start(s);
    await until(() => finished != null);

    expect(File(target).readAsBytesSync(), [1, 2, 3]);
    expect(File('$target$partSuffix').existsSync(), isFalse);
    expect(s.of('a'), isNull);
  });

  test('a paused download continues from where it stopped', () async {
    final first = StreamController<List<int>>();
    final ranges = <String?>[];
    final validators = <String?>[];
    final s = service((request, _) async {
      ranges.add(request.headers['range']);
      validators.add(request.headers['if-range']);
      return ranges.length == 1
          ? http.StreamedResponse(
              first.stream,
              200,
              contentLength: 4,
              headers: _etag,
            )
          : _response(
              [3, 4],
              status: 206,
              headers: {'content-range': 'bytes 2-3/4'},
            );
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => ranges.length == 1);
    first.add([1, 2]);
    await until(() => s.of('a')!.progress.value == 0.5);
    s.pause('a');
    first.add([9]);
    await until(() => s.of('a')!.status == DownloadStatus.paused);

    s.resume('a');
    await until(() => done);

    expect(ranges, [null, 'bytes=2-']);
    expect(validators, [null, _etag['etag']]);
    expect(File(target).readAsBytesSync(), [1, 2, 3, 4]);
    await first.close();
  });

  test('a server that ignores Range restarts the file', () async {
    final first = StreamController<List<int>>();
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return calls == 1
          ? http.StreamedResponse(
              first.stream,
              200,
              contentLength: 4,
              headers: _etag,
            )
          : _response([1, 2, 3, 4]);
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => calls == 1);
    first.add([1, 2]);
    await until(() => s.of('a')!.progress.value == 0.5);
    first.addError(http.ClientException('dropped'));
    await until(() => done);

    expect(File(target).readAsBytesSync(), [1, 2, 3, 4]);
    await first.close();
  });

  test('a dropped connection retries, then fails with a reason', () async {
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      throw http.ClientException('dropped');
    });
    final failed = s.failures.first;

    start(s);
    final job = await failed;

    expect(calls, 4, reason: 'the first try and 3 retries');
    expect(job.status, DownloadStatus.failed);
    expect(job.error, isNotEmpty);
  });

  test('a drop after new bytes does not use up the retries', () async {
    var calls = 0;
    final s = service((_, _) async {
      final at = calls++;
      return at == 0
          ? _response([0], length: 10, headers: _etag)
          : _response(
              [at],
              status: 206,
              length: 10 - at,
              headers: {'content-range': 'bytes $at-9/10'},
            );
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => done || s.of('a')?.status == DownloadStatus.failed);

    expect(s.of('a')?.error, isNull);
    expect(File(target).readAsBytesSync(), [for (var i = 0; i < 10; i++) i]);
  });

  test('starting over is no progress until it passes the old mark', () async {
    var calls = 0;
    // Nothing identifies the file, so every try starts from zero.
    final s = service((_, _) async {
      calls++;
      return _response([1, 2], length: 10);
    });

    start(s);
    await until(() => s.of('a')?.status == DownloadStatus.failed);

    expect(calls, 4);
  });

  test('a file short of its length counts as a dropped connection', () async {
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return calls == 1
          ? _response([1], length: 2, headers: _etag)
          : _response(
              [2],
              status: 206,
              headers: {'content-range': 'bytes 1-1/2'},
            );
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => done);

    expect(File(target).readAsBytesSync(), [1, 2]);
  });

  test('with nothing to identify the file, a resume starts over', () async {
    final ranges = <String?>[];
    final s = service((request, _) async {
      ranges.add(request.headers['range']);
      return ranges.length == 1 ? _response([9], length: 2) : _response([1, 2]);
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => done);

    expect(ranges, [null, null]);
    expect(File(target).readAsBytesSync(), [1, 2]);
  });

  test('a tail from the wrong place restarts the file', () async {
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return switch (calls) {
        1 => _response([9], length: 2, headers: _etag),
        2 => _response(
          [8],
          status: 206,
          headers: {'content-range': 'bytes 5-5/6'},
        ),
        _ => _response([1, 2]),
      };
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => done);

    expect(File(target).readAsBytesSync(), [1, 2]);
  });

  test('a file already complete is placed, not fetched again', () async {
    final first = StreamController<List<int>>();
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return calls == 1
          ? http.StreamedResponse(
              first.stream,
              200,
              contentLength: 2,
              headers: _etag,
            )
          : _response([], status: 416, headers: {'content-range': 'bytes */2'});
    });
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await until(() => calls == 1);
    first.add([1, 2]);
    await until(() => s.of('a')!.progress.value == 1);
    s.pause('a');
    first.add([]);
    await until(() => s.of('a')!.status == DownloadStatus.paused);

    s.resume('a');
    await until(() => done);

    expect(calls, 2);
    expect(File(target).readAsBytesSync(), [1, 2]);
    await first.close();
  });

  test('a .part of another program with the same name is left alone', () async {
    final foreign = File('$target.part')
      ..createSync(recursive: true)
      ..writeAsStringSync('theirs');
    final s = service((_, _) async => _response([1]));
    var done = false;
    s.onFinished = (_) => done = true;
    start(s);
    await until(() => done);
    expect(foreign.readAsStringSync(), 'theirs');
  });

  test('a redirect to plain http is refused', () async {
    final s = DownloadService(newClient: _RedirectingClient.new);
    final failed = s.failures.first;

    start(s);
    await failed;

    expect(File(target).existsSync(), isFalse);
    expect(File('$target$partSuffix').existsSync(), isFalse);
  });

  test('lowering the limit below what is running queues new work', () async {
    final hold = Completer<void>();
    final s = service((_, _) async {
      await hold.future;
      return _response([1]);
    });
    var finished = 0;
    s.onFinished = (_) => finished++;

    start(s, id: 'a', file: p.join(dir.path, 'a'));
    start(s, id: 'b', file: p.join(dir.path, 'b'));
    await until(() => s.of('b')?.status == DownloadStatus.running);

    s.maxActive = 1;
    start(s, id: 'c', file: p.join(dir.path, 'c'));

    expect(s.of('c')!.status, DownloadStatus.queued);
    hold.complete();
    await until(() => finished == 3);
  });

  test('two projects cannot save to the same file at once', () async {
    final hold = Completer<void>();
    final s = service((_, _) async {
      await hold.future;
      return _response([1]);
    });
    final failed = s.failures.first;
    var done = false;
    s.onFinished = (_) => done = true;

    start(s, id: 'a');
    await until(() => s.of('a')?.status == DownloadStatus.running);
    start(s, id: 'b');
    final job = await failed;

    expect(job.projectId, 'b');
    hold.complete();
    await until(() => done);
  });

  test('dismissing the loser of a shared file keeps the other part', () async {
    final body = StreamController<List<int>>();
    final s = service(
      (_, _) async => http.StreamedResponse(
        body.stream,
        200,
        contentLength: 4,
        headers: _etag,
      ),
    );
    final part = File('$target$partSuffix');
    final failed = s.failures.first;

    start(s, id: 'a');
    await until(() => s.of('a')?.status == DownloadStatus.running);
    body.add([1]);
    await until(part.existsSync);
    s.pause('a');
    body.add([2]);
    await until(() => s.of('a')?.status == DownloadStatus.paused);

    start(s, id: 'b');
    await failed;
    s.cancel('b');
    await until(() => s.of('b') == null);
    await s.dropped;

    expect(part.existsSync(), isTrue);
    await body.close();
  });

  test('a failed download keeps its claim on the file', () async {
    final body = StreamController<List<int>>();
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return calls == 1
          ? http.StreamedResponse(
              body.stream,
              200,
              contentLength: 4,
              headers: _etag,
            )
          : _response([], status: 404);
    });
    final part = File('$target$partSuffix');

    start(s, id: 'a');
    await until(() => s.of('a')?.status == DownloadStatus.running);
    body.add([1]);
    await until(part.existsSync);
    s.pause('a');
    body.add([2]);
    await until(() => s.of('a')?.status == DownloadStatus.paused);
    s.resume('a');
    await until(() => s.of('a')?.status == DownloadStatus.failed);

    start(s, id: 'b');
    await until(() => s.of('b')?.status == DownloadStatus.failed);

    expect(part.existsSync(), isTrue);
    expect(calls, 2, reason: 'b must not reach the server');
    await body.close();
  });

  test('a missing file fails at once, and Retry starts over', () async {
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return calls == 1 ? _response([], status: 404) : _response([7]);
    });
    final failed = s.failures.first;
    var done = false;
    s.onFinished = (_) => done = true;

    start(s);
    await failed;
    expect(calls, 1);

    s.resume('a');
    await until(() => done);
    expect(File(target).readAsBytesSync(), [7]);
  });

  test('links that are not https are refused', () async {
    var calls = 0;
    final s = service((_, _) async {
      calls++;
      return _response([1]);
    });
    final failed = s.failures.first;

    start(
      s,
      asset: const Asset(
        fileName: 'a.exe',
        sizeBytes: 0,
        url: 'http://dl/a.exe',
      ),
    );
    await failed;

    expect(calls, 0);
  });

  test('never runs more than the limit, and queues the rest', () async {
    final gates = <String, Completer<void>>{};
    final s = service((request, _) async {
      final gate = gates[request.url.path] = Completer<void>();
      await gate.future;
      return _response([1]);
    })..maxActive = 1;
    final finished = <String>[];
    s.onFinished = (d) => finished.add(d.projectId);

    start(
      s,
      id: 'a',
      asset: const Asset(fileName: 'a', sizeBytes: 0, url: 'https://dl/a'),
      file: p.join(dir.path, 'a'),
    );
    start(
      s,
      id: 'b',
      asset: const Asset(fileName: 'b', sizeBytes: 0, url: 'https://dl/b'),
      file: p.join(dir.path, 'b'),
    );
    await until(() => gates.containsKey('/a'));

    expect(s.of('b')!.status, DownloadStatus.queued);
    expect(gates, hasLength(1));

    gates['/a']!.complete();
    await until(() => gates.containsKey('/b'));
    gates['/b']!.complete();
    await until(() => finished.length == 2);
  });

  test('a file that cannot be written fails before the body arrives', () async {
    final body = StreamController<List<int>>();
    final s = service(
      (_, _) async => http.StreamedResponse(body.stream, 200, contentLength: 4),
    );
    Directory('$target$partSuffix').createSync(recursive: true);
    final failed = s.failures.first;

    start(s);
    final job = await failed;

    expect(job.error, startsWith("Couldn't save the file"));
    // Nothing ever read the body, so waiting for its end would hang.
    unawaited(body.close());
  });

  test('cancel removes the job and its partial file', () async {
    final body = StreamController<List<int>>();
    final s = service(
      (_, _) async => http.StreamedResponse(body.stream, 200, contentLength: 4),
    );

    start(s);
    await until(() => s.of('a')?.status == DownloadStatus.running);
    body.add([1]);
    await until(() => s.of('a')!.progress.value > 0);
    s.cancel('a');
    body.add([2]);
    expect(s.of('a'), isNull);
    await s.dropped;

    expect(File('$target$partSuffix').existsSync(), isFalse);
    expect(File(target).existsSync(), isFalse);
    await body.close();
  });

  test(
    'a download right after Cancel waits for the old one to let go',
    () async {
      final body = StreamController<List<int>>();
      var calls = 0;
      final s = service((_, _) async {
        calls++;
        return calls == 1
            ? http.StreamedResponse(body.stream, 200, contentLength: 4)
            : _response([7]);
      });
      final saved = <String>[];
      s.onFinished = (d) => saved.add(d.tag);
      final part = File('$target$partSuffix');

      start(s, tag: 'v1');
      body.add([1]);
      await until(() => (s.of('a')?.progress.value ?? 0) > 0);
      s.cancel('a');
      start(s);
      expect(s.of('a')?.tag, 'v2');
      await pumpEventQueue();
      expect(calls, 1, reason: 'the first still has the file open');
      expect(part.existsSync(), isTrue);

      await body.close();
      await until(() => saved.isNotEmpty);
      expect(saved, ['v2']);
      expect(File(target).readAsBytesSync(), [7]);
      expect(part.existsSync(), isFalse);
    },
  );

  test('a cancelled download holds up no other file', () async {
    final body = StreamController<List<int>>();
    final s = service(
      (request, _) async => request.url.path == '/b'
          ? _response([1])
          : http.StreamedResponse(body.stream, 200, contentLength: 4),
    );
    final saved = <String>[];
    s.onFinished = (d) => saved.add(d.projectId);
    start(s);
    body.add([1]);
    await until(() => s.of('a')!.progress.value > 0);
    s.cancel('a');
    start(
      s,
      id: 'b',
      asset: const Asset(fileName: 'b', sizeBytes: 1, url: 'https://dl/b'),
      file: p.join(dir.path, 'b'),
    );
    await until(() => saved.isNotEmpty);
    expect(saved, ['b']);
    await body.close();
  });

  group('a paused download', () {
    /// [target] on its way in as 'a', 2 of its 4 bytes there. Ends paused.
    Future<DownloadService> paused(StreamController<List<int>> body) async {
      final s = service(
        (_, _) async => http.StreamedResponse(
          body.stream,
          200,
          contentLength: 4,
          headers: _etag,
        ),
      );
      start(
        s,
        asset: const Asset(fileName: 'a', sizeBytes: 4, url: _url),
      );
      body.add([1, 2]);
      await until(() => s.of('a')!.progress.value == 0.5);
      s.pause('a');
      body.add([9]);
      return s;
    }

    test('goes on after a restart', () async {
      final body = StreamController<List<int>>();
      final before = await paused(body);
      // Quit right after Pause, before the stream has let go.
      await before.stopForQuit();
      await body.close();
      expect(before.of('a')!.status, DownloadStatus.paused);
      final saved = jsonEncode([for (final d in before.paused) d.toJson()]);

      http.BaseRequest? asked;
      final s = service((request, _) async {
        asked = request;
        return _response(
          [3, 4],
          status: 206,
          headers: {'content-range': 'bytes 2-3/4'},
        );
      });
      Download? done;
      s.onFinished = (d) => done = d;
      await s.restore([
        for (final j in jsonDecode(saved) as List<Object?>)
          PausedDownload.fromJson(j! as Map<String, Object?>),
      ]);
      expect(s.of('a')!.status, DownloadStatus.paused);
      expect(s.of('a')!.progress.value, 0.5);
      expect(asked, isNull, reason: 'it stays paused until Resume');

      s.resume('a');
      await until(() => done != null);
      expect(asked!.headers['range'], 'bytes=2-');
      expect(asked!.headers['if-range'], _etag['etag']);
      expect(done!.tag, 'v2');
      expect(File(target).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('is not brought back without its file', () async {
      final body = StreamController<List<int>>();
      final before = await paused(body);
      await before.stopForQuit();
      await body.close();
      final left = before.paused;
      File('$target$partSuffix').deleteSync();
      final s = service((_, _) async => _response([]));
      await s.restore(left);
      expect(s.of('a'), isNull);
    });

    PausedDownload saved(String file, {String tag = 'v1'}) => PausedDownload(
      projectId: 'a',
      tag: tag,
      asset: const Asset(fileName: 'a', sizeBytes: 4, url: _url),
      file: file,
      validator: '"a"',
    );
    File half(String file, String bytes) => File('$file$partSuffix')
      ..createSync(recursive: true)
      ..writeAsStringSync(bytes);

    test('whose file outgrew it is not brought back', () async {
      half(target, '12345');
      final s = service((_, _) async => _response([]));
      await s.restore([saved(target)]);
      expect(s.of('a'), isNull);
    });

    test('is told of whenever it stops being paused', () async {
      half(target, '12');
      final told = <List<String>>[];
      Future<DownloadService> opened() async {
        final s = service((_, _) => Completer<http.StreamedResponse>().future);
        await s.restore([saved(target)]);
        told.clear();
        return s
          ..onPausedChanged = () async {
            told.add([for (final d in s.paused) d.tag]);
          };
      }

      (await opened()).resume('a');
      expect(told, [isEmpty], reason: 'resumed');
      (await opened()).cancel('a');
      expect(told, [isEmpty], reason: 'cancelled');
      half(target, '12');
      start(await opened());
      expect(told, [isEmpty], reason: 'replaced by v2');
    });

    test('is saved as gone before another writes to its file', () async {
      final old = half(target, '12');
      final saving = Completer<void>();
      final s = service((_, _) async => _response([7]));
      await s.restore([saved(target)]);
      s.onPausedChanged = () => saving.future;
      var done = false;
      s.onFinished = (_) => done = true;
      start(s);
      await s.dropped;
      await pumpEventQueue();
      expect(old.existsSync(), isFalse);
      expect(done, isFalse);
      saving.complete();
      await until(() => done);
    });

    test('of the library before makes way for the one now open', () async {
      final before = half(p.join(dir.path, 'old', 'a'), '1');
      half(target, '12');
      final s = service((_, _) async => _response([]));
      await s.restore([saved(p.join(dir.path, 'old', 'a'), tag: 'v0')]);
      await s.restore([saved(target)]);
      expect(s.paused.map((d) => d.tag), ['v1']);
      expect(before.existsSync(), isTrue, reason: 'its library still has it');
      await s.restore([]);
      expect(s.paused, isEmpty);
    });

    test('put back during a clean-up keeps its file', () async {
      final part = half(target, '12');
      final s = service((_, _) async => _response([]));
      final clearing = s.clearOrphans(p.dirname(target));
      unawaited(s.restore([saved(target)]));
      await clearing;
      expect(part.existsSync(), isTrue);
    });
  });

  group('placeDownload', () {
    late File part;
    late String newFile;
    late File old;

    setUp(() {
      old = File(p.join(dir.path, 'app-1.exe'))..writeAsStringSync('old');
      newFile = p.join(dir.path, 'app-2.exe');
      part = File('$newFile$partSuffix')..writeAsStringSync('new');
    });

    test('the previous file goes, others stay', () async {
      final mine = File(p.join(dir.path, 'notes.txt'))..writeAsStringSync('x');

      await placeDownload(part, newFile, previousFile: old.path);

      expect(File(newFile).readAsStringSync(), 'new');
      expect(old.existsSync(), isFalse);
      expect(mine.existsSync(), isTrue);
    });

    test('a new version under the same file name replaces it', () async {
      part = File('${old.path}$partSuffix')..writeAsStringSync('new');

      await placeDownload(part, old.path, previousFile: old.path);

      expect(old.readAsStringSync(), 'new');
    });

    test('a file the app did not save is never replaced', () async {
      final mine = File(newFile)..writeAsStringSync('mine');
      part = File('$newFile$partSuffix')..writeAsStringSync('new');

      final saved = await placeDownload(part, newFile, previousFile: null);

      expect(mine.readAsStringSync(), 'mine');
      expect(saved, p.join(dir.path, 'app-2 (2).exe'));
      expect(File(saved).readAsStringSync(), 'new');
    });

    test('the same file already there is taken over, not copied', () async {
      File(newFile).writeAsStringSync('new');

      final saved = await placeDownload(part, newFile, previousFile: null);

      expect(saved, newFile);
      expect(File(p.join(dir.path, 'app-2 (2).exe')).existsSync(), isFalse);
      expect(part.existsSync(), isFalse);
    });

    test('a numbered previous file with the same bytes is kept', () async {
      final mine = File(newFile)..writeAsStringSync('mine');
      old = File(p.join(dir.path, 'app-2 (2).exe'))..writeAsStringSync('new');

      final saved = await placeDownload(part, newFile, previousFile: old.path);

      expect(saved, old.path);
      expect(old.readAsStringSync(), 'new');
      expect(mine.readAsStringSync(), 'mine');
    });

    test('a failed move leaves the previous file', () async {
      Directory(newFile).createSync();

      await expectLater(
        placeDownload(part, newFile, previousFile: old.path),
        throwsA(isA<FileSystemException>()),
      );

      expect(old.readAsStringSync(), 'old');
    });

    test('a previous file that is gone is not an error', () async {
      old.deleteSync();

      await placeDownload(part, newFile, previousFile: old.path);

      expect(File(newFile).existsSync(), isTrue);
    });
  });

  group('moveInto', () {
    test('a different file of that name gets a numbered name', () async {
      final from = File(p.join(dir.path, 'a', 'x.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('v2');
      final to = p.join(dir.path, 'b');
      File(p.join(to, 'x.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('v1');

      expect(await moveInto(from.path, to), p.join(to, 'x (2).zip'));
      expect(File(p.join(to, 'x.zip')).readAsStringSync(), 'v1');
    });

    test('the same file already there replaces the move', () async {
      final from = File(p.join(dir.path, 'a', 'x.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('v2');
      final to = p.join(dir.path, 'b');
      File(p.join(to, 'x.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('v2');

      expect(await moveInto(from.path, to), p.join(to, 'x.zip'));
      expect(from.existsSync(), isFalse);
      expect(File(p.join(to, 'x (2).zip')).existsSync(), isFalse);
    });

    test('its own folder under another name is left alone', () async {
      final from = File(p.join(dir.path, 'a', 'x.zip'))
        ..createSync(recursive: true)
        ..writeAsStringSync('only copy');
      final alias = Link(p.join(dir.path, 'alias'))
        ..createSync(p.join(dir.path, 'a'));

      await moveInto(from.path, alias.path);

      expect(from.readAsStringSync(), 'only copy');
    });
  });

  test('names from a host cannot leave the folder', () {
    expect(safeName('NUL.zip'), isNot('NUL.zip'));
    expect(safeName('console.exe'), 'console.exe');
    // A long host name is cut, keeping its type.
    final long = safeName('${'a' * 300}.tar.gz');
    expect(long.length, lessThanOrEqualTo(200));
    expect(long, endsWith('.tar.gz'));
    for (final bad in ['../../evil.exe', r'..\evil.exe', '..', 'a/b', 'c:d']) {
      final name = safeName(bad);
      expect(p.basename(name), name);
      expect(name, isNot(anyOf('.', '..', '')));
      expect(name, isNot(contains(RegExp(r'[/\\:]'))));
    }
  });

  test('folderProblem accepts a new folder and refuses a file', () async {
    final file = File(p.join(dir.path, 'file'))..writeAsStringSync('x');

    expect(await folderProblem(p.join(dir.path, 'new', 'folder')), isNull);
    expect(await folderProblem(file.path), isNotNull);
    expect(await folderProblem('relative/path'), isNotNull);
  });
}
