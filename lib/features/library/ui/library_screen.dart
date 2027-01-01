import 'dart:async';
import 'dart:io' show File, FileStat, FileSystemEntityType, Platform;

import 'package:musync/features/player/ui/open_player.dart';
import 'package:musync/features/desktop/ui/desktop_library_header.dart';
import 'package:musync/features/desktop/providers/desktop_providers.dart';
import 'package:musync/features/library/ui/music_folders_section.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:musync/core/utils/snackbar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:musync/core/router/app_router.dart';
import 'package:musync/core/id3/id3_reader.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/services/media_store.dart';
import 'package:musync/core/services/permission_service.dart';
import 'package:musync/core/utils/text_search.dart';
import 'package:musync/features/library/data/lyrics_status.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/providers/catalogue_provider.dart';
import 'package:musync/features/library/providers/library_provider.dart';
import 'package:musync/features/library/providers/library_selection_provider.dart';
import 'package:musync/features/library/ui/library_selection_actions.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/library/ui/library_sections.dart';
import 'package:musync/features/library/ui/play_actions.dart';
import 'package:musync/features/library/ui/widgets/song_tile.dart';
import 'package:musync/features/ai_assistant/data/assistant_controller.dart';
import 'package:musync/features/ai_assistant/ui/ai_chat_view.dart';
import 'package:musync/features/lyrics/ui/batch_screen.dart';
import 'package:musync/features/lyrics/providers/background_lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:musync/features/player/ui/queues_sheet.dart';
import 'package:musync/features/player/ui/mini_player.dart';

/// Home screen: the whole music library, plus the mini player docked at the
/// bottom once something is playing.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  /// Owned here rather than left to DefaultTabController.
  ///
  /// A swipe has to move the indicator as well as the list, and
  /// `DefaultTabController.initialIndex` only applies once — changing the
  /// provider left the underline behind on the tab the user had come from.
  late final TabController _tabController;

  /// Owned by the State, created once and disposed once.
  ///
  /// A controller built in `build` is a new object on every frame, and the old
  /// one gets disposed while the field it drives is still mounted — which is
  /// the `_dependents.isEmpty` assertion, not a typing bug.
  late final TextEditingController _searchController;

  /// Focus of the search field. Without this, dismissing the keyboard (system
  /// back button) leaves the field focused: the cursor keeps blinking and
  /// the outline stays blue on a field the user is done with. Taps outside
  /// are handled by the field's own `onTapOutside`; the back-button case is
  /// caught in [didChangeMetrics] below.
  late final FocusNode _searchFocusNode;

  /// Whether the keyboard was visible at the last metrics update. Used to
  /// detect the keyboard actually *closing* (visible → hidden): the metrics
  /// also fire while it is *opening* (bottom still 0 on the first frames),
  /// and unfocusing there kills the keyboard before it appears.
  bool _keyboardWasVisible = false;

  /// Drives the always-visible, draggable scrollbar of each tab page: 868
  /// tracks are a long way to swipe. One controller per tab — the three
  /// pages live side by side in the TabBarView, and a ScrollController can
  /// only drive one scroll view at a time. Owned here, created once,
  /// disposed once.
  late final List<ScrollController> _scrollControllers;

  /// The scroll controller of the page for [status].
  ScrollController _controllerFor(LyricsStatus status) =>
      _scrollControllers[LyricsStatus.values.indexOf(status)];

  /// Locates the playing track on long-press of the mini player.
  ///
  /// [_locateIndex] marks the row flashing the temporary outline, -1 when no
  /// locate is in flight. The jump itself needs no key: the list has a fixed
  /// item extent, so the target offset is exact once the settled list content
  /// is known (see [_jumpToVisibleSong]).
  int _locateIndex = -1;

  /// Cancels the pending outline clear when a new locate starts, so a
  /// second locate on the same track is not cut short by the first one's
  /// timer (see [_jumpToVisibleSong]).
  Timer? _locateClearTimer;

  /// Conversation IA : l'historique vit ici tant que le mode chat est actif.
  /// Seule la croix × le fait quitter (et vide l'historique) : une fois la
  /// conversation commencée, le `!` est insupprimable au clavier.
  final List<ChatMessage> _chatMessages = [];
  bool _chatThinking = false;
  late final ScrollController _chatScrollController;

  /// Mode chat explicite : passe à vrai au premier `!` validé, ne repasse à
  /// faux que par la croix ×. Tant qu'il est actif, le `!` en tête du champ
  /// est restauré dès que le clavier le supprime.
  bool _chatMode = false;

  /// Garde anti-récursion : réécrire la valeur du champ redéclenche le
  /// listener, qui ne doit pas restaurer le `!` une seconde fois.
  bool _restoringBang = false;

  /// La zone de contenu affiche la conversation dès que le champ commence
  /// par `!`, même avant le premier envoi ; le mode persistant, lui, ne
  /// s'active qu'au premier `!` validé.
  bool get _showChat =>
      _chatMode || _searchController.text.trim().startsWith('!');

  /// The last-played track is restored once, when the library first loads —
  /// never on a manual refresh.
  bool _restoreAttempted = false;

  /// Which view the bottom navigation bar shows. « Morceaux » is the
  /// historical screen (search, lyrics-status tabs); the others are the
  /// Artistes / Albums / Favoris / Historique views.
  LibrarySection get _section => ref.read(librarySectionProvider);

  void _selectSection(LibrarySection section) =>
      selectLibrarySection(ref, section);

  /// PC: what the shortcuts and the player bar ask of this screen.
  void _onCommand(LibraryCommand command) {
    switch (command) {
      case LibraryCommand.search:
        _selectSection(LibrarySection.songs);
        _searchFocusNode.requestFocus();
        _searchController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _searchController.text.length,
        );
      case LibraryCommand.locateCurrent:
        unawaited(_locateCurrentSong());
    }
  }

  void _onSearchTextChanged() {
    if (!mounted) return;
    // `!` persistant : en mode chat, le clavier ne peut pas supprimer le
    // préfixe — on le restaure aussitôt en gardant le curseur. Seule la
    // croix × (via _exitChatMode) quitte la conversation.
    if (_chatMode &&
        !_restoringBang &&
        !_searchController.text.startsWith('!')) {
      _restoringBang = true;
      final rest = _searchController.text;
      _searchController.value = TextEditingValue(
        text: '!$rest',
        selection: TextSelection.collapsed(offset: rest.length + 1),
      );
      _restoringBang = false;
    }
    setState(() {});
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScrollController.hasClients) return;
      _chatScrollController.jumpTo(
        _chatScrollController.position.maxScrollExtent,
      );
    });
  }

  /// Une commande `!...` validée : bulle utilisateur, « L'IA réfléchit… »,
  /// puis bulle IA (texte `answer` ou résumé du résultat d'outil). Les
  /// confirmations restent modales par-dessus ; leur résultat arrive en bulle.
  Future<void> _submitChatCommand(String command) async {
    setState(() {
      // Premier `!` validé : la conversation commence, le `!` devient
      // persistant jusqu'à la croix ×.
      _chatMode = true;
      _chatMessages.add(ChatMessage(role: ChatRole.user, text: command));
      _chatThinking = true;
    });
    _scrollChatToBottom();

    final outcome =
        await ref.read(assistantControllerProvider).handleCommand(command);
    if (!mounted) return;

    switch (outcome) {
      case AssistantDone(
          :final message,
          :final navigateTo,
          :final navigateArgs
        ):
        setState(() {
          _chatThinking = false;
          _chatMessages.add(
            ChatMessage(role: ChatRole.assistant, text: message),
          );
        });
        _scrollChatToBottom();
        if (navigateTo != null) {
          Navigator.of(context).pushNamed(navigateTo, arguments: navigateArgs);
        }
      case AssistantNeedsConfirmation(
          :final tool,
          :final args,
          :final preview
        ):
        setState(() => _chatThinking = false);
        final confirmed = await _confirmAssistantAction(context, preview);
        if (confirmed != true || !mounted) return;
        setState(() => _chatThinking = true);
        final result =
            await ref.read(assistantControllerProvider).runConfirmed(tool, args);
        if (!mounted) return;
        setState(() => _chatThinking = false);
        if (result is AssistantDone) {
          setState(() {
            _chatMessages.add(
              ChatMessage(role: ChatRole.assistant, text: result.message),
            );
          });
          _scrollChatToBottom();
          if (result.navigateTo != null) {
            Navigator.of(context).pushNamed(
              result.navigateTo!,
              arguments: result.navigateArgs,
            );
          }
        }
      case AssistantFailed(:final message):
        setState(() {
          _chatThinking = false;
          _chatMessages.add(
            ChatMessage(role: ChatRole.assistant, text: message),
          );
        });
        _scrollChatToBottom();
    }
  }

  /// Quitte le mode chat et vide l'historique. Appelé uniquement par la
  /// croix × : le clavier ne peut plus faire quitter la conversation.
  void _exitChatMode() {
    // Le champ aussi : sans ça, `_showChat` reste vrai tant qu'il commence
    // par `!` — la conversation reste affichée alors qu'on vient de la
    // quitter. Le garde ci-dessous couvrait aussi le cas d'un `!` saisi
    // mais jamais envoyé (ni mode, ni message, ni réflexion) : il faut
    // alors quand même vider le champ.
    final hasBang = _searchController.text.trim().startsWith('!');
    if (!_chatMode && _chatMessages.isEmpty && !_chatThinking && !hasBang) {
      return;
    }
    setState(() {
      _chatMode = false;
      _chatMessages.clear();
      _chatThinking = false;
    });
    _searchController.clear();
  }

  Future<void> _restoreLastPlayed() async {
    try {
      final songs = await ref.read(songListProvider.future);
      if (!mounted || _restoreAttempted || songs.isEmpty) return;
      _restoreAttempted = true;
      await ref.read(audioPlayerServiceProvider).restoreLastPlayed(songs);
    } catch (_) {
      // No library, no restore: the empty-library UI explains itself.
      _restoreAttempted = true;
    }
  }

  /// Scrolls the library to the playing track (mini player long-press).
  ///
  /// Clears any search/chat filter that could hide the track, switches to
  /// its lyrics-status tab, then jumps to its row: the list has a fixed item
  /// extent, so the offset is exact, and a temporary outline marks the row —
  /// the Musicolet-style "show it" effect. The row already carries the
  /// playing indicator permanently; the outline is just the landing flash.
  ///
  /// The wait is deterministic, not a guessed delay: while the lyrics-status
  /// scan loads, the tab filter is bypassed and the list shows every song,
  /// so jumping against that list would land on the wrong row once the real
  /// tab content arrives. We wait for settled statuses first (bounded), then
  /// [jumpToVisibleSong] resolves the index against the list that's actually
  /// on screen.
  Future<void> _locateCurrentSong() async {
    final song = ref.read(currentSongProvider);
    if (song == null || !mounted) {
      DebugLog.instance.info('Retrouver', 'abandon : pas de morceau en cours');
      return;
    }
    DebugLog.instance.info('Retrouver', 'départ : ${song.filePath}');

    // The track is located in « Morceaux »: bring that view back first.
    if (_section != LibrarySection.songs) {
      ref.read(librarySectionProvider.notifier).state = LibrarySection.songs;
    }

    if (_chatMode) _exitChatMode();
    if (ref.read(librarySearchProvider).isNotEmpty) {
      _searchController.clear();
      ref.read(librarySearchProvider.notifier).state = '';
    }

    // Authoritative status, straight from the scanner rather than the cache.
    final status =
        await ref.read(lyricsStatusScannerProvider).statusOf(song.filePath);
    if (!mounted) return;
    DebugLog.instance.info('Retrouver', 'statut=$status');
    _tabController.animateTo(LyricsStatus.values.indexOf(status));
    ref.read(libraryTabProvider.notifier).state = status;

    // The tab filter is bypassed while the status scan loads (the list then
    // shows every song): jumping against that list lands on the wrong row
    // once the real tab content arrives. Wait for settled statuses, bounded.
    // NOTE: `valueOrNull != null` is NOT enough — an AsyncLoading with a
    // previous value also returns non-null while the filter is bypassed.
    var settled = false;
    final scanWatch = Stopwatch()..start();
    while (scanWatch.elapsedMilliseconds < 5000) {
      if (!mounted) return;
      if (ref.read(songsByStatusProvider) is AsyncData) {
        settled = true;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 100));
    }
    DebugLog.instance.info(
      'Retrouver',
      'statuts ${settled ? 'établis' : 'NON établis après 5 s'} '
      '(${scanWatch.elapsedMilliseconds} ms)',
    );
    if (!mounted) return;
    if (!settled) return; // Pas de saut aveugle contre la liste non filtrée.

    await _jumpToVisibleSong(song.filePath);
  }

  /// Scrolls the visible list so the song at [filePath] lands at the top.
  ///
  /// The index is resolved against the list that's actually on screen, and
  /// the jump only fires once the laid-out extent covers the target row: a
  /// jumpTo clamped against a stale (shorter) extent is exactly how the old
  /// code missed. Bounded: gives up quietly instead of hanging.
  Future<void> _jumpToVisibleSong(String filePath) async {
    final rowH = songRowExtent;
    // The caller has already selected the song's tab; jump on that page's
    // own controller.
    final controller = _controllerFor(ref.read(libraryTabProvider));
    int? settledIndex;
    // Settle loop: the tab switch rebuilds the list asynchronously; wait
    // until the controller is attached and the extent covers the target row.
    // ~2 s max, then we stop trying rather than jump blind.
    var iterations = 0;
    var lastIndex = -1;
    var lastCount = -1;
    for (var i = 0; i < 40; i++) {
      iterations = i + 1;
      if (!mounted) return;
      // Only an AsyncData value is current: `valueOrNull` also returns the
      // previous list while a reload is in flight, and resolving the index
      // against that stale list jumps to the wrong row.
      final async = ref.read(filteredSongsProvider);
      final songs = async is AsyncData<List<Song>> ? async.value : null;
      lastCount = songs?.length ?? -1;
      final index = songs?.indexWhere((s) => s.filePath == filePath) ?? -1;
      lastIndex = index;
      // A list shorter than the viewport never scrolls
      // (`maxScrollExtent == 0`): the target row is already visible, so a
      // zero extent settles too — requiring `extent >= index * rowH`
      // abandoned every locate past row 0 on a short list.
      if (index >= 0 &&
          controller.hasClients &&
          (controller.position.maxScrollExtent == 0 ||
              controller.position.maxScrollExtent >=
                  kLibraryListHeaderHeight + index * rowH)) {
        settledIndex = index;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
    final index = settledIndex;
    DebugLog.instance.info(
      'Retrouver',
      'settle: index=$index (dernier vu=$lastIndex), '
      'lignes=$lastCount, itérations=$iterations, '
      'hasClients=${controller.hasClients}, '
      'extent=${controller.hasClients ? controller.position.maxScrollExtent.toStringAsFixed(0) : 'n/a'}',
    );
    if (index == null || !mounted) {
      DebugLog.instance.info('Retrouver', 'abandon : liste jamais stabilisée');
      return;
    }

    setState(() => _locateIndex = index);
    // The content can swap under us while we waited (a scan landing, a
    // filter clearing): re-resolve against what's on screen right now.
    // Same guard as above: only an AsyncData value is current, a stale
    // `valueOrNull` would move the outline to the wrong row.
    final freshAsync = ref.read(filteredSongsProvider);
    final fresh =
        freshAsync is AsyncData<List<Song>> ? freshAsync.value : null;
    final freshIndex = fresh?.indexWhere((s) => s.filePath == filePath) ?? -1;
    final useIndex = freshIndex >= 0 ? freshIndex : index;
    if (useIndex != index && mounted) setState(() => _locateIndex = useIndex);

    if (controller.hasClients) {
      // The list header (count, Tout lire, Aléatoire) sits above row 0.
      final target = (kLibraryListHeaderHeight + useIndex * rowH)
          .clamp(0.0, controller.position.maxScrollExtent);
      DebugLog.instance.info(
        'Retrouver',
        'saut : index=$useIndex, cible=${target.toStringAsFixed(0)}',
      );
      controller.jumpTo(target);
    } else {
      DebugLog.instance.info('Retrouver', 'abandon : contrôleur détaché');
    }
    // The outline has served its flash: drop it so later rebuilds don't
    // carry a stale one. A cancellable, re-armable timer: a second locate
    // restarts the 2 s, instead of the first timer cutting the second
    // outline short when both target the same track.
    _locateClearTimer?.cancel();
    _locateClearTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _locateIndex == useIndex) {
        setState(() => _locateIndex = -1);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    _scrollControllers = [
      for (var i = 0; i < LyricsStatus.values.length; i++) ScrollController(),
    ];
    _chatScrollController = ScrollController();
    // Bascule liste <-> conversation à la frappe, et vide l'historique quand
    // la croix × vide le champ.
    _searchController.addListener(_onSearchTextChanged);
    _tabController = TabController(
      length: LyricsStatus.values.length,
      vsync: this,
      initialIndex: LyricsStatus.values.indexOf(ref.read(libraryTabProvider)),
    );
    // One listener for both routes in: tapping a tab and swiping between them
    // both end up here, so the provider can never disagree with the indicator.
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) return;
      ref.read(libraryTabProvider.notifier).state =
          LyricsStatus.values[_tabController.index];
    });
    // Two ways in, because neither alone is enough.
    //
    // The platform tells us directly when a share arrives at a running app —
    // that is the reliable one, and the reason a share into an open Musync used
    // to vanish. The lifecycle observer stays as a backstop for the cold start,
    // where the intent is already waiting before Dart has a listener.
    MediaStore.listenForSharedAudio(() => unawaited(_openSharedAudio()));
    WidgetsBinding.instance.addObserver(this);
    // Re-opens the track that was playing when the app was last closed, once
    // the library has loaded and the track can be found by its path. Paused,
    // at the saved position — never on a manual refresh.
    unawaited(_restoreLastPlayed());

    // The scan needs the audio permission, so ask before anything tries to
    // read MediaStore. Post-frame because a permission dialog cannot be raised
    // while the first frame is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestPermissions());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // Swipe-away kill: the 15s periodic save only runs while playing and
      // pause() may never have been called — checkpoint now or the next
      // launch restores a stale position.
      unawaited(
        ref.read(audioPlayerServiceProvider).checkpointPosition().catchError((
          Object _,
        ) {}),
      );
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    // Cheap when there is nothing waiting: the platform hands back an empty
    // list, and this returns immediately.
    unawaited(_openSharedAudio());
    // The user may have granted the audio permission in the system settings
    // while away: re-check quietly and clear the blocked screen if so, without
    // popping another permission dialog.
    if (ref.read(libraryPermissionDeniedProvider) != null) {
      unawaited(_recheckPermissionOnReturn());
    }
  }

  /// Quiet re-check after a trip to the system settings: if audio access is
  /// granted now, take the same path as a granted startup request.
  Future<void> _recheckPermissionOnReturn() async {
    if (!await PermissionService.hasAudioAccess()) return;
    if (!mounted) return;
    ref.read(libraryPermissionDeniedProvider.notifier).state = null;
    ref.invalidate(songListProvider);
    _restoreAttempted = false;
    unawaited(_restoreLastPlayed());
    await _openSharedAudio();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is ModalRoute<void>) appRouteObserver.subscribe(this, route);
  }

  /// Drops keyboard focus whenever another screen goes on top of this one.
  ///
  /// The search field keeps focus otherwise, for the whole trip to the player
  /// and back — and Flutter raises the keyboard again as soon as the field is
  /// rebuilt, so it reappeared over the library with the user having touched
  /// nothing. The keyboard should only ever come up on a deliberate tap.
  ///
  /// Not tied to the individual `pushNamed` calls: six of them leave this screen
  /// and the seventh someone adds later would bring the bug straight back.
  @override
  void didPushNext() => FocusManager.instance.primaryFocus?.unfocus();

  @override
  void dispose() {
    _locateClearTimer?.cancel();
    appRouteObserver.unsubscribe(this);
    MediaStore.stopListeningForSharedAudio();
    WidgetsBinding.instance.removeObserver(this);
    _tabController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    for (final controller in _scrollControllers) {
      controller.dispose();
    }
    _chatScrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final keyboardVisible =
        views.isNotEmpty && views.first.viewInsets.bottom > 0;
    // Only the visible → hidden transition: the system back button dismisses
    // the keyboard without dropping focus, so do it here — otherwise the
    // cursor keeps blinking and the outline stays blue. Reacting to
    // "bottom == 0" alone also fires while the keyboard is *opening* and
    // would unfocus it before it appears.
    if (_keyboardWasVisible &&
        !keyboardVisible &&
        _searchFocusNode.hasFocus) {
      _searchFocusNode.unfocus();
    }
    _keyboardWasVisible = keyboardVisible;
  }

  /// Asks before closing Musync.
  ///
  /// This screen is the root route, so a back gesture here does not go anywhere
  /// — it ends the app. On a phone that gesture is one careless swipe from the
  /// edge, and it is the same swipe used to move between the three tabs, which
  /// makes it easy to trigger by accident.
  ///
  /// Playback itself survives leaving: the audio service keeps going. What is
  /// lost is a scan in progress, a review not yet written, and the place in a
  /// long list — which is enough to be worth one question.
  Future<void> _confirmExit() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.exit_to_app),
        title: const Text('Quitter Musync ?'),
        content: const Text(
          'La lecture en cours continue en arrière-plan. Une recherche par lot '
          'non terminée, elle, sera perdue.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Rester'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Quitter'),
          ),
        ],
      ),
    );

    // `SystemNavigator.pop` rather than popping the route: there is nothing
    // underneath this one, and popping the last route leaves a black window
    // instead of returning to the launcher.
    if (leave == true) await SystemNavigator.pop();
  }

  /// Manual refresh: rescans the library quietly. No snackbar — ignored
  /// files stay visible in the scanner's ignored-files list if needed.
  Future<void> _refreshLibrary() async {
    await ref.read(songListProvider.notifier).refresh();
    if (!mounted) return;
    // The lyrics statuses are re-checked, NOT re-read wholesale: the cache
    // keys each file by its modification time, so a file another app
    // (Musicolet) edited is read again anyway, and the rest are not. Clearing
    // the cache here re-read every file of the library — a long wait that an
    // accidental pull set off.
    ref.invalidate(lyricsStatusProvider);
    // The current track's lyrics are read straight from disk, bypassing
    // every cache.
    ref.invalidate(currentLyricsProvider);
    // The library changed: the path→song index below must be rebuilt
    // against the fresh list.
    _pathIndex = null;
    _pathIndexList = null;
    // Diagnostic for external edits (Musicolet): log exactly which file
    // Musync reads for the current track, so a path mismatch can be ruled
    // in or out from the Journal (Paramètres, long-press the title).
    unawaited(_logCurrentSongFile());
  }

  /// Logs the current song's file identity to the Journal: path, size,
  /// mtime, raw TIT2, and adjacent .lrc presence.
  Future<void> _logCurrentSongFile() async {
    final song = ref.read(currentSongProvider);
    if (song == null) return;
    final path = song.filePath;
    String size = '?';
    String mtime = '?';
    try {
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.notFound) {
        size = '${stat.size}';
        mtime = stat.modified.toIso8601String();
      } else {
        size = 'NOT FOUND';
      }
    } catch (e) {
      size = 'ERR $e';
    }
    String lrc = 'none';
    final dot = path.lastIndexOf('.');
    if (dot >= 0) {
      for (final ext in ['.lrc', '.LRC']) {
        try {
          if (await File('${path.substring(0, dot)}$ext').exists()) {
            lrc = ext;
            break;
          }
        } catch (_) {}
      }
    }
    String rawTitle = '?';
    try {
      rawTitle = (await Id3Reader.readMetadata(path)).title ?? '(no TIT2)';
    } catch (_) {}
    DebugLog.instance.info(
      'Diag',
      'Morceau en cours: ${song.title}\n'
      'Fichier: $path\n'
      'Taille: $size | Modifié: $mtime | .lrc: $lrc\n'
      'TIT2 brut: $rawTitle',
    );
  }

  Future<void> _requestPermissions() async {
    final outcome = await PermissionService.requestStartupPermissions();
    if (!mounted) return;

    if (outcome == PermissionOutcome.granted) {
      // The provider may have already built and failed against a denied
      // permission; rescanning now is what fills the list. A PC asks for no
      // permission: unless it failed, its scan is under way, and a second one
      // would read every folder twice.
      if (!isDesktop || ref.read(songListProvider).hasError) {
        ref.invalidate(songListProvider);
      }
      // The startup restore ran against an unreadable library and gave up;
      // now that the permission is granted, try again.
      _restoreAttempted = false;
      unawaited(_restoreLastPlayed());
      // Only now: a share can't be acted on before the library is readable.
      await _openSharedAudio();
      return;
    }

    ref.read(libraryPermissionDeniedProvider.notifier).state = outcome;
  }

  /// Opens whatever was handed to Musync through the share sheet.
  ///
  /// A share means "find the words for this one". A track without synced
  /// lyrics goes straight into the online search, which reads the file name
  /// first (shared tracks are downloads, and their tags are the unreliable
  /// part); one that is already timed opens in the player.
  ///
  /// The guard covers only the *resolving* of the share, never the screen it
  /// leads to. It used to wrap the navigation as well, and `pushNamed` only
  /// completes when the route is popped — so for as long as the player or the
  /// search was open the guard stayed shut, and a second share arriving in that
  /// time was ignored and left waiting in the queue. That was "sharing several
  /// times in a row does nothing".
  /// Serializes share handling: a share arriving while another is processed
  /// waits its turn instead of being silently dropped.
  ///
  /// The old `_handlingShare` guard dropped every share that landed while the
  /// player (or batch screen) opened by the previous share was still on
  /// screen — `_routeSharedSongs` awaits the pushed route, so the guard stayed
  /// up the whole time and the new arrival never got past it. The routing step
  /// is now detached from the pipeline, so a new share replaces the open
  /// player, as `_routeSharedSongs` always intended.
  Future<void> _sharePipeline = Future.value();

  Future<void> _openSharedAudio() {
    // Startup can reach here twice — once the permission is granted, and again
    // on the first `resumed`. The platform queue drains on the first read; the
    // second pass just finds it empty.
    // The trailing catchError keeps one bad pass from breaking the chain and
    // swallowing every later share — the pass itself already logs.
    _sharePipeline = _sharePipeline
        .then((_) => _drainSharedAudio())
        .catchError((Object _) {});
    return _sharePipeline;
  }

  Future<void> _drainSharedAudio() async {
    try {
      // Never drain the native share queue while the library is unreadable: the
      // first `resumed` fires before the permission grant, and draining now would
      // consume the share only to report "not found" — losing it for good. The
      // post-grant call and later resumes drain normally.
      if (!await PermissionService.hasAudioAccess()) return;

      final songs = await _resolveSharedSongs();
      if (songs.isEmpty || !mounted) return;

      // Detached on purpose: the player screen stays open after this
      // returns, and holding the pipeline across it is what used to swallow
      // every share that followed the first.
      unawaited(
        _routeSharedSongs(songs).catchError((Object e) {
          DebugLog.instance.error(
            'Partage',
            'Routage du partage impossible',
            error: e,
          );
        }),
      );
    } catch (e) {
      // Called via unawaited() from lifecycle hooks and listeners: an
      // exception here has nowhere to go, so log it instead of surfacing
      // as an unhandled async error.
      DebugLog.instance.error(
        'Partage',
        'Ouverture du partage impossible',
        error: e,
      );
    }
  }

  /// Turns the drained share queue into library tracks.
  Future<List<Song>> _resolveSharedSongs() async {
    final (paths: paths, dropped: dropped) = await MediaStore.takeSharedAudio();
    // URIs that couldn't be resolved to files (e.g. from a third-party app's
    // private storage). Reported here — before the early return — so a share
    // with *only* unreadable files still tells the user, instead of the
    // counter surfacing with the next share.
    if (dropped > 0 && mounted) {
      ScaffoldMessenger.of(context).showOnly(
        SnackBar(
          content: Text(
            '$dropped fichier(s) partagé(s) illisible(s) : '
            'format non pris en charge ou accès refusé.',
          ),
        ),
      );
    }
    if (paths.isEmpty || !mounted) return const [];

    final found = <Song>[];
    final unknown = <String>[];
    for (final path in paths) {
      final song = await _findSong(path);
      if (song != null) {
        found.add(song);
      } else {
        unknown.add(path);
      }
    }

    if (unknown.isNotEmpty) {
      // Shared from outside the indexed library — ask MediaStore to look at
      // the files, then scan once more before giving up on them. Rescans run
      // in parallel batches: sequential with a 5s timeout each, a 500-file
      // share would stall here for tens of minutes with zero feedback.
      for (var i = 0; i < unknown.length; i += 8) {
        final batch = unknown.sublist(
          i,
          (i + 8).clamp(0, unknown.length),
        );
        await Future.wait(batch.map(MediaStore.rescan));
        if (!mounted) return const [];
      }
      await ref.read(songListProvider.notifier).refresh();

      final missing = <String>[];
      for (final path in unknown) {
        final song = await _findSong(path);
        if (song != null) {
          found.add(song);
        } else {
          missing.add(path);
        }
      }

      if (!mounted) return const [];
      if (missing.isNotEmpty) {
        // Show all missing files, not just the first — the user shared them
        // all and deserves to know which ones didn't make it.
        final names = missing
            .map((p) => p.split(Platform.pathSeparator).last)
            .take(3)
            .join(', ');
        final more = missing.length > 3 ? ' (+${missing.length - 3} autres)' : '';
        ScaffoldMessenger.of(context).showOnly(
          SnackBar(
            content: Text(
              '${missing.length} fichier(s) non trouvé(s) dans la bibliothèque : '
              '$names$more',
            ),
          ),
        );
      }
    }

    return found;
  }

  /// Sends the shared tracks where they can be worked on.
  Future<void> _routeSharedSongs(List<Song> songs) async {
    final statuses = await ref
        .read(lyricsStatusScannerProvider)
        .statusOfAll(songs.map((song) => song.filePath));
    if (!mounted) return;

    final needSearch = [
      for (final song in songs)
        if ((statuses[song.filePath] ?? LyricsStatus.none) !=
            LyricsStatus.synced)
          song,
    ];

    // A share arriving while another track's player is open replaces it rather
    // than stacking a second one. Only players are closed: the sync editor may
    // hold edits nobody saved, and popping it would drop them.
    final navigator = Navigator.of(context);
    navigator.popUntil((route) => route.settings.name != AppRoutes.player);

    // Every shared track lands in the player: the first plays, the rest queue
    // up behind it — whether or not they already carry synced lyrics. The
    // player screen is about to open: hide the floating bubble right now
    // instead of waiting for the route callbacks, so a share never leaves the
    // bubble sitting on top of "Lecture en cours".
    ref.read(playerScreenVisibleProvider.notifier).state = true;

    // Before navigating, not after: `pushNamed` only completes when the
    // player is popped, so a search started after it would only run once
    // the player is closed. `fetchForShared` re-reads each track's status
    // before searching, so starting it now is safe.
    if (needSearch.isNotEmpty) {
      unawaited(
        ref.read(backgroundLyricsServiceProvider).fetchForShared(needSearch),
      );
    }
    if (songs.length == 1) {
      await openPlayer(context, ref, SongRouteArgs(song: songs.first));
    } else {
      // Before navigating, not after: `pushNamed` only completes when the
      // player is popped, so a SnackBar shown after it was only visible
      // on the way back. Shown here it rides the root ScaffoldMessenger
      // and stays visible over the player.
      ScaffoldMessenger.of(context).showOnly(
        SnackBar(
          content: Text(
            '${songs.length} morceaux partagés : lecture du premier, '
            'les autres sont en file d\u2019attente.',
          ),
        ),
      );
      await openPlayer(
        context,
        ref,
        SongRouteArgs(
          song: songs.first,
          // The whole list, first track included: playSong() resolves the
          // target inside this queue, and a queue that excludes the first
          // track silently skipped it (it played the second one instead).
          queue: songs,
          index: 0,
        ),
      );
    }
  }

  /// Runs a bulk search over whatever the current tab is showing.
  ///
  /// The visible list, not the whole library: the filters are the selection.
  /// Searching the "Sans paroles" tab fills in what is missing; searching
  /// "Simples" looks for timed versions of lyrics that have none.
  Future<void> _startBatch(
    List<Song>? songs, {
    bool filenameFirst = false,
  }) async {
    if (songs == null || songs.isEmpty) return;

    await Navigator.pushNamed(
      context,
      AppRoutes.batch,
      arguments: BatchRequest(songs, filenameFirst: filenameFirst),
    );
    if (!mounted) return;

    // Anything written moved between tabs, so the counts and the list are both
    // out of date.
    ref.invalidate(lyricsStatusProvider);
  }

  /// Path → song index, built once per library list: resolving every
  /// shared path used to re-scan the whole list linearly, so a share of N
  /// files cost O(N × library). Rebuilt when the list instance changes
  /// (the provider hands back a fresh list on refresh) or when
  /// [_refreshLibrary] drops it.
  Map<String, Song>? _pathIndex;
  List<Song>? _pathIndexList;

  Future<Song?> _findSong(String path) async {
    final songs = await ref.read(songListProvider.future);
    if (!identical(songs, _pathIndexList) || _pathIndex == null) {
      _pathIndexList = songs;
      _pathIndex = {for (final song in songs) song.filePath: song};
    }
    return _pathIndex![path];
  }

  @override
  Widget build(BuildContext context) {
    final songsAsync = ref.watch(filteredSongsProvider);
    final permissionIssue = ref.watch(libraryPermissionDeniedProvider);
    final tab = ref.watch(libraryTabProvider);
    final section = ref.watch(librarySectionProvider);
    // The PC side menu writes the tab: the pages follow.
    ref.listen(libraryTabProvider, (_, status) {
      if (isDesktop) _tabController.index = status.index;
    });
    ref.listen(libraryCommandProvider, (_, sent) {
      if (sent != null) _onCommand(sent.command);
    });

    // Tells "this phone has no music" apart from "this tab is empty" — two very
    // different things to say to someone staring at a blank list.
    final libraryIsEmpty =
        ref.watch(songListProvider).valueOrNull?.isEmpty ?? false;

    final selecting = ref.watch(
      librarySelectionProvider.select((s) => s.isNotEmpty),
    );
    final showBatchButton = permissionIssue == null &&
        !selecting &&
        section == LibrarySection.songs &&
        !_showChat &&
        tab != LyricsStatus.synced &&
        (songsAsync.valueOrNull?.isNotEmpty ?? false);

    // The header bottom (search field + tabs) grows with the system font:
    // a fixed 124 overflows past ~2x text scale. Scale it with the text
    // scaler, capped at 2x, and hand it to the app bar so its preferred
    // size and its bottom agree.
    final bottomHeight = (124 *
            MediaQuery.textScalerOf(context).scale(1))
        .clamp(124.0, 248.0)
        .toDouble();

    final startBatch = showBatchButton
        ? () => unawaited(_startBatch(songsAsync.valueOrNull))
        : null;
    final content = permissionIssue != null
        ? _PermissionRequired(
            outcome: permissionIssue,
            onRetry: _requestPermissions,
          )
        // « Morceaux » stays mounted under the other views, so coming
        // back finds each tab where it was scrolled; the other views are
        // built only while shown.
        : IndexedStack(
            index: section == LibrarySection.songs ? 0 : 1,
            children: [
              _songsBody(
                tab: tab,
                libraryIsEmpty: libraryIsEmpty,
                onBatch: startBatch,
              ),
              switch (section) {
                LibrarySection.songs => const SizedBox.shrink(),
                LibrarySection.favorites => const FavoritesSection(),
                LibrarySection.history => const HistorySection(),
              },
            ],
          );

    return PopScope(
      // Never pops on its own: the confirmation decides, and it decides by
      // ending the app rather than by popping a route that has nothing behind
      // it.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Back first closes a multiple selection.
        if (ref.read(librarySelectionProvider).isNotEmpty) {
          ref.read(librarySelectionProvider.notifier).clear();
          return;
        }
        // Back from another view returns to « Morceaux » before it ever
        // offers to leave the app.
        if (_section != LibrarySection.songs) {
          _selectSection(LibrarySection.songs);
          return;
        }
        _confirmExit();
      },
      child: isDesktop
          ? Scaffold(
              body: Column(
                children: [
                  DesktopLibraryHeader(
                    visibleSongs: songsAsync.valueOrNull ?? const [],
                    searchField: _SearchField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      onChatSubmit: _submitChatCommand,
                      onExitChat: _exitChatMode,
                    ),
                    sortButton: const _SortButton(),
                  ),
                  Expanded(child: content),
                ],
              ),
            )
          : Scaffold(
        appBar: permissionIssue != null
            ? null
            : section != LibrarySection.songs
            ? _SectionAppBar(section: section)
            : _LibraryAppBar(
                songsAsync: songsAsync,
                bottomHeight: bottomHeight,
                searchController: _searchController,
                searchFocusNode: _searchFocusNode,
                tabController: _tabController,
                onChatSubmit: _submitChatCommand,
                onExitChat: _exitChatMode,
              ),
        body: content,
        // The screen's main action, where the thumb rests: search the lyrics
        // of what this tab shows. Not on « Synchronisées » (nothing left to
        // find there), not over the chat or the permission screen, and not
        // on an empty tab.
        floatingActionButton: startBatch != null
            ? FloatingActionButton.extended(
                onPressed: startBatch,
                icon: const Icon(Icons.manage_search),
                label: const Text('Chercher les paroles'),
                tooltip: 'Chercher les paroles de cet onglet',
              )
            : null,
        // Mini player above the navigation bar, both in the thumb's reach.
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DockedMiniPlayer(
              onLongPress: _locateCurrentSong,
              bottomSafeArea: permissionIssue != null,
            ),
            if (permissionIssue == null)
              NavigationBar(
                height: 68,
                selectedIndex: section.index,
                onDestinationSelected: (index) =>
                    _selectSection(LibrarySection.values[index]),
                destinations: [
                  for (final section in LibrarySection.values)
                    NavigationDestination(
                      icon: Icon(section.icon),
                      selectedIcon: Icon(section.selectedIcon),
                      label: section.label,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// The « Morceaux » view: the AI chat while a `!` command is on, the three
  /// lyrics-status tabs otherwise.
  Widget _songsBody({
    required LyricsStatus tab,
    required bool libraryIsEmpty,
    required VoidCallback? onBatch,
  }) {
    return _showChat
        ? AiChatView(
            messages: _chatMessages,
            thinking: _chatThinking,
            scrollController: _chatScrollController,
          )
        : TabBarView(
            controller: _tabController,
            // On a PC the side menu changes the list, not a swipe.
            physics: isDesktop ? const NeverScrollableScrollPhysics() : null,
            children: [
              for (final status in LyricsStatus.values)
                _TabSongList(
                  status: status,
                  scrollController: _controllerFor(status),
                  // Only the located song's own tab may flash a
                  // row; a neighbouring page would outline
                  // whatever happens to sit at the same index.
                  highlightIndex: status == tab ? _locateIndex : -1,
                  libraryIsEmpty: libraryIsEmpty,
                  onBatch: isDesktop && status == tab ? onBatch : null,
                  onRefresh: _refreshLibrary,
                  onRetry: () =>
                      ref.read(songListProvider.notifier).refresh(),
                ),
            ],
          );
  }
}

/// The app bar of the Artistes / Albums / Favoris / Historique views: the
/// view's name and Paramètres — plus « Effacer l'historique » on Historique.
class _SectionAppBar extends ConsumerWidget implements PreferredSizeWidget {
  const _SectionAppBar({required this.section});

  final LibrarySection section;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return AppBar(
      title: Text(section.label),
      backgroundColor: scheme.surface,
      actions: [
        if (section == LibrarySection.history)
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Effacer l’historique',
            onPressed: () => confirmClearHistory(context, ref),
          ),
        IconButton(
          icon: const Icon(Icons.settings_outlined),
          tooltip: 'Paramètres',
          onPressed: () => Navigator.pushNamed(context, AppRoutes.settings),
        ),
      ],
    );
  }
}

/// One tab page of the library: its own song list, scrollbar and scroll
/// position.
///
/// The three pages sit side by side in the screen's `TabBarView`, so a
/// horizontal swipe slides the content itself — the same feel as the
/// Settings tabs. Kept alive while a neighbouring tab shows, so swiping
/// back lands exactly where the user left this list.
class _TabSongList extends ConsumerStatefulWidget {
  const _TabSongList({
    required this.status,
    required this.scrollController,
    required this.highlightIndex,
    required this.libraryIsEmpty,
    required this.onRefresh,
    required this.onRetry,
    this.onBatch,
  });

  /// PC: « Chercher les paroles », in the list's header rather than floating
  /// over its rows. Null hides it.
  final VoidCallback? onBatch;

  final LyricsStatus status;
  final ScrollController scrollController;

  /// Row flashing the temporary locate outline, or -1. Only the located
  /// song's own tab ever receives a value other than -1.
  final int highlightIndex;

  /// Tells "this phone has no music" apart from "this tab is empty" — two
  /// very different things to say to someone staring at a blank list.
  final bool libraryIsEmpty;

  final Future<void> Function() onRefresh;
  final VoidCallback onRetry;

  @override
  ConsumerState<_TabSongList> createState() => _TabSongListState();
}

class _TabSongListState extends ConsumerState<_TabSongList>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final songsAsync = ref.watch(filteredSongsForTabProvider(widget.status));
    final query = ref.watch(librarySearchProvider).trim();
    final lyricHits = ref.watch(lyricsSearchMatchesProvider).snippets;
    final selection = ref.watch(librarySelectionProvider);
    final wordsOnly = widget.status == LyricsStatus.synced &&
        ref.watch(syncedWordsOnlyProvider);
    final foldedQuery = foldForSearch(query);
    // The verse is shown only for songs the title and artist did not find.
    String? verseFor(Song song) {
      if (lyricHits.isEmpty) return null;
      final verse = lyricHits[song.filePath];
      if (verse == null || songSearchKey(song).contains(foldedQuery)) {
        return null;
      }
      return verse;
    }

    final hasCurrentSong =
        ref.watch(currentSongProvider.select((s) => s != null));
    final status = widget.status;

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ScrollbarTheme(
        data: ScrollbarThemeData(
          // Musicolet style: grey at rest, coloured while dragged, a touch
          // thicker than the default.
          thickness: WidgetStateProperty.all(8),
          radius: const Radius.circular(4),
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.dragged)) {
              return Theme.of(context).colorScheme.primary;
            }
            return Colors.grey.withValues(alpha: 0.55);
          }),
        ),
        child: Scrollbar(
          controller: widget.scrollController,
          // Always visible and draggable: the fast way through a
          // thousand-track library.
          thumbVisibility: true,
          interactive: true,
          child: CustomScrollView(
            controller: widget.scrollController,
            // Pull-to-refresh must work even when the list fits the
            // viewport: the default ClampingScrollPhysics gives no
            // overscroll then, so a short list could never be refreshed.
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              ...switch (songsAsync) {
                AsyncData(:final value) when value.isEmpty => [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: widget.libraryIsEmpty
                        ? const _EmptyLibrary()
                        : _EmptyTab(
                            tab: status,
                            query: query,
                            wordsOnly:
                                status == LyricsStatus.synced &&
                                ref.watch(syncedWordsOnlyProvider),
                          ),
                  ),
                ],
                AsyncData(:final value) => [
                  // Always there on a non-empty list, at a fixed height:
                  // the locate jump adds it to the row offset.
                  SliverToBoxAdapter(
                    child: _ListHeader(
                      songs: value,
                      query: query,
                      status: status,
                      onBatch: widget.onBatch,
                    ),
                  ),
                  SliverFixedExtentList.builder(
                    // Fixed extent: every row is exactly songRowExtent
                    // tall, so the locate jump is precise.
                    itemExtent: songRowExtent,
                    itemCount: value.length,
                    itemBuilder: (context, index) => SongTile(
                      // The locate-target row flashes a temporary outline
                      // so the eye finds it.
                      highlighted: index == widget.highlightIndex,
                      song: value[index],
                      // Every row in this list shares the tab's status by
                      // construction; showing it keeps a row readable once
                      // it has been scrolled away from its header.
                      status: status,
                      lyricsMatch: verseFor(value[index]),
                      selected: selection.isEmpty
                          ? null
                          : selection.containsKey(value[index].filePath),
                      // A long press opens the selection; while it is open,
                      // a tap adds or removes instead of playing.
                      onLongPress: () {
                        HapticFeedback.selectionClick();
                        ref
                            .read(librarySelectionProvider.notifier)
                            .toggle(value[index]);
                      },
                      onTap: selection.isNotEmpty
                          ? () => ref
                                .read(librarySelectionProvider.notifier)
                                .toggle(value[index])
                          : () => openPlayer(
                              context,
                              ref,
                              SongRouteArgs(
                                song: value[index],
                                queue: value,
                                index: index,
                                queueName: libraryQueueName(
                                  tab: status,
                                  wordsOnly: wordsOnly,
                                  query: query,
                                ),
                              ),
                            ),
                    ),
                  ),
                ],
                AsyncError(:final error) => [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _ScanFailed(error: error, onRetry: widget.onRetry),
                  ),
                ],
                _ => [
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ],
              },
              // Keeps the last song reachable above the mini player — and,
              // on the tabs that carry it, above the floating batch button.
              // Nothing on an empty PC list, or it would scroll for that alone.
              SliverToBoxAdapter(
                child: SizedBox(
                  height: isDesktop
                      ? ((songsAsync.valueOrNull?.isEmpty ?? true) ? 0 : 16)
                      : status != LyricsStatus.synced
                      ? 88
                      : hasCurrentSong
                      ? 8
                      : 24,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _sortLabel(LibrarySort sort) => switch (sort) {
  LibrarySort.title => 'Par titre',
  LibrarySort.artist => 'Par artiste',
  LibrarySort.album => 'Par album',
  LibrarySort.dateAdded => 'Ajoutés récemment',
  LibrarySort.duration => 'Par durée',
};

class _SortButton extends ConsumerWidget {
  const _SortButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<LibrarySort>(
      icon: const Icon(Icons.sort),
      tooltip: 'Trier',
      // The provider and the sort itself were already written and wired
      // into the list — there had simply never been a way to reach them,
      // so the library was stuck on "par titre" without saying so.
      initialValue: ref.watch(librarySortProvider),
      onSelected: (value) =>
          ref.read(librarySortProvider.notifier).state = value,
      itemBuilder: (context) => [
        for (final sort in LibrarySort.values)
          CheckedPopupMenuItem(
            value: sort,
            checked: sort == ref.read(librarySortProvider),
            child: Text(_sortLabel(sort)),
          ),
      ],
    );
  }
}

class _LibraryAppBar extends ConsumerWidget implements PreferredSizeWidget {
  @override
  Size get preferredSize => Size.fromHeight(kToolbarHeight + bottomHeight);
  final AsyncValue<List<Song>> songsAsync;

  /// Height of the header bottom (search field + tabs), scaled with the
  /// system font by the caller: a fixed 124 overflows at a large text
  /// scale, so the size and the bottom below must use the same value.
  final double bottomHeight;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;

  /// Owned by the screen, so a tap and a swipe drive the same indicator.
  final TabController tabController;

  final ValueChanged<String> onChatSubmit;
  final VoidCallback onExitChat;

  const _LibraryAppBar({
    required this.songsAsync,
    this.bottomHeight = 124,
    required this.searchController,
    required this.searchFocusNode,
    required this.tabController,
    required this.onChatSubmit,
    required this.onExitChat,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final counts = ref.watch(lyricsStatusCountsProvider);

    // A plain AppBar, not a sliver: the header lives outside the scrollable
    // so the scrollbar spans exactly the song list — never the header above
    // it, never the mini player below.
    final selection = ref.watch(librarySelectionProvider);
    return AppBar(
      title: selection.isEmpty
          ? const Text('Musync')
          : Text(
              '${selection.length} sélectionné${selection.length > 1 ? 's' : ''}',
            ),
      leading: selection.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.close),
              tooltip: 'Fermer la sélection',
              onPressed: () =>
                  ref.read(librarySelectionProvider.notifier).clear(),
            ),
      backgroundColor: selection.isEmpty
          ? scheme.surface
          : scheme.secondaryContainer,
      actions: selection.isNotEmpty
          ? [
              LibrarySelectionActions(
                visibleSongs: songsAsync.valueOrNull ?? const [],
              ),
            ]
          : [
        // No track count here any more: each tab says it above its list,
        // with Tout lire / Aléatoire, and the tabs carry their own counts.
        // The batch search moved to the floating button, in the thumb's
        // reach — it is this screen's main action (see LibraryScreen.build).
        const _SortButton(),
        IconButton(
          icon: const Icon(Icons.settings_outlined),
          tooltip: 'Paramètres',
          onPressed: () => Navigator.pushNamed(context, AppRoutes.settings),
        ),
      ],
      bottom: PreferredSize(
        // Measured tight at the default text scale: field, padding and tabs
        // come to about 102. [bottomHeight] is that 124 scaled with the
        // system font (capped at 2x by the caller), so a larger font grows
        // the bar instead of overflowing it.
        preferredSize: Size.fromHeight(bottomHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _SearchField(
                controller: searchController,
                focusNode: searchFocusNode,
                onChatSubmit: onChatSubmit,
                onExitChat: onExitChat,
              ),
            ),
            TabBar(
              // Required, and its absence is not a compile error.
              //
              // A TabBar with neither a controller nor a DefaultTabController
              // ancestor throws while building. In release that renders as
              // Flutter's default ErrorWidget — a plain pale rectangle — so the
              // whole app came up as a white screen that never went away, and
              // nothing downstream of this screen ever mounted: no lifecycle
              // observer to collect a share, no mini player, no transport
              // controls.
              //
              // The DefaultTabController that used to supply one was removed
              // when the screen took ownership of the controller, so that
              // swiping and tapping could drive the same indicator. The wiring
              // never followed.
              controller: tabController,
              // No onTap: the controller's listener already writes the change
              // through, and doing it twice would fight the swipe.
              tabs: [
                for (final status in LyricsStatus.values)
                  Tab(
                    height: 46,
                    child: Text(
                      '${lyricsStatusLabel(status)}  ${counts[status]?.toString() ?? '…'}',
                      style: textTheme.labelLarge,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The live filter, with the clear button the spec asks for.
///
/// Listens to the controller rather than holding its own copy of the text, so
/// the clear button appears and disappears without a StatefulWidget whose
/// lifecycle would have to be managed alongside the controller's.
/// Exécute une commande de l'assistant IA (préfixe `!` dans la recherche).

/// Le résultat arrive en snackbar ; les outils à confirmation ouvrent un
/// dialogue qui montre exactement ce qui va se passer, avant exécution.
/// Pas de bouton dédié : le `!` suffit, comme décidé.
/// Dialogue de confirmation : montre exactement ce qui va se passer.
Future<bool?> _confirmAssistantAction(BuildContext context, String preview) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.smart_toy_outlined),
      title: const Text('Confirmer ?'),
      content: Text(preview),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Confirmer'),
        ),
      ],
    ),
  );
}

/// Le texte du champ tel que le filtre bibliothèque doit le voir.
///
/// Une commande IA (`!...`) ne filtre pas la liste : pendant la frappe,
/// le « ! » produirait sinon « Aucun résultat » avant même la soumission.
/// Seul le submit (`onSubmitted`) déclenche l'assistant.
@visibleForTesting
/// The name a library list is kept under among the queues when it plays:
/// the tab (« Synchronisées »), « Mot à mot » when that filter is on, then
/// the search if any — « Mot à mot juice ».
String libraryQueueName({
  required LyricsStatus tab,
  required bool wordsOnly,
  required String query,
}) {
  final base = wordsOnly ? 'Mot à mot' : lyricsStatusLabel(tab);
  final q = query.trim();
  return q.isEmpty ? base : '$base $q';
}

String searchFilterFor(String text) =>
    text.trim().startsWith('!') ? '' : text;

class _SearchField extends ConsumerWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChatSubmit;

  /// Quitte le mode chat : appelé par la croix × (seule sortie possible
  /// une fois la conversation commencée) et par sécurité au submit d'une
  /// recherche sans `!`.
  final VoidCallback onExitChat;

  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.onChatSubmit,
    required this.onExitChat,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => TextField(
        controller: controller,
        focusNode: focusNode,
        // A tap anywhere else drops focus: the cursor goes away, the
        // outline leaves its blue focused state, and the keyboard follows.
        onTapOutside: (_) => focusNode.unfocus(),
        textInputAction: TextInputAction.search,
        onSubmitted: (text) {
          if (text.trim().startsWith('!')) {
            final command = text.trim().substring(1).trim();
            // Le champ garde son texte : le mode chat reste actif pour la
            // suite, et le clavier reste ouvert comme dans un chat normal.
            if (command.isNotEmpty) onChatSubmit(command);
          } else {
            onExitChat();
          }
        },
        onChanged: (text) =>
            ref.read(librarySearchProvider.notifier).state =
                searchFilterFor(text),
        decoration: InputDecoration(
          hintText: isDesktop
              ? 'Rechercher — ! pour l’IA'
              : 'Titre, artiste ou paroles — ! pour l’IA',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: 'Effacer',
                  onPressed: () {
                    // Seule la croix quitte le mode chat : le `!` est
                    // insupprimable au clavier une fois la conversation
                    // commencée, donc elle doit passer par ici.
                    onExitChat();
                    controller.clear();
                    ref.read(librarySearchProvider.notifier).state = '';
                  },
                ),
          filled: true,
          isDense: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(28),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}

/// Height of [_ListHeader]: fixed, so the locate jump can add it to the
/// row offset and still land exactly on the row.
const double kLibraryListHeaderHeight = 56;

/// Header above every non-empty library list: the count, « Tout lire »,
/// « Aléatoire » — and, on a search, a one-tap way to turn the results
/// into a named queue (search « Juice WRLD » → « Créer une file » → a
/// « Juice WRLD » queue).
class _ListHeader extends ConsumerWidget {
  final List<Song> songs;
  final String query;
  final LyricsStatus status;
  final VoidCallback? onBatch;

  const _ListHeader({
    required this.songs,
    required this.query,
    required this.status,
    this.onBatch,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = songs.length;
    final noun = query.isEmpty
        ? 'morceau${count > 1 ? 'x' : ''}'
        : 'résultat${count > 1 ? 's' : ''}';
    final indexing =
        query.isNotEmpty && ref.watch(lyricsSearchMatchesProvider).indexing;
    return SizedBox(
      height: kLibraryListHeaderHeight,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                indexing
                    ? '$count $noun · recherche dans les paroles…'
                    : '$count $noun',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (onBatch != null)
              TextButton.icon(
                onPressed: onBatch,
                icon: const Icon(Icons.manage_search, size: 20),
                label: const Text('Chercher les paroles'),
              ),
            if (status == LyricsStatus.synced) const _WordsOnlyChip(),
            if (query.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.playlist_add),
                tooltip: 'Créer une file avec ces résultats',
                onPressed: () => createQueueFromSongs(
                  context,
                  ref,
                  songs,
                  suggestedName: query,
                ),
              ),
            PlaySongsButtons(
              songs: songs,
              queueName: libraryQueueName(
                tab: status,
                wordsOnly: status == LyricsStatus.synced &&
                    ref.watch(syncedWordsOnlyProvider),
                query: query,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown when a tab has nothing in it — which is not the same as the phone
/// having no music, and not the same as a search that matched nothing.
/// « Mot à mot » on the Synchronisées tab: only the songs whose lyrics are
/// timed word by word (karaoke), the others hidden.
class _WordsOnlyChip extends ConsumerWidget {
  const _WordsOnlyChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(syncedWordsOnlyProvider);
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: FilterChip(
        label: const Text('Mot à mot'),
        tooltip: on
            ? 'Afficher toutes les paroles synchronisées'
            : 'N’afficher que les paroles mot à mot',
        selected: on,
        visualDensity: VisualDensity.compact,
        onSelected: (value) =>
            ref.read(syncedWordsOnlyProvider.notifier).state = value,
      ),
    );
  }
}

class _EmptyTab extends ConsumerWidget {
  final LyricsStatus tab;
  final String query;

  /// The « Mot à mot » filter is on: say so, and offer to lift it — the
  /// header that carries the chip is gone with the list.
  final bool wordsOnly;

  const _EmptyTab({
    required this.tab,
    required this.query,
    this.wordsOnly = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (wordsOnly) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _CenteredMessage(
            icon: Icons.lyrics_outlined,
            title: 'Aucune parole mot à mot',
            message: query.isNotEmpty
                ? 'Aucun morceau mot à mot ne correspond à « $query ».'
                : 'Aucun morceau synchronisé n’a encore de paroles calées '
                      'mot par mot.',
          ),
          TextButton(
            onPressed: () =>
                ref.read(syncedWordsOnlyProvider.notifier).state = false,
            child: const Text('Afficher toutes les synchronisées'),
          ),
        ],
      );
    }
    if (query.isNotEmpty && ref.watch(lyricsSearchMatchesProvider).indexing) {
      return const _CenteredMessage(
        icon: Icons.manage_search,
        title: 'Recherche dans les paroles…',
        message: 'La première recherche lit les paroles de toute la '
            'bibliothèque : quelques secondes.',
      );
    }
    if (query.isNotEmpty) {
      return _CenteredMessage(
        icon: Icons.search_off,
        title: 'Aucun résultat',
        message: 'Aucun morceau de cet onglet ne correspond à « $query ».',
      );
    }

    return _CenteredMessage(
      icon: lyricsStatusIcon(tab),
      title: switch (tab) {
        LyricsStatus.none => 'Tout est déjà couvert',
        LyricsStatus.plain => 'Aucune paroles simples',
        LyricsStatus.synced => 'Aucune paroles synchronisées',
      },
      message: switch (tab) {
        LyricsStatus.none =>
          'Chaque morceau de la bibliothèque a déjà au moins des paroles.',
        LyricsStatus.plain =>
          'Les morceaux dont les paroles ne sont pas encore calées '
              'apparaîtront ici.',
        LyricsStatus.synced =>
          'Calez les paroles d\'un morceau et il viendra se ranger ici.',
      },
    );
  }
}

class _EmptyLibrary extends ConsumerWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (isDesktop) {
      return _CenteredMessage(
        icon: Icons.library_music_outlined,
        title: 'Où est votre musique ?',
        message:
            'Choisissez le dossier qui contient vos morceaux. Vous pourrez '
            'en ajouter d’autres dans Paramètres › Bibliothèque.',
        action: FilledButton.icon(
          onPressed: () => addMusicFolder(context, ref),
          icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          label: const Text('Choisir un dossier'),
        ),
      );
    }
    return const _CenteredMessage(
      icon: Icons.music_off,
      title: 'Aucun morceau trouvé',
      message:
          'Musync n\'a trouvé aucun fichier audio sur cet appareil. '
          'Tirez vers le bas pour relancer l\'analyse.',
    );
  }
}

class _ScanFailed extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;

  const _ScanFailed({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    // The raw exception used to be the whole message — a PlatformException
    // dump is not something to read on a phone. Plain words first; the
    // technical detail stays, small and last, for a bug report (the full
    // error is in Paramètres › Journal too).
    final detail = '$error';
    return _CenteredMessage(
      icon: Icons.error_outline,
      title: 'Analyse impossible',
      message:
          'Musync n’a pas pu lire la musique '
          '${isDesktop ? 'de ce PC' : 'de l’appareil'}. Réessayez ; si '
          'le problème continue, le détail est dans Paramètres › Journal.'
          '\n\nDétail : '
          '${detail.length > 160 ? '${detail.substring(0, 160)}…' : detail}',
      action: FilledButton.icon(
        onPressed: onRetry,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('Réessayer'),
      ),
    );
  }
}

class _PermissionRequired extends StatelessWidget {
  final PermissionOutcome outcome;
  final VoidCallback onRetry;

  const _PermissionRequired({required this.outcome, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final isPermanent = outcome == PermissionOutcome.permanentlyDenied;

    return _CenteredMessage(
      icon: Icons.library_music_outlined,
      title: 'Accès à la musique requis',
      message: isPermanent
          ? 'L\'autorisation a été refusée définitivement. Activez-la dans les '
                'paramètres d\'Android pour que Musync puisse lire votre '
                'bibliothèque.'
          : 'Musync a besoin d\'accéder à vos fichiers audio pour afficher '
                'votre bibliothèque.',
      action: FilledButton.icon(
        onPressed: isPermanent ? PermissionService.openSettings : onRetry,
        icon: Icon(isPermanent ? Icons.settings : Icons.check, size: 18),
        label: Text(isPermanent ? 'Ouvrir les paramètres' : 'Autoriser'),
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  const _CenteredMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: textTheme.titleMedium?.copyWith(color: scheme.onSurface),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 24), action!],
          ],
        ),
      ),
    );
  }
}
