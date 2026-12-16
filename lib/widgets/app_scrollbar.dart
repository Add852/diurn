import 'package:flutter/material.dart';

/// A thumb that is easy to acquire on a touchscreen and clearly shows dragging.
class AppScrollbar extends StatelessWidget {
  final Widget child;
  final double mainAxisMargin;
  const AppScrollbar({
    super.key,
    required this.child,
    this.mainAxisMargin = 0,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        mainAxisMargin: mainAxisMargin,
        thickness: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.dragged) ? 16.0 : 10.0,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.dragged)
              ? colors.primary
              : colors.onSurface.withValues(alpha: 0.45),
        ),
      ),
      child: Scrollbar(
        thumbVisibility: false,
        trackVisibility: false,
        interactive: true,
        radius: const Radius.circular(8),
        child: child,
      ),
    );
  }
}
