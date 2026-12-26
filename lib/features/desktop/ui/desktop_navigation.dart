/// PC : les écrans s'ouvrent dans la zone centrale, entre le menu de gauche
/// et les paroles. Cette zone a son propre navigateur.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/ui/library_sections.dart';

final GlobalKey<NavigatorState> contentNavigatorKey =
    GlobalKey<NavigatorState>();

/// The route on top of the central area — [current] — kept by the navigator
/// itself, so the shell knows whether the library is what the user sees.
class ContentRoutes extends NavigatorObserver {
  ContentRoutes(this._ref);

  final WidgetRef _ref;

  Route<dynamic>? _current;
  Route<dynamic>? get current => _current;

  bool get atLibrary => _current?.isFirst ?? true;

  void _onTop(Route<dynamic>? route) {
    // A menu or a dialog of the central area is not a screen.
    if (route is! PageRoute<dynamic>) return;
    _current = route;
    // The first push happens while the shell is being built.
    Future.microtask(() {
      if (!identical(_current, route)) return;
      final name = _ref.context.mounted ? route.settings.name : null;
      if (name != null) _ref.read(contentRouteProvider.notifier).state = name;
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _onTop(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute<dynamic>) _onTop(previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _current)) _onTop(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (identical(oldRoute, _current)) _onTop(newRoute);
  }
}

/// Closes the screens open over the library, asking each of them first: an
/// editor with unsaved work may refuse, or put its question. True once the
/// library is what the central area shows.
Future<bool> showLibrary(WidgetRef ref) async {
  ref.read(fullScreenProvider.notifier).leave();
  ref.read(nowPlayingOpenProvider.notifier).state = false;
  final navigator = contentNavigatorKey.currentState;
  if (navigator == null) return false;
  while (navigator.canPop()) {
    final before = _topRoute(navigator);
    await navigator.maybePop();
    if (identical(_topRoute(navigator), before)) return false;
  }
  return true;
}

Route<dynamic>? _topRoute(NavigatorState navigator) {
  Route<dynamic>? top;
  navigator.popUntil((route) {
    top = route;
    return true;
  });
  return top;
}

/// Opens [section] of the library, on the [status] list for « Morceaux ».
Future<void> openLibrarySection(
  WidgetRef ref,
  LibrarySection section, {
  LyricsStatus? status,
}) async {
  if (!await showLibrary(ref)) return;
  selectLibrarySection(ref, section);
  if (status != null) ref.read(libraryTabProvider.notifier).state = status;
}

/// Opens [route] in the central area, in place of whatever was open there.
Future<void> openContentRoute(
  WidgetRef ref,
  String route, {
  SongRouteArgs? args,
}) async {
  if (!await showLibrary(ref)) return;
  await contentNavigatorKey.currentState?.pushNamed(route, arguments: args);
}
