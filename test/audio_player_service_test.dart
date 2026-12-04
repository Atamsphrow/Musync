import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/audio_player_service.dart';

void main() {
  group('AudioPlayerService.clampSeekBy', () {
    test('leaves a mid-track seek untouched', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: const Duration(seconds: 30),
          delta: const Duration(seconds: 5),
          duration: const Duration(seconds: 60),
        ),
        const Duration(seconds: 35),
      );
    });

    test('lands below the duration when the target reaches it exactly', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: const Duration(seconds: 55),
          delta: const Duration(seconds: 5),
          duration: const Duration(seconds: 60),
        ),
        const Duration(seconds: 59, milliseconds: 750),
      );
    });

    test('lands below the duration when the target overshoots it', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: const Duration(seconds: 58),
          delta: const Duration(seconds: 5),
          duration: const Duration(seconds: 60),
        ),
        const Duration(seconds: 59, milliseconds: 750),
      );
    });

    test('never seeks to exactly the duration', () {
      final result = AudioPlayerService.clampSeekBy(
        position: const Duration(seconds: 59, milliseconds: 900),
        delta: const Duration(seconds: 5),
        duration: const Duration(seconds: 60),
      );
      expect(result < const Duration(seconds: 60), isTrue);
    });

    test('clamps a backward seek below zero to zero', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: const Duration(seconds: 3),
          delta: const Duration(seconds: -5),
          duration: const Duration(seconds: 60),
        ),
        Duration.zero,
      );
    });

    test('passes the target through when the duration is unknown', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: const Duration(seconds: 58),
          delta: const Duration(seconds: 5),
          duration: null,
        ),
        const Duration(seconds: 63),
      );
    });

    test('falls back to zero on a track shorter than the margin', () {
      expect(
        AudioPlayerService.clampSeekBy(
          position: Duration.zero,
          delta: const Duration(seconds: 5),
          duration: const Duration(milliseconds: 100),
        ),
        Duration.zero,
      );
    });
  });

  group('AudioPlayerService.shouldCorrectIndexAnchor', () {
    final now = DateTime(2026, 11, 10);
    bool check({
      int? before = 0, int? after = 1,
      Duration old = const Duration(seconds: 72),
      Duration next = const Duration(seconds: 72),
      bool playing = true, DateTime? lastSeek,
    }) => AudioPlayerService.shouldCorrectIndexAnchor(
      previousIndex: before, currentIndex: after,
      previousPosition: old, currentPosition: next,
      playing: playing, lastServiceSeekAt: lastSeek, now: now,
    );

    test('reanchors a carried position on index change', () {
      expect(check(), isTrue);
    });
    test('new track starting at zero is never re-seeked', () {
      expect(check(next: Duration.zero), isFalse);
    });
    test('manual cross-track seek is trusted', () {
      expect(check(lastSeek: now), isFalse);
    });
    test('same index and paused transitions are ignored', () {
      expect(check(after: 0), isFalse);
      expect(check(playing: false), isFalse);
    });
  });

  group('AudioPlayerService.shouldCorrectLoopAnchor', () {
    final now = DateTime(2026, 10, 30, 1, 0, 0);
    const duration = Duration(minutes: 3);

    bool check({
      Duration prev = const Duration(minutes: 2, seconds: 59),
      Duration event = const Duration(minutes: 1),
      int? prevIndex = 0,
      int? eventIndex = 0,
      bool loop = true,
      Duration? dur = duration,
      bool playing = true,
      DateTime? lastSeek,
    }) =>
        AudioPlayerService.shouldCorrectLoopAnchor(
          prevExtrapolated: prev,
          eventUpdatePosition: event,
          prevIndex: prevIndex,
          eventIndex: eventIndex,
          loopEnabled: loop,
          duration: dur,
          playing: playing,
          lastServiceSeekAt: lastSeek,
          now: now,
        );

    test('fires on a loop with a stale anchor far from the end', () {
      expect(check(), isTrue);
    });

    test('fires on a loop with a stale anchor parked near the end', () {
      // Jump of only one second, but still a backward jump near the end:
      // the stale target was the user pausing at 2:59.
      expect(
        check(event: const Duration(minutes: 2, seconds: 58)),
        isTrue,
      );
    });

    test('ignores a steady event near the end', () {
      // Pause/resume or buffering: same position, no backward jump.
      expect(
        check(event: const Duration(minutes: 2, seconds: 59)),
        isFalse,
      );
    });

    test('ignores its own seek echo', () {
      expect(
        check(lastSeek: now.subtract(const Duration(seconds: 1))),
        isFalse,
      );
    });

    test('ignores a track change', () {
      expect(check(eventIndex: 1), isFalse);
    });

    test('ignores a mid-track backward jump', () {
      // A backward seek mid-song is not a loop: previous position far
      // from the end. L'événement doit être AVANT le précédent (1:00 →
      // 0:30) : avec l'événement par défaut (1:00), prev == event et il
      // n'y avait aucun saut à ignorer — le test ne testait rien.
      expect(
        check(
          prev: const Duration(minutes: 1),
          event: const Duration(seconds: 30),
        ),
        isFalse,
      );
    });

    test('ignores everything when not looping', () {
      expect(check(loop: false), isFalse);
    });

    test('ignores everything when paused', () {
      expect(check(playing: false), isFalse);
    });

    test('ignores everything without a duration', () {
      expect(check(dur: null), isFalse);
    });
  });

  group('AudioPlayerService.isEffectivelyPlaying', () {
    test('a finished queue is not playing, whatever `playing` says', () {
      expect(
        AudioPlayerService.isEffectivelyPlaying(
          playing: true,
          processingState: ProcessingState.completed,
        ),
        isFalse,
      );
    });

    test('ready or buffering while playing counts as playing', () {
      for (final state in [ProcessingState.ready, ProcessingState.buffering]) {
        expect(
          AudioPlayerService.isEffectivelyPlaying(
            playing: true,
            processingState: state,
          ),
          isTrue,
        );
      }
    });

    test('paused is never playing', () {
      expect(
        AudioPlayerService.isEffectivelyPlaying(
          playing: false,
          processingState: ProcessingState.ready,
        ),
        isFalse,
      );
    });
  });

  group('PlaybackFailure', () {
    Song songAt(String path) => Song(
          id: 1,
          title: 'Titre',
          artist: 'Artiste',
          album: 'Album',
          duration: 1000,
          filePath: path,
        );

    test('a file gone from disk reads as missing, with a refresh hint', () {
      final failure = PlaybackFailure.of(
        songAt('/nowhere/at/all/titre.mp3'),
        canSkip: true,
      );
      expect(failure.missingFile, isTrue);
      expect(failure.canSkip, isTrue);
      expect(failure.message, contains('introuvable'));
      expect(failure.message, contains('« Titre »'));
    });

    test('a file still on disk reads as unreadable, not missing', () async {
      final dir = await Directory.systemTemp.createTemp('musync_failure_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/titre.mp3')..writeAsBytesSync([0]);
      final failure = PlaybackFailure.of(songAt(file.path), canSkip: false);
      expect(failure.missingFile, isFalse);
      expect(failure.message, contains('illisible'));
    });

    test('no known track still gives a sentence', () {
      final failure = PlaybackFailure.of(null, canSkip: false);
      expect(failure.missingFile, isFalse);
      expect(failure.message, contains('ce morceau'));
    });
  });

  group('ancre de seek périmée (pause / reprise)', () {
    final now = DateTime(2026, 12, 1, 12);
    bool stale({
      int? prevIndex = 0,
      int? eventIndex = 0,
      int expectedMs = 95000,
      int eventMs = 40000,
      List<int> targets = const [40000],
      DateTime? lastSeek,
    }) => AudioPlayerService.shouldCorrectStaleSeekAnchor(
      prevIndex: prevIndex,
      eventIndex: eventIndex,
      expected: Duration(milliseconds: expectedMs),
      eventUpdatePosition: Duration(milliseconds: eventMs),
      recentSeekTargets: [for (final t in targets) Duration(milliseconds: t)],
      lastServiceSeekAt: lastSeek,
      now: now,
    );

    test('l\'ancien seek rapporté au lieu de la vraie position : corrigé', () {
      // Ligne touchée à 0:40, lecture jusqu'à 1:35, pause : la plateforme
      // annonce 0:40.
      expect(stale(), isTrue);
    });

    test('un vrai saut (notification, autre position) n\'est pas touché', () {
      expect(stale(eventMs: 120000), isFalse);
    });

    test('petit écart : du bruit, pas une ancre périmée', () {
      expect(stale(expectedMs: 40800), isFalse);
    });

    test('notre propre seek en cours : jamais corrigé', () {
      expect(
        stale(lastSeek: now.subtract(const Duration(milliseconds: 500))),
        isFalse,
      );
    });

    test('changement de morceau : relève d\'une autre règle', () {
      expect(stale(eventIndex: 1), isFalse);
    });
  });
}

