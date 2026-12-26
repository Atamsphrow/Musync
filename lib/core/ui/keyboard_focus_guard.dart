/// Un champ de texte ne garde pas le focus quand le clavier se ferme.
///
/// Sur Android, fermer le clavier par Retour ou d'un glissement laisse le
/// champ focalisé : le curseur clignote, le contour reste bleu, et le
/// prochain retour au premier plan rouvre le clavier sans qu'on l'ait
/// demandé. Ce garde, posé une fois autour de l'app, retire le focus dès
/// que le clavier disparaît — pour tous les champs de Musync.
library;

import 'package:flutter/widgets.dart';

class KeyboardFocusGuard extends StatefulWidget {
  final Widget child;

  const KeyboardFocusGuard({super.key, required this.child});

  /// Pure decision, exposed for tests: the keyboard was up and is now gone.
  static bool keyboardClosed({
    required double previousInset,
    required double currentInset,
  }) =>
      previousInset > 0 && currentInset == 0;

  @override
  State<KeyboardFocusGuard> createState() => _KeyboardFocusGuardState();
}

class _KeyboardFocusGuardState extends State<KeyboardFocusGuard>
    with WidgetsBindingObserver {
  double _inset = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final inset = views.first.viewInsets.bottom;
    if (KeyboardFocusGuard.keyboardClosed(
      previousInset: _inset,
      currentInset: inset,
    )) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    _inset = inset;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
