import 'package:flutter/material.dart';

import 'ui_tokens.dart';

/// Hairline borders, no shadows, Fira type. [t] picks light or OLED.
ThemeData buildTheme(UiTokens t, Brightness brightness) {
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(UiRadius.control),
    borderSide: BorderSide(color: t.outline),
  );
  final controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(UiRadius.control),
  );
  const controlSize = Size(0, 44);
  return ThemeData(
    brightness: brightness,
    fontFamily: UiFont.sans,
    colorScheme: _colorScheme(t, brightness),
    scaffoldBackgroundColor: t.background,
    canvasColor: t.background,
    hoverColor: t.hover,
    dividerColor: t.border,
    dividerTheme: DividerThemeData(color: t.border, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: t.background,
      foregroundColor: t.foreground,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: t.background,
      indicatorColor: t.success,
      selectedIconTheme: IconThemeData(color: t.onAccent),
      unselectedIconTheme: IconThemeData(color: t.mutedForeground),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.background,
      indicatorColor: t.success,
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected) ? t.onAccent : t.foreground,
        ),
      ),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.accent,
        foregroundColor: t.onAccent,
        minimumSize: controlSize,
        shape: controlShape,
      ).copyWith(side: _focusRing(t.foreground)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style:
          OutlinedButton.styleFrom(
            foregroundColor: t.foreground,
            minimumSize: controlSize,
            shape: controlShape,
          ).copyWith(
            side: _focusRing(t.accent, rest: BorderSide(color: t.outline)),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: t.accent,
        shape: controlShape,
      ).copyWith(side: _focusRing(t.accent)),
    ),
    // A count is something to act on, not an error.
    badgeTheme: BadgeThemeData(
      backgroundColor: t.accent,
      textColor: t.onAccent,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: t.accent,
      linearTrackColor: t.muted,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.card,
      surfaceTintColor: Colors.transparent,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: t.card,
      selectedColor: t.success,
      showCheckmark: false,
      side: BorderSide(color: t.outline),
      shape: controlShape,
      // Replaces the default chip style outright, so it must name the font.
      labelStyle: TextStyle(
        fontFamily: UiFont.sans,
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: WidgetStateColor.resolveWith(
          (s) => s.contains(WidgetState.selected) ? t.onAccent : t.foreground,
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: TextStyle(
        fontFamily: UiFont.sans,
        fontSize: 14,
        color: t.foreground,
      ),
      subtitleTextStyle: TextStyle(
        fontFamily: UiFont.sans,
        fontSize: 13,
        color: t.mutedForeground,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? t.accent : null,
      ),
      checkColor: WidgetStatePropertyAll(t.onAccent),
    ),
    switchTheme: SwitchThemeData(
      // Turned off, a switch keeps its position but loses the accent.
      thumbColor: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.disabled)) {
          return s.contains(WidgetState.selected) ? t.card : t.border;
        }
        return s.contains(WidgetState.selected) ? t.onAccent : t.outline;
      }),
      trackColor: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.disabled)) {
          return s.contains(WidgetState.selected) ? t.outline : t.muted;
        }
        return s.contains(WidgetState.selected) ? t.accent : t.muted;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) {
        if (s.contains(WidgetState.disabled)) {
          return s.contains(WidgetState.selected) ? t.outline : t.border;
        }
        return s.contains(WidgetState.selected) ? t.accent : t.outline;
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: t.card,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: t.accent, width: 2),
      ),
      errorBorder: border.copyWith(borderSide: BorderSide(color: t.error)),
      focusedErrorBorder: border.copyWith(
        borderSide: BorderSide(color: t.error, width: 2),
      ),
      errorStyle: TextStyle(color: t.error),
      hintStyle: TextStyle(color: t.mutedForeground),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: t.foreground,
      unselectedLabelColor: t.mutedForeground,
      indicatorColor: t.success,
      dividerColor: t.border,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(
        color: t.card,
        border: Border.all(color: t.outline),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      textStyle: TextStyle(
        fontFamily: UiFont.sans,
        color: t.foreground,
        fontSize: 13,
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(t.card),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        side: WidgetStatePropertyAll(BorderSide(color: t.outline)),
        shape: WidgetStatePropertyAll(controlShape),
      ),
    ),
    dialogTheme: DialogThemeData(
      titleTextStyle: TextStyle(
        fontFamily: UiFont.sans,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: t.foreground,
      ),
      backgroundColor: t.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.card),
        side: BorderSide(color: t.border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: t.foreground,
      contentTextStyle: TextStyle(
        fontFamily: UiFont.sans,
        fontSize: 14,
        color: t.background,
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: t.accent),
    extensions: [t],
  );
}

/// A 2 px ring around the control the keyboard is on, else [rest].
WidgetStateProperty<BorderSide?> _focusRing(Color ring, {BorderSide? rest}) =>
    WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.focused)
          ? BorderSide(color: ring, width: 2)
          : rest,
    );

/// Built from the tokens, so a widget with no theme of its own here still
/// draws in the app's colours.
ColorScheme _colorScheme(UiTokens t, Brightness brightness) {
  Color tint(Color c) => Color.alphaBlend(c.withValues(alpha: 0.16), t.card);
  final light = brightness == Brightness.light;
  return ColorScheme(
    brightness: brightness,
    primary: t.accent,
    onPrimary: t.onAccent,
    primaryContainer: tint(t.accent),
    onPrimaryContainer: t.foreground,
    secondary: t.success,
    onSecondary: t.onAccent,
    secondaryContainer: tint(t.success),
    onSecondaryContainer: t.foreground,
    // The time picker's AM and PM.
    tertiary: t.success,
    onTertiary: t.onAccent,
    tertiaryContainer: tint(t.success),
    onTertiaryContainer: t.foreground,
    error: t.error,
    onError: t.onAccent,
    surface: t.card,
    onSurface: t.foreground,
    onSurfaceVariant: t.mutedForeground,
    surfaceContainerLowest: t.card,
    surfaceContainerLow: t.card,
    surfaceContainer: t.card,
    surfaceContainerHigh: t.muted,
    surfaceContainerHighest: t.muted,
    outline: t.outline,
    outlineVariant: t.border,
    surfaceTint: Colors.transparent,
    inverseSurface: t.foreground,
    onInverseSurface: t.background,
    // A message's button sits on the inverse of the page.
    inversePrimary: light ? const Color(0xFFF08A6C) : const Color(0xFFA1462C),
  );
}
