import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/project.dart';
import '../services/app_state.dart';
import '../services/device.dart';
import '../services/downloads.dart';
import '../services/installer.dart';
import '../theme/ui_tokens.dart';
import 'install_sheet.dart';
import 'menu_button.dart';
import 'project_actions.dart';

const _stroke = 2.0;

/// Share of the border the moving line covers when the size is unknown.
const _lapLength = 0.15;

/// The border as one line: from the bottom left, right along the bottom, up
/// the right side, left along the top, and back down the left side.
@visibleForTesting
Path progressPath(Rect r, double radius) {
  final corner = Radius.circular(radius);
  return Path()
    ..moveTo(r.left + radius, r.bottom)
    ..lineTo(r.right - radius, r.bottom)
    ..arcToPoint(
      Offset(r.right, r.bottom - radius),
      radius: corner,
      clockwise: false,
    )
    ..lineTo(r.right, r.top + radius)
    ..arcToPoint(
      Offset(r.right - radius, r.top),
      radius: corner,
      clockwise: false,
    )
    ..lineTo(r.left + radius, r.top)
    ..arcToPoint(
      Offset(r.left, r.top + radius),
      radius: corner,
      clockwise: false,
    )
    ..lineTo(r.left, r.bottom - radius)
    ..arcToPoint(
      Offset(r.left + radius, r.bottom),
      radius: corner,
      clockwise: false,
    );
}

/// A line that travels along a rounded border, as [progressPath] draws it.
/// Takes its [color] from the caller, so install can run the same animation
/// in its own color.
class ProgressBorder extends StatelessWidget {
  const ProgressBorder({
    super.key,
    required this.progress,
    required this.color,
    required this.track,
    required this.radius,
    this.determinate = true,
  });

  /// 0 to 1, or laps when [determinate] is false.
  final ValueListenable<double> progress;
  final Color color;

  /// The rest of the border, which also covers any status color under it.
  final Color track;
  final double radius;
  final bool determinate;

  @override
  Widget build(BuildContext context) {
    // With reduced motion a lapping border is drawn whole and still.
    final still = !determinate && MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('progress-border'),
          painter: _BorderPainter(
            still ? const AlwaysStoppedAnimation(1) : progress,
            color,
            track,
            radius,
            determinate || still,
          ),
        ),
      ),
    );
  }
}

class _BorderPainter extends CustomPainter {
  _BorderPainter(
    this.progress,
    this.color,
    this.track,
    this.radius,
    this.determinate,
  ) : super(repaint: progress);

  final ValueListenable<double> progress;
  final Color color;
  final Color track;
  final double radius;
  final bool determinate;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_stroke / 2);
    final border = progressPath(rect, radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(border, paint..color = track);
    paint.color = color;
    final metric = border.computeMetrics().first;
    if (determinate) {
      final value = progress.value.clamp(0.0, 1.0);
      if (value > 0) canvas.drawPath(_part(metric, 0, value), paint);
      return;
    }
    final start = progress.value % 1;
    canvas.drawPath(_part(metric, start, start + _lapLength), paint);
    if (start + _lapLength > 1) {
      canvas.drawPath(_part(metric, 0, start + _lapLength - 1), paint);
    }
  }

  Path _part(PathMetric metric, double from, double to) =>
      metric.extractPath(from * metric.length, to * metric.length);

  @override
  bool shouldRepaint(_BorderPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.track != track ||
      old.radius != radius ||
      old.determinate != determinate;
}

/// The border breathing in and out. An installer gives no percentage, so this
/// says "working", where a line that grows would promise progress.
class PulseBorder extends StatefulWidget {
  const PulseBorder({super.key, required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  State<PulseBorder> createState() => _PulseBorderState();
}

class _PulseBorderState extends State<PulseBorder>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    lowerBound: 0.25,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: FadeTransition(
        opacity: _pulse,
        child: DecoratedBox(
          key: const ValueKey('pulse-border'),
          decoration: BoxDecoration(
            border: Border.all(color: widget.color, width: _stroke),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        ),
      ),
    ),
  );
}

/// Puts a project's download on its card or row: the border progress, and on
/// hover or keyboard focus the controls. They sit outside the card's own
/// semantics, which would otherwise hide them from screen readers.
class DownloadFrame extends StatefulWidget {
  const DownloadFrame({
    super.key,
    required this.state,
    required this.project,
    required this.radius,
    required this.alignment,
    required this.child,
  });

  final AppState state;
  final Project project;
  final double radius;

  /// Where the controls sit.
  final Alignment alignment;
  final Widget child;

  @override
  State<DownloadFrame> createState() => _DownloadFrameState();
}

class _DownloadFrameState extends State<DownloadFrame> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final state = widget.state;
    final p = widget.project;
    final job = state.downloads.of(p.id);
    final install = state.installs.of(p.id);
    final label = state.installLabel(p);
    final offer = label != null || state.hasMissing(p);
    final asset = state.pickFor(p).asset;
    // A phone has no hover, and these controls exist nowhere else.
    final touch =
        isAndroid && (job != null || install?.status == InstallStatus.failed);
    final show = _hover || _focus || touch;
    final failed = ProgressBorder(
      progress: const AlwaysStoppedAnimation(1),
      color: t.error,
      track: t.error,
      radius: widget.radius,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (job != null)
            Positioned.fill(
              child: job.status == DownloadStatus.failed
                  ? failed
                  : ProgressBorder(
                      progress: job.progress,
                      color: job.status == DownloadStatus.paused
                          ? t.mutedForeground
                          : t.success,
                      track: t.border,
                      radius: widget.radius,
                      determinate: job.determinate,
                    ),
            ),
          if (install != null && install.status != InstallStatus.done)
            Positioned.fill(
              child: install.status == InstallStatus.failed
                  ? failed
                  : PulseBorder(color: t.foreground, radius: widget.radius),
            ),
          if (job != null || install?.status == InstallStatus.failed || offer)
            Positioned.fill(
              child: Align(
                alignment: widget.alignment,
                child: Padding(
                  padding: widget.alignment == Alignment.centerRight
                      ? EdgeInsets.fromLTRB(
                          UiSpace.sm,
                          UiSpace.sm,
                          UiSpace.sm + moreSize(),
                          UiSpace.sm,
                        )
                      : const EdgeInsets.all(UiSpace.sm),
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onFocusChange: (f) => setState(() => _focus = f),
                    child: IgnorePointer(
                      ignoring: !show,
                      child: Opacity(
                        opacity: show ? 1 : 0,
                        alwaysIncludeSemantics: !isAndroid,
                        child: _Controls(
                          children: install?.status == InstallStatus.failed
                              ? _installControls(install!)
                              : job != null
                              ? _jobControls(job)
                              : [
                                  if (label != null)
                                    _Action(
                                      Icons.install_desktop,
                                      label,
                                      () => installLatest(context, state, p),
                                    ),
                                  if (state.hasMissing(p))
                                    _Action(
                                      Icons.download,
                                      p.downloadedTag == p.latestRelease?.tag
                                          ? 'Download files for other platforms'
                                          : asset == null
                                          ? 'Choose a file to download'
                                          : 'Download ${asset.fileName}',
                                      () => downloadLatest(context, state, p),
                                    ),
                                ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _installControls(InstallJob job) => [
    _Reason(job.failure?.reason ?? 'Install failed.'),
    _Action(
      Icons.refresh,
      'Retry',
      () => showInstallSheet(context, widget.state, widget.project),
    ),
    _Action(
      Icons.close,
      'Dismiss',
      () => widget.state.installs.dismiss(job.request.projectId),
    ),
  ];

  List<Widget> _jobControls(Download job) {
    final d = widget.state.downloads;
    final id = job.projectId;
    final cancel = _Action(Icons.close, 'Cancel', () => d.cancel(id));
    return switch (job.status) {
      DownloadStatus.queued => [cancel],
      DownloadStatus.running => [
        if (job.determinate) _Percent(job.progress),
        _Action(Icons.pause, 'Pause', () => d.pause(id)),
        cancel,
      ],
      DownloadStatus.paused => [
        if (job.determinate) _Percent(job.progress),
        _Action(
          Icons.play_arrow,
          'Resume',
          () => widget.state.resumeDownload(id),
        ),
        cancel,
      ],
      DownloadStatus.failed => [
        _Reason(job.error ?? 'Download failed.'),
        _Action(Icons.refresh, 'Retry', () => widget.state.resumeDownload(id)),
        _Action(Icons.close, 'Dismiss', () => d.cancel(id)),
      ],
    };
  }
}

/// A download's progress and controls with room for words, for the project
/// page: the list's copy shows only on hover and cuts the reason short.
class DownloadPanel extends StatelessWidget {
  const DownloadPanel({super.key, required this.state, required this.job});

  final AppState state;
  final Download job;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    final d = state.downloads;
    final id = job.projectId;
    final failed = job.status == DownloadStatus.failed;
    Widget button(String label, VoidCallback onPressed) =>
        OutlinedButton(onPressed: onPressed, child: Text(label));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: UiSpace.sm,
      children: [
        if (failed)
          Text(
            job.error ?? 'Download failed.',
            style: TextStyle(color: t.error, fontSize: 13),
          )
        else if (job.determinate)
          ValueListenableBuilder(
            valueListenable: job.progress,
            builder: (context, value, _) {
              final done = value.clamp(0.0, 1.0);
              return Row(
                spacing: UiSpace.sm,
                children: [
                  Expanded(child: LinearProgressIndicator(value: done)),
                  Text(
                    '${(done * 100).floor()}%',
                    style: const TextStyle(
                      fontFamily: UiFont.mono,
                      fontSize: 13,
                    ),
                  ),
                ],
              );
            },
          )
        else
          const LinearProgressIndicator(),
        Wrap(
          spacing: UiSpace.sm,
          runSpacing: UiSpace.sm,
          children: [
            if (failed)
              button('Retry download', () => state.resumeDownload(id)),
            if (job.status == DownloadStatus.running)
              button('Pause', () => d.pause(id)),
            if (job.status == DownloadStatus.paused)
              button('Resume', () => state.resumeDownload(id)),
            button(failed ? 'Dismiss' : 'Cancel', () => d.cancel(id)),
          ],
        ),
      ],
    );
  }
}

/// The pill behind the controls, so they stay readable over the card's text.
class _Controls extends StatelessWidget {
  const _Controls({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return Material(
      color: t.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.control),
        side: BorderSide(color: t.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: UiSpace.xs),
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action(this.icon, this.label, this.onPressed);

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    icon: Icon(icon, size: 18),
    // A finger needs the full size; a pointer is fine with less.
    visualDensity: isAndroid ? null : VisualDensity.compact,
    onPressed: onPressed,
  );
}

class _Percent extends StatelessWidget {
  const _Percent(this.progress);

  final ValueListenable<double> progress;

  @override
  Widget build(BuildContext context) {
    final t = context.ui;
    return ValueListenableBuilder(
      valueListenable: progress,
      builder: (context, value, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: UiSpace.xs),
        child: Text(
          '${(value * 100).floor()}%',
          style: TextStyle(
            fontFamily: UiFont.mono,
            fontSize: 13,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: t.foreground,
          ),
        ),
      ),
    );
  }
}

/// Cut short on a narrow card; the tooltip has all of it.
class _Reason extends StatelessWidget {
  const _Reason(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Flexible(
    child: Tooltip(
      message: text,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: UiSpace.xs),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: context.ui.error),
        ),
      ),
    ),
  );
}
