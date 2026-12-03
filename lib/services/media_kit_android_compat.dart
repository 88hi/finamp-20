import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// Wraps [JustAudioMediaKit] on Android so calls that `just_audio` makes only on
/// Android (such as [setAndroidAudioAttributes]) do not throw [UnimplementedError].
class MediaKitAndroidCompatPlatform extends JustAudioPlatform {
  MediaKitAndroidCompatPlatform(this._inner);

  final JustAudioPlatform _inner;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final innerPlayer = await _inner.init(request);
    return _MediaKitAndroidCompatAudioPlayer(request.id, innerPlayer);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) {
    return _inner.disposePlayer(request);
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) {
    return _inner.disposeAllPlayers(request);
  }
}

class _MediaKitAndroidCompatAudioPlayer extends AudioPlayerPlatform {
  _MediaKitAndroidCompatAudioPlayer(super.id, this._inner);

  final AudioPlayerPlatform _inner;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _inner.playbackEventMessageStream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _inner.playerDataMessageStream;

  @override
  Future<LoadResponse> load(LoadRequest request) => _inner.load(request);

  @override
  Future<PlayResponse> play(PlayRequest request) => _inner.play(request);

  @override
  Future<PauseResponse> pause(PauseRequest request) => _inner.pause(request);

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) => _inner.setVolume(request);

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) => _inner.setSpeed(request);

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) => _inner.setPitch(request);

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async {
    return SetSkipSilenceResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) => _inner.setLoopMode(request);

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) => _inner.setShuffleMode(request);

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(SetShuffleOrderRequest request) => _inner.setShuffleOrder(request);

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse> setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async {
    return SetAutomaticallyWaitsToMinimizeStallingResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) => _inner.seek(request);

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(SetAndroidAudioAttributesRequest request) async {
    return SetAndroidAudioAttributesResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    return DisposeResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(ConcatenatingInsertAllRequest request) =>
      _inner.concatenatingInsertAll(request);

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(ConcatenatingRemoveRangeRequest request) =>
      _inner.concatenatingRemoveRange(request);

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(ConcatenatingMoveRequest request) =>
      _inner.concatenatingMove(request);

  @override
  Future<AudioEffectSetEnabledResponse> audioEffectSetEnabled(AudioEffectSetEnabledRequest request) async {
    return AudioEffectSetEnabledResponse();
  }

  @override
  Future<AndroidLoudnessEnhancerSetTargetGainResponse> androidLoudnessEnhancerSetTargetGain(
    AndroidLoudnessEnhancerSetTargetGainRequest request,
  ) async {
    return AndroidLoudnessEnhancerSetTargetGainResponse();
  }
}
