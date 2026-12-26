/// PC : Musync suit toujours la musique quand sa fenêtre est réduite ou cachée
/// près de l'horloge.
///
/// Flutter cesse alors de dessiner. Or c'est en dessinant que Riverpod met à
/// jour l'état de l'app : sans ceci, les paroles flottantes, le volet
/// multimédia et l'icône près de l'horloge resteraient figés sur le morceau
/// d'avant.
library;

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// To be created before anything asks for a binding.
class DesktopBinding = WidgetsFlutterBinding with FramesWhileHidden;

mixin FramesWhileHidden on RendererBinding {
  /// Often enough for the floating lyrics to light their words on time.
  static const Duration hiddenFramePeriod = Duration(milliseconds: 50);

  Timer? _hiddenFrame;

  /// Called when something changed and asks to be drawn: an app at rest costs
  /// nothing, hidden or not.
  @override
  void scheduleFrame() {
    if (framesEnabled) {
      super.scheduleFrame();
      return;
    }
    _hiddenFrame ??= Timer(hiddenFramePeriod, () {
      _hiddenFrame = null;
      scheduleForcedFrame();
    });
  }

  /// Nobody sees these frames: they stop short of the graphics card.
  @override
  bool get sendFramesToEngine => framesEnabled && super.sendFramesToEngine;
}
