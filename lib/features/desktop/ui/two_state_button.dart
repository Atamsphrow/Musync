/// PC : un bouton qui dit s'il est actif — par sa forme, pas seulement par sa
/// couleur.
library;

import 'package:flutter/material.dart';

/// On, it is a filled icon in a tinted square; off, an outline and nothing
/// around it.
class TwoStateButton extends StatelessWidget {
  const TwoStateButton({
    super.key,
    required this.isOn,
    required this.icon,
    required this.iconOn,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.iconSize = 20,
  });

  static const double _corner = 10;

  final bool isOn;
  final IconData icon;
  final IconData iconOn;
  final String tooltip;
  final VoidCallback onPressed;

  /// When on; the theme's main one when null.
  final Color? color;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? Theme.of(context).colorScheme.primary;
    return IconButton(
      iconSize: iconSize,
      isSelected: isOn,
      style: isOn
          ? IconButton.styleFrom(
              backgroundColor: color.withValues(alpha: 0.2),
              foregroundColor: color,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_corner),
              ),
            )
          : null,
      icon: Icon(icon),
      selectedIcon: Icon(iconOn),
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }
}
