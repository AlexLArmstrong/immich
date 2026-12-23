import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/infrastructure/linux/linux_network_api.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_video_player/native_video_player.dart';

class LinuxVideoPlayerController extends NativeVideoPlayerController {
  static final _log = Logger('LinuxVideoPlayerController');

  static int _nextId = -1;

  final Player player = Player();
  late final VideoController videoController = VideoController(player);
  final List<StreamSubscription<Object?>> _subscriptions = [];

  VideoSource? _source;
  VideoInfo? _info;
  Duration _duration = Duration.zero;
  int? _width;
  int? _height;
  double _speed = 1;
  double _volume = 1;
  bool _readyNotified = false;

  LinuxVideoPlayerController() : super(_nextId--) {
    _subscriptions.addAll([
      player.stream.duration.listen((duration) {
        _duration = duration;
        _maybeReady();
      }),
      player.stream.width.listen((width) {
        _width = width;
        _maybeReady();
      }),
      player.stream.height.listen((height) {
        _height = height;
        _maybeReady();
      }),
      player.stream.position.listen((position) => onPlaybackPositionChanged.value = position.inMilliseconds),
      player.stream.playing.listen((playing) {
        if (playing) {
          onPlaybackStatusChanged.value = PlaybackStatus.playing;
        } else if (onPlaybackStatusChanged.value == PlaybackStatus.playing) {
          onPlaybackStatusChanged.value = PlaybackStatus.paused;
        }
      }),
      player.stream.completed.listen((completed) {
        if (completed) {
          onPlaybackStatusChanged.value = PlaybackStatus.stopped;
          onPlaybackEnded.notifyListeners();
        }
      }),
      player.stream.error.listen((error) {
        _log.warning('Playback error: $error');
        onError.value = error;
      }),
    ]);
  }

  void _maybeReady() {
    final width = _width;
    final height = _height;
    if (_readyNotified || _source == null || _duration <= Duration.zero || width == null || height == null) {
      return;
    }
    _readyNotified = true;
    _info = VideoInfo(width: width, height: height, duration: _duration.inMilliseconds);
    _log.info('Ready: ${width}x$height, ${_duration.inMilliseconds} ms, ${_source?.type.name} source');
    onPlaybackReady.notifyListeners();
  }

  @override
  VideoSource? get videoSource => _source;

  @override
  VideoInfo? get videoInfo => _info;

  @override
  PlaybackInfo? get playbackInfo {
    final duration = _info?.duration ?? 0;
    final position = onPlaybackPositionChanged.value;
    return PlaybackInfo(
      status: onPlaybackStatusChanged.value,
      position: position,
      positionFraction: duration > 0 ? position / duration : 0,
      speed: _speed,
      volume: _volume,
      error: onError.value,
    );
  }

  @override
  Future<void> loadVideoSource(VideoSource videoSource) async {
    await stop();
    _readyNotified = false;
    _info = null;
    final uri = videoSource.type == VideoSourceType.network ? Uri.parse(videoSource.path) : Uri.file(videoSource.path);
    final headers = <String, String>{
      ...videoSource.headers,
      if (videoSource.type == VideoSourceType.network) ...LinuxNetworkApi.instance.headersFor(uri),
    };
    _source = videoSource;
    await player.open(Media(uri.toString(), httpHeaders: headers), play: false);
  }

  @override
  Future<void> play() async {
    await player.play();
    onPlaybackStatusChanged.value = PlaybackStatus.playing;
  }

  @override
  Future<void> pause() async {
    await player.pause();
    onPlaybackStatusChanged.value = PlaybackStatus.paused;
  }

  @override
  Future<void> stop() async {
    await player.stop();
    onPlaybackStatusChanged.value = PlaybackStatus.stopped;
  }

  @override
  Future<bool> isPlaying() async => player.state.playing;

  @override
  Future<void> seekTo(int milliseconds) async {
    final duration = _info?.duration ?? 0;
    final position = milliseconds.clamp(0, duration > 0 ? duration : milliseconds);
    await player.seek(Duration(milliseconds: position));
    if (onPlaybackStatusChanged.value != PlaybackStatus.playing) {
      onPlaybackPositionChanged.value = position;
    }
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    await player.setRate(speed);
    _speed = speed;
    onPlaybackSpeedChanged.value = speed;
  }

  @override
  Future<void> setVolume(double volume) async {
    await player.setVolume(volume * 100);
    _volume = volume;
    onVolumeChanged.value = volume;
  }

  @override
  Future<void> setLoop(bool loop) => player.setPlaylistMode(loop ? PlaylistMode.single : PlaylistMode.none);

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(player.dispose());
    super.dispose();
  }
}

class LinuxVideoPlayerView extends StatefulWidget {
  final void Function(NativeVideoPlayerController controller) onViewReady;

  const LinuxVideoPlayerView({super.key, required this.onViewReady});

  @override
  State<LinuxVideoPlayerView> createState() => _LinuxVideoPlayerViewState();
}

class _LinuxVideoPlayerViewState extends State<LinuxVideoPlayerView> {
  final _controller = LinuxVideoPlayerController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onViewReady(_controller);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Video(
      controller: _controller.videoController,
      controls: NoVideoControls,
      fill: Colors.transparent,
      wakelock: false,
    );
  }
}
