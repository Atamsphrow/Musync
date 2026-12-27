/// PC : la carte graphique — si l'utilisateur la veut, et ce qu'elle vaut pour
/// chaque réseau du karaoké.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:shared_preferences/shared_preferences.dart';

final graphicsCardProvider =
    AsyncNotifierProvider<GraphicsCardNotifier, GraphicsCardState>(
      GraphicsCardNotifier.new,
    );

@immutable
class GraphicsCardState {
  const GraphicsCardState({
    this.module,
    this.isWanted = true,
    this.trials = const {},
    this.isAside = false,
  });

  /// The path of ONNX Runtime's library for graphics cards; null if it is not
  /// there.
  final String? module;

  /// Whether the user lets the karaoke use the card.
  final bool isWanted;

  /// What came of its trials, by network.
  final Map<KaraokeModel, CardTrial> trials;

  /// It has let Musync down since it was started: the processor does it all
  /// until next time.
  final bool isAside;

  /// How [model] may use the card, to be tried with it if it was not yet. Null
  /// to leave everything to the processor.
  CardUse? useFor(KaraokeModel model) {
    final module = this.module;
    if (module == null || !isWanted || isAside || hasNoCard) return null;
    return switch (trials[model]) {
      null => CardUse(module: module),
      final trial when trial.isWorthIt => CardUse(
        module: module,
        trusted: trial.card,
        processorTook: trial.processorTook,
      ),
      _ => null,
    };
  }

  /// Whether a trial showed that there is no card to use on this computer.
  bool get hasNoCard => trials.values.any((trial) => trial.card.isEmpty);

  GraphicsCardState _with({
    bool? isWanted,
    Map<KaraokeModel, CardTrial>? trials,
    bool? isAside,
  }) => GraphicsCardState(
    module: module,
    isWanted: isWanted ?? this.isWanted,
    trials: trials ?? this.trials,
    isAside: isAside ?? this.isAside,
  );
}

class GraphicsCardNotifier extends AsyncNotifier<GraphicsCardState> {
  static const String _wantedKey = 'karaoke_card';
  static const String _trialsKey = 'karaoke_card_trials';

  @override
  Future<GraphicsCardState> build() async {
    final module = File(ref.watch(karaokeLibrariesProvider).graphicsCard);
    if (!module.existsSync()) return const GraphicsCardState();
    final prefs = await SharedPreferences.getInstance();
    return GraphicsCardState(
      module: module.path,
      isWanted: prefs.getBool(_wantedKey) ?? true,
      trials: _trialsIn(prefs.getString(_trialsKey), module),
    );
  }

  /// Lets the karaoke use the card, or not. Asked for again, it is tried
  /// again.
  Future<void> want(bool isWanted) async {
    final state = await future;
    await _save(
      isWanted
          ? state._with(isWanted: true, trials: const {}, isAside: false)
          : state._with(isWanted: false),
    );
  }

  /// Remembers what came of trying the card with [model].
  Future<void> record(KaraokeModel model, CardTrial trial) async {
    DebugLog.instance.info(
      'Karaoké',
      'Carte graphique essayée (${model.name}) : ${jsonEncode(trial)}',
    );
    final state = await future;
    await _save(state._with(trials: {...state.trials, model: trial}));
  }

  /// The card has failed at what it could do: not again before Musync is
  /// started again.
  Future<void> setAside(String error) async {
    DebugLog.instance.error(
      'Karaoké',
      'Carte graphique mise de côté',
      error: error,
    );
    state = AsyncData((await future)._with(isAside: true));
  }

  Future<void> _save(GraphicsCardState next) async {
    state = AsyncData(next);
    final module = next.module;
    if (module == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_wantedKey, next.isWanted);
    await prefs.setString(
      _trialsKey,
      jsonEncode({
        'module': _versionOf(File(module)),
        for (final MapEntry(:key, :value) in next.trials.entries)
          key.name: value,
      }),
    );
  }

  /// The trials [saved], unless they were made with another version of
  /// [module], or otherwise than now.
  static Map<KaraokeModel, CardTrial> _trialsIn(String? saved, File module) {
    final Object? json;
    try {
      json = jsonDecode(saved ?? 'null');
    } on FormatException {
      return const {};
    }
    if (json is! Map || json['module'] != _versionOf(module)) return const {};
    return {
      for (final model in KaraokeModel.values)
        model: ?CardTrial.fromJson(json[model.name]),
    };
  }

  /// Its size tells one version from another. The card is tried together with
  /// the processor: it was on its own before.
  static String _versionOf(File module) => 'ensemble ${module.lengthSync()}';
}
