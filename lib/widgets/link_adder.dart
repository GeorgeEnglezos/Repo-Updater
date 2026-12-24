import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_state.dart';
import '../services/repo_ref.dart';

/// Pasted links and adding them, with progress and Stop. Closing the screen
/// that owns it does not end a running add.
class LinkAdder extends ChangeNotifier {
  LinkAdder(this.state) {
    link.addListener(notifyListeners);
  }

  /// Outcomes both screens name.
  static const invalid = 'Not a repository link';
  static const duplicate = 'Already in library';

  final AppState state;
  final link = TextEditingController();
  bool busy = false;
  bool stopping = false;
  (int, int) progress = (0, 0);
  bool _disposed = false;

  /// The pasted links, one by one.
  List<String> get links => splitLinks(link.text);

  void stop() {
    stopping = true;
    notifyListeners();
  }

  /// Adds [groups] and then the pasted links, in one run with one progress
  /// bar. Pasted links that went wrong or weren't tried stay in the field, to
  /// fix or retry. Null when there was nothing to do, or nobody is left to tell.
  Future<AddReport?> add({
    List<String> groups = const [],
    String? folderId,
  }) async {
    final pasted = links;
    final all = [...groups, ...pasted];
    if (busy || all.isEmpty) return null;
    busy = true;
    stopping = false;
    progress = (0, 0);
    notifyListeners();
    try {
      final report = await state.addLinks(
        all.join('\n'),
        folderId: folderId,
        onProgress: (done, total) {
          if (_disposed) return;
          progress = (done, total);
          notifyListeners();
        },
        stop: () => stopping,
      );
      if (_disposed) return null;
      final keep = {
        ...report.invalid,
        ...report.failed.keys,
        ...report.untried,
      };
      link.text = pasted.where(keep.contains).toSet().join('\n');
      return report;
    } finally {
      if (!_disposed) {
        busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    link.dispose();
    super.dispose();
  }
}

/// Around a links field. Enter starts a new line, so a pasted list keeps its
/// line breaks; Ctrl+Enter (Cmd+Enter on macOS) adds, like the main button.
class AddOnCtrlEnter extends StatelessWidget {
  const AddOnCtrlEnter({super.key, required this.onAdd, required this.child});

  final VoidCallback onAdd;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter, control: true): onAdd,
      const SingleActivator(LogicalKeyboardKey.enter, meta: true): onAdd,
    },
    child: child,
  );
}
