import 'package:flutter/material.dart';

/// A thumb that is easy to acquire on a touchscreen and clearly shows dragging.
class AppScrollbar extends StatelessWidget {
  final Widget child;
  const AppScrollbar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.dragged) ? 16.0 : 10.0,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.dragged)
              ? colors.primary
              : colors.onSurface.withValues(alpha: 0.45),
        ),
        trackColor: WidgetStatePropertyAll(
          colors.onSurface.withValues(alpha: 0.08),
        ),
      ),
      child: Scrollbar(
        thumbVisibility: true,
        trackVisibility: true,
        interactive: true,
        radius: const Radius.circular(8),
        child: child,
      ),
    );
  }
}
