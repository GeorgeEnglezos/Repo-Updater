import 'package:flutter/material.dart';

/// Narrower than this is a phone: bottom bar, tighter padding.
const phoneBelow = 600.0;

// The palette's only hues. These read on black; light has a darker step of
// each, so coloured text keeps 4.5:1 on white and on its own tint.
const _coral = Color(0xFFCC5838);
const _forest = Color(0xFF3B825E);
const _amber = Color(0xFF9B6C00);
const _red = Color(0xFFD53856);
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
    this.accent = _coral,
    this.onAccent = const Color(0xFFFFFFFF),
    this.success = _forest,
    this.info = _forest,
    this.warning = _amber,
    this.error = _red,
    this.star = _yellow,
  });

  final Color background;
  final Color card;

  /// Hover fill, chips, input fill.
  final Color muted;
  final Color foreground;
  final Color mutedForeground;

  /// Hairlines around cards and dividers.
  final Color border;

  /// Borders of controls (3:1 against card).
  final Color outline;

  /// Coral: what you act on, links included.
  final Color accent;
  final Color onAccent;

  /// Forest green: state, like installed, an update waiting, a platform
  /// this project downloads.
  final Color success;
  final Color info;
  final Color warning;
  final Color error;

  /// The star beside a project's star count.
  final Color star;

  /// The tint laid over a picked row, card or label. Neutral, since green
  /// means state.
  Color get selection => foreground.withValues(alpha: 0.08);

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
    success: Color(0xFF326D4F),
    info: Color(0xFF326D4F),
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
  );

  /// A page's or the app's name at the top of its surface.
  TextStyle get pageTitle =>
      TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: foreground);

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
    Color? info,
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
      info: info ?? this.info,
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
      info: mix(info, other.info),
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

abstract final class UiFont {
  static const sans = 'FiraSans';
  static const mono = 'FiraCode';
}

abstract final class UiSpace {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

extension UiTokensContext on BuildContext {
  UiTokens get ui => Theme.of(this).extension<UiTokens>()!;
}
