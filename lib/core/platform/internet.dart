/// Y a-t-il Internet ? Sur PC, Windows le sait déjà : pas besoin d'attendre
/// la réponse d'un serveur pour apprendre qu'on est hors ligne.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final internetCheckProvider = Provider<InternetCheck>(
  (ref) => const InternetCheck(),
);

/// Whether this PC is off line, for as long as somebody wants to know.
final isOfflineProvider = NotifierProvider.autoDispose<_OfflineNotifier, bool>(
  _OfflineNotifier.new,
);

/// The two ways to know whether there is an Internet.
class InternetCheck {
  const InternetCheck();

  /// What Windows says of its connection, at once. Null when it does not know,
  /// and elsewhere.
  bool? atOnce() => Platform.isWindows ? _windowsHasInternet() : null;

  /// True when the lyrics API host resolves: the device is really online.
  ///
  /// No new dependency for this: resolving the host we are about to call is
  /// the most honest connectivity check there is.
  Future<bool> forSure() async {
    try {
      final addresses = await InternetAddress.lookup(
        'lrclib.net',
      ).timeout(const Duration(seconds: 5));
      return addresses.isNotEmpty;
    } on SocketException catch (_) {
      return false;
    } on TimeoutException catch (_) {
      return false;
    }
  }
}

class _OfflineNotifier extends AutoDisposeNotifier<bool> {
  /// How long a change may go unnoticed.
  static const Duration _every = Duration(seconds: 5);

  late InternetCheck _check;
  bool _isDisposed = false;

  /// Windows sees no Internet, but there is one: some privacy tools keep it
  /// from finding out.
  bool _isMistaken = false;

  @override
  bool build() {
    _check = ref.watch(internetCheckProvider);
    final clock = Timer.periodic(_every, (_) => state = _look());
    ref.onDispose(() {
      _isDisposed = true;
      clock.cancel();
    });
    return _look();
  }

  bool _look() {
    if (_check.atOnce() ?? true) return _isMistaken = false;
    if (!_isMistaken) unawaited(_makeSure());
    return !_isMistaken;
  }

  Future<void> _makeSure() async {
    if (!await _check.forSure() || _isDisposed) return;
    _isMistaken = true;
    state = false;
  }
}

/// NL_NETWORK_CONNECTIVITY_HINT.
final class _Hint extends Struct {
  @Int32()
  external int level;
  @Int32()
  external int cost;
  @Uint8()
  external int isNearDataLimit;
  @Uint8()
  external int isOverDataLimit;
  @Uint8()
  external int isRoaming;
}

typedef _ReadHint = int Function(Pointer<_Hint> hint);

/// Null before the Windows 10 of 2020.
final _ReadHint? _readHint = () {
  const name = 'GetNetworkConnectivityHint';
  final library = DynamicLibrary.open('iphlpapi.dll');
  if (!library.providesSymbol(name)) return null;
  return library
      .lookupFunction<Uint32 Function(Pointer<_Hint> hint), _ReadHint>(name);
}();

bool? _windowsHasInternet() => using((arena) {
  final hint = arena<_Hint>();
  final error = _readHint?.call(hint);
  return error == 0 ? hasInternetAt(hint.ref.level) : null;
});

/// What a NL_NETWORK_CONNECTIVITY_LEVEL_HINT means.
@visibleForTesting
bool? hasInternetAt(int level) => switch (level) {
  // No network, one without Internet, or one that wants a password first.
  1 || 2 || 4 => false,
  3 => true,
  _ => null,
};
