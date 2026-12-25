import 'dart:async';
import 'dart:io';

import 'package:musync/features/desktop/floating/floating_lyrics_window.dart';
import 'package:musync/features/desktop/ui/desktop_shell.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:workmanager/workmanager.dart';

import 'core/platform/desktop.dart';
import 'core/platform/desktop_backends.dart';
import 'core/platform/desktop_binding.dart';
import 'core/router/app_router.dart';
import 'features/lyrics/ui/batch_screen.dart';
import 'core/services/audio_backend_check.dart';
import 'core/services/debug_log.dart';
import 'core/services/home_widget_bridge.dart';
import 'core/services/media_store.dart';
import 'core/utils/snackbar.dart';
import 'core/services/error_capture.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/artwork_scheme_provider.dart';
import 'features/bubble/providers/bubble_provider.dart';
import 'features/bubble/providers/notification_bubble_button.dart';
import 'features/bubble/ui/lyrics_bubble.dart';
import 'features/karaoke/engine/karaoke_worker.dart';
import 'features/player/data/audio_player_service.dart';
import 'features/player/providers/lyrics_provider.dart';
import 'features/settings/providers/lyrics_appearance_provider.dart';
import 'core/ui/keyboard_focus_guard.dart';
import 'features/player/providers/notification_lyric_line.dart';
import 'features/player/providers/player_provider.dart';
import 'features/settings/providers/playback_settings_provider.dart';
import 'features/ai_assistant/data/automation_runner.dart';
import 'features/lyrics/providers/background_lyrics_provider.dart';
import 'features/library/providers/favorites_provider.dart';
import 'features/library/providers/listening_history_provider.dart';
import 'features/lyrics/providers/lyrics_sweep_worker.dart';

/// Wrapped so that nothing thrown during startup goes unrecorded.
///
/// `PlatformDispatcher.instance.onError` covers uncaught errors once the app is
/// up. It does not cover `main` itself, and startup is where the failures with
/// no UI to report them live — a plugin that will not initialise leaves a blank
/// screen and an empty log, which is the position this app was in twice.
void main() => runGuarded(_start);

/// Opens the batch review screen (the « batch search done »
/// notification was tapped). The navigator key lets this fire without
/// a BuildContext; on a cold start the navigator may not exist yet
/// (MaterialApp not built), so this retries for up to 5 s instead of
/// dropping the request and landing on the library.
Future<void> _openBatchReview() async {
  for (var i = 0; i < 10; i++) {
    final nav = appNavigatorKey.currentState;
    if (nav != null) {
      nav.pushNamed(
        AppRoutes.batch,
        arguments: const BatchRequest([], reviewOnly: true),
      );
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

Future<void> _start() async {
  if (isDesktop) DesktopBinding();
  WidgetsFlutterBinding.ensureInitialized();

  // Headless lyrics sweep (WorkManager): the OS can wake the dispatcher with
  // the app closed. Before everything else that can fail; a failure here
  // only costs the background sweep, never the launch.
  if (Platform.isAndroid) {
    try {
      await Workmanager().initialize(lyricsSweepDispatcher);
    } catch (_) {
      // Background sweeps unavailable — the in-app sweep still runs.
    }
  }

  // Tapping the "batch search done" notification asks native to open
  // the review screen. Registered with MediaStore, NOT installed as a
  // handler of its own: a second setMethodCallHandler on that channel
  // would replace (and be replaced by) the library's share listener —
  // which is exactly how this opener used to die. MediaStore owns the
  // channel's single handler and dispatches.
  MediaStore.listenForBatchReview(() => unawaited(_openBatchReview()));

  // Before anything else that can fail. Musync is sideloaded onto a phone that
  // is rarely attached to a laptop, so an exception that only reaches logcat
  // reaches nobody; this routes them into the Settings > Journal panel, where
  // the user can copy a report out.
  DebugLog.install();

  // A crash on the Android side takes the process down before Dart hears about
  // it, so the previous run's is read back from disk here — the only place it
  // can be. Not awaited: it is a file read, and nothing below depends on it.
  unawaited(NativeCrashReport.collect());

  // A build failure has to say what it was.
  //
  // Flutter's default ErrorWidget is the red screen in debug — and in release a
  // plain pale rectangle with no text at all. That is how a single missing
  // TabController became "the app opens white and stays white": the exception
  // was raised, caught by the framework, and rendered as a blank box on the one
  // build anybody actually installs.
  //
  // FlutterError.onError above already writes it to the debug log. This puts it
  // on screen too, because an app that will not start is an app whose log
  // cannot be reached.
  ErrorWidget.builder = (details) => _BuildFailure(details: details);

  // Must run before any AudioPlayer is constructed.
  if (isDesktop) {
    startDesktopBackends();
  } else {
    await _startMediaNotification();
  }

  // The player is built HERE, not on first use.
  //
  // This is the fix for the notification that never appeared. `AudioPlayer`
  // resolves `JustAudioPlatform.instance` when it is constructed and then holds
  // the platform player it was given. Built lazily from the widget tree, it was
  // constructed long after startup — and by then the Activity attaching to
  // audio_service's cached FlutterEngine has re-run the plugin registrant,
  // which sets `JustAudioPlatform.instance` back to the plain
  // `MethodChannelJustAudio`. The player then talked straight to just_audio,
  // played flawlessly, and never told audio_service anything. No notification,
  // no error, nothing in any log.
  //
  // Constructed here it is pinned to the wrapper while the wrapper is
  // demonstrably installed, and nothing that happens to that static afterwards
  // can unwrap it.
  final audioService = AudioPlayerService();
  if (!isDesktop) AudioBackendCheck.report('la construction du lecteur');

  // A banner left over from before the app was backgrounded reads as stuck: its
  // countdown does not run while the engine is paused.
  WidgetsBinding.instance.addObserver(SnackBarLifecycle());

  // Draw behind the system bars; their icon brightness comes from the theme
  // (see AppTheme.fromScheme).
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  runApp(
    ProviderScope(
      overrides: [
        // The pre-built player, so the provider hands out the pinned one rather
        // than making its own later.
        audioPlayerServiceProvider.overrideWith((ref) {
          ref.onDispose(() => unawaited(audioService.dispose()));
          return audioService;
        }),
      ],
      // A provider that throws does not crash anything — it settles into an
      // error state and the screen renders the exception as text. Which is the
      // right behaviour, and exactly why none of it ever reached the Journal:
      // nothing was uncaught, so nothing was reported. A failed library scan or
      // an unreadable settings file was a line of text on screen and nowhere
      // else.
      observers: const [LoggingProviderObserver()],
      child: const MusyncApp(),
    ),
  );
}

/// Installs the background handler behind the media notification, the
/// lock-screen controls and playback once the app leaves the foreground.
Future<void> _startMediaNotification() async {
  try {
    await JustAudioBackground.init(
      androidNotificationChannelId: 'com.atamsphrow.musync.playback',
      androidNotificationChannelName: 'Lecture Musync',
      // A dedicated silhouette. The default is `mipmap/ic_launcher`, which here
      // is an adaptive icon — a layered XML — and Android cannot draw one as a
      // notification's small icon: it keeps only the alpha channel. That is why
      // no media notification appeared at all.
      androidNotificationIcon: 'drawable/ic_notification',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
    );
    DebugLog.instance.info('Audio', 'Service de lecture en arrière-plan prêt');
    // Init returning is not the same as init having worked.
    //
    // The whole notification chain hangs on one fact: has
    // just_audio_background replaced the just_audio platform? If it has not,
    // playback is perfect and nothing is ever announced to the Android service,
    // so no notification can exist — silently. This says which it is.
    AudioBackendCheck.report('la fin de init');
    // Remembered here, because this is the only moment it is provably
    // the wrapper — and it has to be put back later, see
    // AudioBackendCheck.ensureIntercepted.
    AudioBackendCheck.capture();
  } catch (error, stack) {
    // Not fatal: the library still plays, it just loses the notification and
    // the lock-screen controls. Crashing here would cost the user the whole app
    // over a feature they can live without for one session — but it has to be
    // recorded, because a silent loss is exactly what made this hard to see.
    DebugLog.instance.error(
      'Audio',
      'Le service de lecture en arrière-plan n\'a pas démarré : pas de '
          'notification ni de contrôles sur l\'écran verrouillé',
      error: error,
      stackTrace: stack,
    );
  }
}

class MusyncApp extends ConsumerStatefulWidget {
  const MusyncApp({super.key});

  @override
  ConsumerState<MusyncApp> createState() => _MusyncAppState();
}

class _MusyncAppState extends ConsumerState<MusyncApp>
    with WidgetsBindingObserver {
  /// Failures the player hits on its own (an automatic advance onto a deleted
  /// file…), shown as a message wherever the user is.
  StreamSubscription<PlaybackFailure>? _playbackFailures;

  /// The system's light/dark setting, followed when the user picked
  /// « Système » in Apparence.
  Brightness _platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;

  /// The brightness the app renders at: the artwork prewarm below must
  /// compute the scheme the player will actually ask for. Set in initState
  /// — the prewarm's first call runs there, before any build — and kept in
  /// step by [build].
  late Brightness _brightness;

  @override
  void didChangePlatformBrightness() {
    final next = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (next != _platformBrightness && mounted) {
      setState(() => _platformBrightness = next);
    }
  }

  void _showPlaybackFailure(PlaybackFailure failure) {
    final service = ref.read(audioPlayerServiceProvider);
    appMessengerKey.currentState?.showOnly(
      SnackBar(
        content: Text(failure.message),
        duration: const Duration(seconds: 6),
        action: failure.canSkip
            ? SnackBarAction(
                label: 'Suivant',
                onPressed: () =>
                    unawaited(service.next().catchError((Object _) {})),
              )
            : null,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _playbackFailures = ref
        .read(audioPlayerServiceProvider)
        .playbackFailures
        .listen(_showPlaybackFailure);
    // Automatisations phase 2 : reprogramme les alarmes Android au démarrage
    // et arme l'écoute du branchement des écouteurs.
    unawaited(ref.read(automationRunnerProvider).init());
    // Paroles en arrière-plan : un morceau sans paroles (ou en texte seul)
    // écouté assez longtemps se voit proposer une version synchronisée,
    // écrite sans confirmation si la correspondance est sûre.
    ref.read(backgroundLyricsServiceProvider).start();
    // Historique : compte une écoute au-delà de 30 s de lecture.
    ref.read(listeningHistoryRecorderProvider).start();
    // Favoris : suivent leur morceau renommé ou déplacé hors de l'appli.
    ref.read(favoritesReconcilerProvider);
    // Widget d'écran d'accueil (Android) : morceau en cours et commandes.
    startHomeWidgetBridge(ref);
    // Notification : le bouton de la bulle de paroles à la place de Stop.
    startNotificationBubbleButton(ref);
    // La ligne en cours dans la notification (Paramètres › Lecture).
    startNotificationLyricLine(ref);
    // Fondu entre morceaux : le réglage suit le lecteur, chargé ou modifié.
    ref.listenManual(playbackSettingsProvider, (_, settings) {
      ref.read(audioPlayerServiceProvider).trackFade = settings.trackFade;
    }, fireImmediately: true);
    // Ouverture du lecteur sans à-coup : le schéma de couleurs dérivé de
    // la pochette est calculé dès que le morceau change, pas au moment où
    // l'écran monte. Quand il arrivait en pleine transition, tout l'écran
    // se re-thémait d'un coup et l'agrandissement semblait se figer à
    // mi-course. La luminosité de la requête est celle de l'app (réglage
    // Apparence › Thème), comme dans l'écran de lecture.
    // `fireImmediately` couvre le morceau déjà en cours au démarrage : la
    // luminosité est donc résolue ici, avant le premier build (le réglage
    // chargé plus tard, ou un changement de thème, relance le préchauffage
    // depuis build).
    _brightness = _resolveBrightness();
    ref.listenManual(currentSongProvider, (previous, next) {
      if (next == null) return;
      unawaited(warmArtworkScheme(ref, next.id, _brightness));
    }, fireImmediately: true);
  }

  Brightness _resolveBrightness() => effectiveBrightness(
    ref.read(lyricsAppearanceProvider).themePreference,
    _platformBrightness,
  );

  @override
  void dispose() {
    unawaited(_playbackFailures?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // HOME from Lecture en cours changes no route, so without this the
    // bubble would stay hidden; returning must hide it again. A resume also
    // re-checks the real overlay state, in case the x was tapped while its
    // 'closed' message could not reach us.
    final foreground = state == AppLifecycleState.resumed;
    final holder = ref.read(appForegroundProvider.notifier);
    if (holder.state != foreground) {
      holder.state = foreground;
      if (foreground) {
        unawaited(ref.read(lyricsBubbleProvider.notifier).reconcile());
        // Another app may have rewritten the current file's tag while we were
        // away (Musicolet, a tag editor): re-read the lyrics if it did.
        refreshLyricsOnForeground(ref);
        // L'autorisation « par-dessus » a pu être donnée entre-temps.
        unawaited(refreshNotificationBubbleButton(ref));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Read once at startup so a bubble left open by a previous run is picked
    // up again and fed, instead of sitting frozen until the player is opened.
    ref.read(lyricsBubbleProvider);

    // Apparence › Thème. Resolved here rather than left to MaterialApp's
    // themeMode, so the same single theme fills both slots as before: the
    // app follows the setting, never the system behind the user's back.
    final preference = ref.watch(
      lyricsAppearanceProvider.select((a) => a.themePreference),
    );
    final brightness = effectiveBrightness(preference, _platformBrightness);
    if (brightness != _brightness) {
      _brightness = brightness;
      // The stored theme landed (or the user or the system changed it):
      // the scheme warmed so far is for the other brightness.
      final song = ref.read(currentSongProvider);
      if (song != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || brightness != _brightness) return;
          unawaited(warmArtworkScheme(ref, song.id, brightness));
        });
      }
    }

    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        // Publish the dynamic scheme so the floating bubble (separate engine)
        // can follow Material You too — the dark one: the bubble floats over
        // other apps and stays dark whatever the app's theme. Post-frame:
        // modifying a provider during build is not allowed.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final notifier = ref.read(dynamicColorSchemeProvider.notifier);
          if (notifier.state != darkDynamic) notifier.state = darkDynamic;
        });
        // The dynamic schemes are the wallpaper palette on Android 12+, null
        // elsewhere; resolveScheme falls back to the brand seed then.
        final scheme = AppTheme.resolveScheme(
          dynamicScheme: brightness == Brightness.dark
              ? darkDynamic
              : lightDynamic,
          brightness: brightness,
        );
        final theme = AppTheme.fromScheme(scheme);

        return AnnotatedRegion<SystemUiOverlayStyle>(
          // The AppBar applies the style on its own screens; the root
          // region covers the ones without an AppBar (player, library).
          value: AppTheme.overlayStyleFor(scheme),
          child: MaterialApp(
            title: 'Musync',
            debugShowCheckedModeBanner: false,
            // Both slots get the one theme resolved above, so the system
            // setting can never flip the app on its own: only Apparence ›
            // Thème decides — « Système » included, followed through
            // didChangePlatformBrightness.
            theme: theme,
            darkTheme: theme,
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            initialRoute: AppRoutes.library,
            // On a PC the window itself is the home page: the screens open
            // inside it, in its own navigator (see DesktopShell).
            onGenerateRoute: isDesktop
                ? (settings) => MaterialPageRoute<void>(
                    settings: settings,
                    builder: (_) => const DesktopShell(),
                  )
                : AppRouter.generateRoute,
            navigatorObservers: [if (!isDesktop) appRouteObserver],
            scaffoldMessengerKey: isDesktop ? null : appMessengerKey,
            navigatorKey: appNavigatorKey,
            // No field keeps its focus once the keyboard is gone.
            builder: (context, child) {
              final page = KeyboardFocusGuard(
                child: child ?? const SizedBox.shrink(),
              );
              return isDesktop
                  ? PassingMessenger(key: appMessengerKey, child: page)
                  : page;
            },
          ),
        );
      },
    );
  }
}

/// Computes (and thereby caches) the artwork colour scheme for [songId]
/// ahead of the player opening. Errors are the provider's own business —
/// it returns null on undecodable art — so anything still escaping is
/// swallowed here: a failed prewarm must never surface, the player will
/// simply compute the scheme itself, as before.
Future<void> warmArtworkScheme(
  WidgetRef ref,
  int songId,
  Brightness brightness,
) async {
  try {
    await ref.read(
      artworkSchemeProvider(
        ArtworkSchemeRequest(songId: songId, brightness: brightness),
      ).future,
    );
  } catch (_) {
    // Deliberately silent: see above.
  }
}

/// Shown in place of a widget that threw while building.
///
/// Deliberately built from the lowest-level widgets available. This stands in
/// for something that has just failed, possibly above the MaterialApp, so it
/// cannot assume a Directionality, a Theme, or a Scaffold exists — reaching for
/// any of them would replace one blank screen with another.
class _BuildFailure extends StatelessWidget {
  final FlutterErrorDetails details;

  const _BuildFailure({required this.details});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        color: const Color(0xFF1E222A),
        padding: const EdgeInsets.all(24),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Musync n’a pas pu afficher cet écran',
                style: TextStyle(
                  color: Color(0xFFFFB4AB),
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              // Selectable, so the text can be copied out and sent on. The
              // debug panel is unreachable when the failure is at startup.
              SelectableText(
                details.exceptionAsString(),
                style: const TextStyle(
                  color: Color(0xFFE3E3E6),
                  fontSize: 13,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Entry point of the floating lyrics bubble. The overlay plugin starts a
// second Dart isolate at this function, by name — it must stay top-level in
// this file, and the pragma keeps it from being stripped from release builds.
@pragma('vm:entry-point')
void overlayMain() => runApp(const LyricsBubbleApp());

// Same thing for the floating lyrics on Windows, by name too: see
// windows/runner/lyrics_window.cpp.
@pragma('vm:entry-point')
void lyricsWindowMain() => runApp(const FloatingLyricsApp());

// And for the process that takes the voice out of a song, without a window:
// see windows/runner/karaoke_worker.cpp.
@pragma('vm:entry-point')
void karaokeWorkerMain() => unawaited(runKaraokeWorker());
