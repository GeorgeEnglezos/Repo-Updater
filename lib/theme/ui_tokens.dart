import 'package:flutter/material.dart';

/// The layouts, by the window width each starts [from]. Ask with
/// `context.layout >= UiLayout.desktop`.
enum UiLayout {
  /// Bottom bar, tighter padding.
  phone(0),

  /// Side rail.
  tablet(600),

  /// The settings page list sits beside the open page.
  tabletWide(840),

  /// Sidebar with folders.
  desktop(1024),

  /// A project opens in a panel beside the list.
  desktopWide(1200);

  const UiLayout(this.from);
  final double from;

  static UiLayout of(double width) => values.lastWhere((l) => width >= l.from);

  bool operator >=(UiLayout other) => index >= other.index;
  bool operator <(UiLayout other) => index < other.index;
}

/// Where a part of a page rearranges, by the width that part has. The window
/// itself goes by [UiLayout].
abstract final class UiBreak {
  /// A list row narrower than this puts its controls under its text.
  static const stackRow = 520.0;

  /// A page at least this wide sets three of Quick finds' apps side by side.
  static const cards = 720.0;

  /// A page less tall than this, at normal text size, scrolls its header too.
  static const shortPage = 480.0;

  /// A filter row narrower than this shortens Sort to its icon.
  static const shortSort = 760.0;

  /// One narrower than this shortens Auto-download and Select too.
  static const shortFilters = 620.0;

  /// A search line narrower than this shortens the buttons after it to icons.
  static const shortTop = 640.0;

  /// The selection bar shortens its actions to icons when it is narrower than
  /// this, at normal text size.
  static const shortActions = 326.0;
}

// The palette's only hues. These read on black; light has a darker step of
// each. Colored text keeps 4.5:1 on its card, its own tint and a picked row.
const _coral = Color(0xFFD26C50);
const _forest = Color(0xFF46996F);
const _amber = Color(0xFFB77F00);
const _red = Color(0xFFDD6078);
const _yellow = Color(0xFFEAB308);

/// How strong a status chip's tint of its own colour is.
const chipTint = 0.10;

/// Color tokens for the light and OLED themes: white or black surfaces,
/// grey text, and the hues above on status and actions only.
/// Widgets read these via `context.ui`, never raw hex values.
@immutable
class UiTokens extends ThemeExtension<UiTokens> {
  const UiTokens({
    required this.background,
    required this.card,
    required this.muted,
    required this.foreground,
    required this.mutedForeground,
    required this.border,
    required this.outline,
    required this.accent,
    required this.onAccent,
    required this.success,
    required this.warning,
    required this.error,
    this.star = _yellow,
  });

  final Color background;
  final Color card;

  /// Fill of a box set apart from the page, like the status box or code, and
  /// the track of a progress bar or a switch that is off.
  final Color muted;
  final Color foreground;
  final Color mutedForeground;

  /// Hairlines around cards and dividers.
  final Color border;

  /// Borders of controls (3:1 against card).
  final Color outline;

  /// Coral: what you act on, like a button, a link or an update waiting.
  final Color accent;

  /// Text and icons on a fill of [accent] or [error].
  final Color onAccent;

  /// Forest green: done, and only that: installed, up to date, added.
  final Color success;
  final Color warning;
  final Color error;

  /// The star beside a project's star count.
  final Color star;

  /// The fill of whatever is picked: a row, a page in the list, a filter that
  /// is on. Text on it stays [foreground]. Neutral, since the hues mean
  /// something else.
  Color get selection => foreground.withValues(alpha: 0.14);

  /// The tint under the pointer.
  Color get hover => foreground.withValues(alpha: 0.05);

  static const light = UiTokens(
    background: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    muted: Color(0xFFF2F2F2),
    foreground: Color(0xFF1A1A1A),
    mutedForeground: Color(0xFF5C5C5C),
    border: Color(0xFFE4E4E4),
    outline: Color(0xFF8C8C8C),
    accent: Color(0xFFA1462C),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF326D4F),
    warning: Color(0xFF825B00),
    error: Color(0xFFB22F48),
  );

  static const oled = UiTokens(
    background: Color(0xFF000000),
    card: Color(0xFF000000),
    muted: Color(0xFF141414),
    foreground: Color(0xFFEDEDED),
    mutedForeground: Color(0xFFA3A3A3),
    border: Color(0xFF333333),
    outline: Color(0xFF6B6B6B),
    accent: _coral,
    onAccent: Color(0xFF000000),
    success: _forest,
    warning: _amber,
    error: _red,
  );

  /// The red outline of an [OutlinedButton] that removes or stops something.
  /// The other roles need no style: [FilledButton] is the primary action,
  /// [OutlinedButton] a secondary one, [TextButton] a link in a page.
  ButtonStyle get destructiveButton => OutlinedButton.styleFrom(
    foregroundColor: error,
    side: BorderSide(color: error),
  );

  /// A [TextButton] in a column of text, its label level with the lines.
  ButtonStyle get linkButton => TextButton.styleFrom(padding: EdgeInsets.zero);

  // The text styles, by role. Text with no style of its own is 14, like
  // [body]. A one-off color or weight is a copyWith on the nearest role.

  /// The one big name a page is about.
  TextStyle get headline => _sans(22, foreground, FontWeight.w700);

  /// The name at the top of a page, dialog, sheet or group.
  TextStyle get pageTitle => _sans(18, foreground, FontWeight.w700);

  /// A project's name on its card.
  TextStyle get cardTitle => _sans(16, foreground, FontWeight.w600);

  /// For theme slots and controls that don't inherit the page's text.
  TextStyle get body => _sans(14, foreground);

  /// What a setting or control is called.
  TextStyle get label => _sans(14, foreground, FontWeight.w500);

  /// The small grey line under or beside something.
  TextStyle get caption => _sans(13, mutedForeground);

  /// The heading over a list or a column.
  TextStyle get sectionLabel => _sans(13, mutedForeground, FontWeight.w600);

  /// Versions and links. Digits keep one width, so they line up.
  TextStyle get mono => _mono(14);

  /// File names, counts and percentages.
  TextStyle get monoSmall => _mono(13);

  static TextStyle _sans(double size, Color color, [FontWeight? weight]) =>
      TextStyle(
        fontFamily: UiFont.sans,
        fontSize: size,
        fontWeight: weight,
        color: color,
      );

  TextStyle _mono(double size) => TextStyle(
    fontFamily: UiFont.mono,
    fontSize: size,
    fontFeatures: const [FontFeature.tabularFigures()],
    color: foreground,
  );

  @override
  UiTokens copyWith({
    Color? background,
    Color? card,
    Color? muted,
    Color? foreground,
    Color? mutedForeground,
    Color? border,
    Color? outline,
    Color? accent,
    Color? onAccent,
    Color? success,
    Color? warning,
    Color? error,
    Color? star,
  }) {
    return UiTokens(
      background: background ?? this.background,
      card: card ?? this.card,
      muted: muted ?? this.muted,
      foreground: foreground ?? this.foreground,
      mutedForeground: mutedForeground ?? this.mutedForeground,
      border: border ?? this.border,
      outline: outline ?? this.outline,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      error: error ?? this.error,
      star: star ?? this.star,
    );
  }

  @override
  UiTokens lerp(UiTokens? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return UiTokens(
      background: mix(background, other.background),
      card: mix(card, other.card),
      muted: mix(muted, other.muted),
      foreground: mix(foreground, other.foreground),
      mutedForeground: mix(mutedForeground, other.mutedForeground),
      border: mix(border, other.border),
      outline: mix(outline, other.outline),
      accent: mix(accent, other.accent),
      onAccent: mix(onAccent, other.onAccent),
      success: mix(success, other.success),
      warning: mix(warning, other.warning),
      error: mix(error, other.error),
      star: mix(star, other.star),
    );
  }
}

abstract final class UiRadius {
  static const card = 6.0;
  static const control = 6.0;

  /// A phone's project card: a full-width card reads better a little rounder.
  static const phoneCard = 10.0;
}

abstract final class UiSize {
  /// Buttons, fields and everything else that shares a row with them. Desktop
  /// draws them denser: see `controlHeight`.
  static const control = 44.0;

  /// The width of an icon button on desktop, where a pointer hits it easily.
  static const iconButton = 36.0;

  /// A line that has to stand out, like a focus ring. Others are 1.
  static const thickLine = 2.0;

  /// An icon in a button, field or menu.
  static const icon = 18.0;

  /// An icon in a line of text.
  static const iconSmall = 14.0;

  /// A dialog that holds text or a short form.
  static const dialog = 480.0;

  /// A dialog that holds a list or settings.
  static const dialogWide = 560.0;

  /// The widest a project card gets before the grid adds a column.
  static const card = 300.0;
}

abstract final class UiFont {
  static const sans = 'FiraSans';
  static const mono = 'FiraCode';
}

abstract final class UiSpace {
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

extension UiTokensContext on BuildContext {
  UiTokens get ui => Theme.of(this).extension<UiTokens>()!;
  UiLayout get layout => UiLayout.of(MediaQuery.sizeOf(this).width);
}
