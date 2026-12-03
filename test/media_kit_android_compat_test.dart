import 'dart:async';

import 'package:finamp/services/media_kit_android_compat.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

class _FakeAudioPlayerPlatform extends AudioPlayerPlatform {
  _FakeAudioPlayerPlatform(super.id);

  bool played = false;
  bool paused = false;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => const Stream.empty();

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => const Stream.empty();

  @override
  Future<LoadResponse> load(LoadRequest request) async => LoadResponse(duration: const Duration(minutes: 3));

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    played = true;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    paused = true;
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async => SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async => SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async => SetShuffleModeResponse();

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest request) async => SetShuffleOrderResponse();

  @override
  Future<SeekResponse> seek(SeekRequest request) async => SeekResponse();

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(ConcatenatingInsertAllRequest request) async =>
      ConcatenatingInsertAllResponse();

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(ConcatenatingRemoveRangeRequest request) async =>
      ConcatenatingRemoveRangeResponse();

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(ConcatenatingMoveRequest request) async =>
      ConcatenatingMoveResponse();
}

class _FakeJustAudioPlatform extends JustAudioPlatform {
  final Map<String, _FakeAudioPlayerPlatform> players = {};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayerPlatform(request.id);
    players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    players.remove(request.id);
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async {
    players.clear();
    return DisposeAllPlayersResponse();
  }
}

void main() {
  group('MediaKitAndroidCompatPlatform', () {
    test('handles Android-only just_audio calls safely without UnimplementedError and delegates playback', () async {
      final inner = _FakeJustAudioPlatform();
      final compat = MediaKitAndroidCompatPlatform(inner);

      final player = await compat.init(InitRequest(id: 'test-player'));

      await expectLater(
        player.setAndroidAudioAttributes(SetAndroidAudioAttributesRequest(contentType: 2, flags: 0, usage: 1)),
        completes,
      );
      await expectLater(player.setSkipSilence(SetSkipSilenceRequest(enabled: true)), completes);
      await expectLater(
        player.setAutomaticallyWaitsToMinimizeStalling(SetAutomaticallyWaitsToMinimizeStallingRequest(enabled: true)),
        completes,
      );
      await expectLater(
        player.audioEffectSetEnabled(AudioEffectSetEnabledRequest(type: 'androidLoudnessEnhancer', enabled: true)),
        completes,
      );
      await expectLater(
        player.androidLoudnessEnhancerSetTargetGain(AndroidLoudnessEnhancerSetTargetGainRequest(targetGain: 0.5)),
        completes,
      );

      await player.play(PlayRequest());
      expect(inner.players['test-player']?.played, isTrue);

      await player.pause(PauseRequest());
      expect(inner.players['test-player']?.paused, isTrue);

      await expectLater(player.dispose(DisposeRequest()), completes);
      await compat.disposePlayer(DisposePlayerRequest(id: 'test-player'));
      expect(inner.players, isEmpty);
    });
  });
}
