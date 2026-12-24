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
  const controlSize = Size(0, UiSize.control);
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
      indicatorColor: t.selection,
      selectedIconTheme: IconThemeData(color: t.foreground),
      unselectedIconTheme: IconThemeData(color: t.mutedForeground),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.background,
      indicatorColor: t.selection,
      iconTheme: WidgetStatePropertyAll(IconThemeData(color: t.foreground)),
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
        minimumSize: controlSize,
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
      selectedColor: t.selection,
      showCheckmark: false,
      side: WidgetStateBorderSide.resolveWith(
        (s) => BorderSide(
          color: s.contains(WidgetState.selected) ? t.foreground : t.outline,
        ),
      ),
      shape: controlShape,
      // Replaces the default chip style outright, so it must name the font.
      labelStyle: t.label,
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: t.body,
      subtitleTextStyle: t.caption,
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
        borderSide: BorderSide(color: t.accent, width: UiSize.thickLine),
      ),
      errorBorder: border.copyWith(borderSide: BorderSide(color: t.error)),
      focusedErrorBorder: border.copyWith(
        borderSide: BorderSide(color: t.error, width: UiSize.thickLine),
      ),
      errorStyle: TextStyle(color: t.error),
      hintStyle: TextStyle(color: t.mutedForeground),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: t.foreground,
      unselectedLabelColor: t.mutedForeground,
      indicatorColor: t.foreground,
      dividerColor: t.border,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(
        color: t.card,
        border: Border.all(color: t.outline),
        borderRadius: BorderRadius.circular(UiRadius.control),
      ),
      textStyle: t.caption.copyWith(color: t.foreground),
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
      titleTextStyle: t.pageTitle,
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
      contentTextStyle: t.body.copyWith(color: t.background),
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: t.accent),
    extensions: [t],
  );
}

/// A 2 px ring around the control the keyboard is on, else [rest].
WidgetStateProperty<BorderSide?> _focusRing(Color ring, {BorderSide? rest}) =>
    WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.focused)
          ? BorderSide(color: ring, width: UiSize.thickLine)
          : rest,
    );

/// Built from the tokens, so a widget with no theme of its own here still
/// draws in the app's colours.
ColorScheme _colorScheme(UiTokens t, Brightness brightness) {
  final picked = Color.alphaBlend(t.selection, t.card);
  return ColorScheme(
    brightness: brightness,
    primary: t.accent,
    onPrimary: t.onAccent,
    primaryContainer: Color.alphaBlend(
      t.accent.withValues(alpha: 0.16),
      t.card,
    ),
    onPrimaryContainer: t.foreground,
    // What Material fills in when something is picked.
    secondary: t.foreground,
    onSecondary: t.background,
    secondaryContainer: picked,
    onSecondaryContainer: t.foreground,
    tertiary: t.foreground,
    onTertiary: t.background,
    tertiaryContainer: picked,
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
    // A message sits on the inverse of the page, so its button takes the other
    // theme's accent.
    inversePrimary: brightness == Brightness.light
        ? UiTokens.oled.accent
        : UiTokens.light.accent,
  );
}
