import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

/// On Android the screens and the background check can run at once, in two
/// isolates of one process, each with its own copy of the library. Only one
/// may save it: the screens, for as long as they exist.
///
/// Each side puts its own name up before it looks for the other's, so of two
/// that arrive together at least one sees the other.
const _screens = 'repo-updater-ui';
const _saving = 'repo-updater-saving';

/// How long to wait for an answer from an isolate that may be gone.
const _patience = Duration(seconds: 2);

/// Takes the library for the screens. Call it before reading the library: it
/// ends once a save the background check had begun is on disk.
Future<void> claimLibrary() async {
  final port = ReceivePort()..listen((reply) => (reply as SendPort).send(true));
  IsolateNameServer.removePortNameMapping(_screens);
  IsolateNameServer.registerPortWithName(port.sendPort, _screens);
  var saving = IsolateNameServer.lookupPortByName(_saving);
  while (saving != null && await _answers(saving)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    saving = IsolateNameServer.lookupPortByName(_saving);
  }
  // A check killed during a save leaves its name up.
  if (saving != null) IsolateNameServer.removePortNameMapping(_saving);
}

/// Whether the isolate behind [other] still runs.
Future<bool> _answers(SendPort other) async {
  final reply = ReceivePort();
  other.send(reply.sendPort);
  try {
    await reply.first.timeout(_patience);
    return true;
  } on TimeoutException {
    return false;
  } finally {
    reply.close();
  }
}

/// The background check's leave to save the library, lost for good as soon as
/// the screens are there.
class LibraryTurn {
  LibraryTurn._(this._gone) {
    _reply.listen((message) {
      // The screens, asking whether a save of this check is still under way.
      if (message is SendPort) return message.send(true);
      _answered = true;
      if (!_asked.isCompleted) _asked.complete();
    });
  }

  /// Null while the screens are running.
  static Future<LibraryTurn?> take() async {
    final screens = IsolateNameServer.lookupPortByName(_screens);
    final turn = LibraryTurn._(screens);
    if (screens != null) {
      screens.send(turn._reply.sendPort);
      await turn._asked.future.timeout(_patience, onTimeout: () {});
    }
    if (turn.mine) return turn;
    turn.end();
    return null;
  }

  /// Screens that were known at the start and did not answer. Their name
  /// outlives a closed activity.
  final SendPort? _gone;

  /// Stays open, so screens that were only slow to answer still count.
  final _reply = ReceivePort();
  final _asked = Completer<void>();
  bool _answered = false;

  bool get mine =>
      !_answered && IsolateNameServer.lookupPortByName(_screens) == _gone;

  /// Runs [write] if the library is still this check's to save, and says
  /// whether it did.
  Future<bool> save(Future<void> Function() write) async {
    // One left by a check that was killed.
    IsolateNameServer.removePortNameMapping(_saving);
    IsolateNameServer.registerPortWithName(_reply.sendPort, _saving);
    try {
      if (!mine) return false;
      await write();
      return true;
    } finally {
      IsolateNameServer.removePortNameMapping(_saving);
    }
  }

  void end() => _reply.close();
}
