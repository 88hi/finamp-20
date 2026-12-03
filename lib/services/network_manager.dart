import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/l10n/app_localizations.dart';
import 'package:finamp/services/data_source_service.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:finamp/services/playon_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../models/finamp_models.dart';
import 'finamp_settings_helper.dart';

part 'network_manager.g.dart';

final _networkAutomationLogger = Logger('Network Automation');

enum FinampConnectivityState { localNetwork, cellular, none }

enum ServerPingType { local, remote, active }

List<ConnectivityResult> _latestConnectivity = [];
bool _hasPublishedInitialConnectivity = false;
Timer? _playOnReconnectRetry;
DateTime? _lastNetworkRefreshAt;
_NetworkLifecycleObserver? _lifecycleObserver;

class _NetworkLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(refreshNetworkStatus(recheckTransport: true));
    }
  }
}

bool _isSameConnectivity(List<ConnectivityResult> a, List<ConnectivityResult> b) {
  if (a.length != b.length) return false;
  for (final item in a) {
    if (!b.contains(item)) return false;
  }
  return true;
}

bool _hasUsableTransport(List<ConnectivityResult> results) {
  return results.isNotEmpty && results.any((r) => r != ConnectivityResult.none);
}

Future<void> startNetworkAutomation() async {
  final container = GetIt.instance<ProviderContainer>();
  try {
    _latestConnectivity = await Connectivity().checkConnectivity().timeout(const Duration(seconds: 2));
  } catch (e) {
    _networkAutomationLogger.severe("Error conducting initial connectivity check: $e", e);
    _latestConnectivity = [];
  }

  Connectivity().onConnectivityChanged.listen(_onConnectivityChange);

  if (_lifecycleObserver == null) {
    _lifecycleObserver = _NetworkLifecycleObserver();
    WidgetsBinding.instance.addObserver(_lifecycleObserver!);
  }

  container.listen(setLocalUrlProvider, (_, isLocal) {
    if (isLocal == null) return;
    final user = GetIt.instance<FinampUserHelper>().currentUser;
    if (user == null || user.isLocal == isLocal) return;

    _networkAutomationLogger.info('Setting active server to ${isLocal ? 'local' : 'public'}');
    user.update(newIsLocal: isLocal);
    _schedulePlayOnReconnect();
  }, fireImmediately: true);

  container.listen(setOfflineModeProvider, (_, isOffline) {
    if (isOffline == null || isOffline == FinampSettingsHelper.finampSettings.isOffline) {
      return;
    }
    _networkAutomationLogger.info('Setting offline mode to $isOffline');
    FinampSetters.setIsOffline(isOffline);
    if (!DataSourceService.willShowQueueReloadPrompt(isOffline: isOffline)) {
      GlobalSnackbar.message(
        (context) => AppLocalizations.of(context)!.autoOfflineNotification(isOffline ? 'enabled' : 'disabled'),
      );
    }
  }, fireImmediately: true);

  container.listen(networkConnectivityProvider, (previous, value) {
    final state = value.value;
    if (state == null) return;

    if (previous?.value == FinampConnectivityState.localNetwork &&
        state == FinampConnectivityState.cellular &&
        _getDownloads() > 0 &&
        FinampSettingsHelper.finampSettings.requireWifiForDownloads &&
        (Platform.isAndroid || Platform.isIOS)) {
      GlobalSnackbar.message((context) => AppLocalizations.of(context)!.downloadPaused);
    }

    // Reconnect after every usable transport transition, including a return
    // from mobile data to Wi-Fi where the selected URL may not change.
    if (state != FinampConnectivityState.none) {
      _schedulePlayOnReconnect();
    }
  }, fireImmediately: true);
}

/// Immediately re-evaluates transport and/or server reachability without
/// introducing artificial multi-second waits (e.g. on app resume or after a
/// network failure).
Future<void> refreshNetworkStatus({
  bool recheckTransport = true,
  Duration minInterval = const Duration(seconds: 3),
}) async {
  final now = DateTime.now();
  if (_lastNetworkRefreshAt != null && now.difference(_lastNetworkRefreshAt!) < minInterval) {
    return;
  }
  _lastNetworkRefreshAt = now;

  if (!GetIt.instance.isRegistered<ProviderContainer>()) return;
  final container = GetIt.instance<ProviderContainer>();

  bool transportChanged = false;
  if (recheckTransport) {
    try {
      final latest = await Connectivity().checkConnectivity().timeout(const Duration(seconds: 2));
      if (!_isSameConnectivity(_latestConnectivity, latest)) {
        _latestConnectivity = latest;
        transportChanged = true;
      }
    } catch (e) {
      _networkAutomationLogger.fine("Connectivity recheck failed: $e");
    }
  }

  if (transportChanged) {
    unawaited(GetIt.instance<JellyfinApiHelper>().resetNetworkConnections());
    container.invalidate(networkConnectivityProvider);
  }
  for (final target in ServerPingType.values) {
    container.invalidate(serverReachabilityProvider(target));
  }
}

/// Triggers an immediate server reachability check when an online request fails
/// due to a network-level transport error while Auto-Offline is monitoring
/// reachability.
void notifyNetworkRequestFailure(Object error) {
  final settings = FinampSettingsHelper.finampSettings;
  if (settings.autoOffline != AutoOfflineOption.unreachable ||
      !settings.autoOfflineListenerActive ||
      settings.isOffline) {
    return;
  }
  if (error is SocketException ||
      error is TimeoutException ||
      error is HandshakeException ||
      error is http.ClientException) {
    _networkAutomationLogger.info("Network request failure detected ($error), rechecking server reachability");
    unawaited(refreshNetworkStatus(recheckTransport: true, minInterval: const Duration(seconds: 4)));
  }
}

int _getDownloads() {
  final downloadsService = GetIt.instance<DownloadsService>();
  downloadsService.updateDownloadCounts();
  return downloadsService.downloadCounts['sync']! +
      downloadsService.downloadStatuses[DownloadItemState.enqueued]! +
      downloadsService.downloadStatuses[DownloadItemState.downloading]!;
}

Future<void> _reconnectPlayOnService() async {
  final playOnService = GetIt.instance<PlayOnService>();
  if (!_hasUsableTransport(_latestConnectivity)) {
    playOnService.closeListener();
    return;
  }
  await playOnService.reconnectAfterNetworkChange();
}

void _schedulePlayOnReconnect() {
  _playOnReconnectRetry?.cancel();
  _playOnReconnectRetry = Timer(Duration.zero, () {
    _playOnReconnectRetry = null;
    unawaited(_reconnectPlayOnService());
  });
}

@riverpod
Future<FinampConnectivityState> networkConnectivity(Ref ref) async {
  final results = _latestConnectivity;
  final hasUsable = _hasUsableTransport(results);

  if (!_hasPublishedInitialConnectivity) {
    // Evaluate startup connectivity immediately so online/offline state settles without delay.
    _hasPublishedInitialConnectivity = true;
  } else if (!hasUsable) {
    // Wait briefly when all transports report none to absorb brief Wi-Fi -> cellular hand-off gaps.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
  } else {
    // Brief debounce to coalesce bursty OS callbacks when an active transport is already up.
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }

  final currentResults = _latestConnectivity;
  if (currentResults.contains(ConnectivityResult.ethernet) || currentResults.contains(ConnectivityResult.wifi)) {
    return FinampConnectivityState.localNetwork;
  }
  if (!_hasUsableTransport(currentResults)) return FinampConnectivityState.none;
  return FinampConnectivityState.cellular;
}

@riverpod
Future<bool?> serverReachability(Ref ref, ServerPingType target) async {
  final connectivity = ref.watch(networkConnectivityProvider);
  if (connectivity.isLoading || connectivity.value == null) return null;

  final state = connectivity.requireValue;
  if (state == FinampConnectivityState.none) return false;

  final api = GetIt.instance<JellyfinApiHelper>();
  switch (target) {
    case ServerPingType.local:
      if (state != FinampConnectivityState.localNetwork) return false;
      final user = ref.watch(
        FinampUserHelper.finampCurrentUserProvider.select(
          (u) => (localAddress: u?.localAddress, publicAddress: u?.publicAddress),
        ),
      );
      final local = user.localAddress?.trim() ?? '';
      if (local.isEmpty || local == user.publicAddress?.trim()) {
        return false;
      }
      return api.pingLocalServer();
    case ServerPingType.remote:
      return api.pingPublicServer();
    case ServerPingType.active:
      final user = ref.watch(
        FinampUserHelper.finampCurrentUserProvider.select(
          (u) => (
            preferLocal: u?.preferLocalNetwork ?? false,
            localAddress: u?.localAddress,
            publicAddress: u?.publicAddress,
          ),
        ),
      );
      final local = user.localAddress?.trim() ?? '';
      final hasDistinctLocal =
          user.preferLocal &&
          state == FinampConnectivityState.localNetwork &&
          local.isNotEmpty &&
          local != user.publicAddress?.trim();
      if (hasDistinctLocal) {
        // Probe both local and public endpoints in parallel so falling back to public
        // does not wait sequentially for the local timeout.
        final localReachability = ref.watch(serverReachabilityProvider(ServerPingType.local));
        final remoteReachability = ref.watch(serverReachabilityProvider(ServerPingType.remote));
        if (localReachability.valueOrNull == true) return true;
        if (localReachability.isLoading) return null;
        return remoteReachability.valueOrNull;
      }
      final useLocalUrl = ref.watch(setLocalUrlProvider);
      if (useLocalUrl == null) return null;
      return ref
          .watch(serverReachabilityProvider(useLocalUrl ? ServerPingType.local : ServerPingType.remote))
          .valueOrNull;
  }
}

@riverpod
bool? setOfflineMode(Ref ref) {
  if (!ref.watch(finampSettingsProvider.autoOfflineListenerActive)) return null;

  switch (ref.watch(finampSettingsProvider.autoOffline)) {
    case AutoOfflineOption.disconnected:
      final state = ref.watch(networkConnectivityProvider).value;
      return state == null ? null : state == FinampConnectivityState.none;
    case AutoOfflineOption.network:
      final state = ref.watch(networkConnectivityProvider).value;
      return state == null ? null : state != FinampConnectivityState.localNetwork;
    case AutoOfflineOption.unreachable:
      final reachable = ref.watch(serverReachabilityProvider(ServerPingType.active)).value;
      return reachable == null ? null : !reachable;
    case AutoOfflineOption.disabled:
      return null;
  }
}

@riverpod
bool? setLocalUrl(Ref ref) {
  final user = ref.watch(
    FinampUserHelper.finampCurrentUserProvider.select(
      (u) => u == null ? null : (preferLocalNetwork: u.preferLocalNetwork, localAddress: u.localAddress),
    ),
  );
  if (user == null) return null;
  if (!user.preferLocalNetwork) return false;
  return ref.watch(serverReachabilityProvider(ServerPingType.local)).value;
}

Future<void> _onConnectivityChange(List<ConnectivityResult> connections) async {
  _networkAutomationLogger.info('Network change: ${connections.join(', ')}');
  _latestConnectivity = connections;

  // Drop stale pooled sockets straight away. The background worker handles
  // this as a normal task, so a reset can run while an older request unwinds.
  unawaited(GetIt.instance<JellyfinApiHelper>().resetNetworkConnections());

  final container = GetIt.instance<ProviderContainer>();
  container.invalidate(networkConnectivityProvider);
  // Each family argument is its own provider instance. Refresh every route:
  // local selection, public fail-over and the active-url offline check.
  for (final target in ServerPingType.values) {
    container.invalidate(serverReachabilityProvider(target));
  }

  if (!_hasUsableTransport(connections)) {
    _playOnReconnectRetry?.cancel();
    GetIt.instance<PlayOnService>().closeListener();
  }
}
