/// PC : le menu du clic droit, et les actions d'un morceau.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/router/app_router.dart';
import 'package:musync/features/desktop/ui/desktop_navigation.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/sync_editor/providers/sync_editor_provider.dart';

/// One entry of a menu; a null entry in the list draws a divider.
class MenuAction {
  const MenuAction(this.icon, this.label, this.run);

  final IconData icon;
  final String label;
  final VoidCallback run;
}

/// Shows [actions] with its corner at [position] (global coordinates).
Future<void> showActionMenu(
  BuildContext context,
  Offset position,
  List<MenuAction?> actions,
) async {
  final overlay =
      Overlay.of(context, rootOverlay: true).context.findRenderObject()!
          as RenderBox;
  final chosen = await showMenu<MenuAction>(
    context: context,
    useRootNavigator: true,
    position: RelativeRect.fromRect(
      position & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      for (final action in actions)
        if (action == null)
          const PopupMenuDivider()
        else
          PopupMenuItem(
            value: action,
            height: 40,
            child: Row(
              children: [
                Icon(action.icon, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(action.label)),
              ],
            ),
          ),
    ],
  );
  if (chosen != null && context.mounted) chosen.run();
}

/// Under [context]'s own box, right edges aligned: where the menu of a
/// button opens.
Offset menuAnchor(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(box.size.bottomRight(Offset.zero));
}

/// Search, timing, text and tags of [song], for every menu that offers them.
List<MenuAction> songToolActions(WidgetRef ref, Song song) {
  void open(String route, {SyncMode? mode}) => unawaited(
    openContentRoute(
      ref,
      route,
      args: SongRouteArgs(song: song, editorMode: mode),
    ),
  );
  return [
    MenuAction(
      Icons.travel_explore,
      'Rechercher des paroles en ligne',
      () => open(AppRoutes.lyricsSearch),
    ),
    MenuAction(
      Icons.schedule,
      'Ajuster la synchronisation',
      () => open(AppRoutes.syncEditor, mode: SyncMode.synced),
    ),
    MenuAction(
      Icons.edit_note,
      'Éditer le texte des paroles',
      () => open(AppRoutes.syncEditor, mode: SyncMode.simple),
    ),
    MenuAction(
      Icons.edit_outlined,
      'Modifier les tags',
      () => open(AppRoutes.tagEditor),
    ),
  ];
}
