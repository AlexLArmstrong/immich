import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:immich_mobile/platform/local_image_api.g.dart';
import 'package:logging/logging.dart';
import 'package:native_core/native_core.dart' as native_core;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class LinuxLocalImageApi extends LocalImageApi {
  static final _log = Logger('LinuxLocalImageApi');

  static const _decodedByMpv = {
    '.heic',
    '.heif',
    '.hif',
    '.avif',
    '.dng',
    '.cr2',
    '.cr3',
    '.nef',
    '.arw',
    '.raf',
    '.orf',
    '.rw2',
    '.pef',
    '.srw',
    '.nrw',
    '.raw',
    '.tif',
    '.tiff',
  };

  final _cancelled = <int>{};
  final _frames = _FrameGrabber();

  @override
  Future<Map<String, int>?> requestImage(
    String assetId, {
    required int requestId,
    required int width,
    required int height,
    required bool isVideo,
    required bool preferEncoded,
  }) async {
    try {
      final viaMpv = isVideo || _decodedByMpv.contains(p.extension(assetId).toLowerCase());
      final encoded = viaMpv ? await _frames.frame(assetId) : await File(assetId).readAsBytes();
      if (encoded == null || _cancelled.contains(requestId)) {
        return null;
      }
      if (preferEncoded) {
        return _copyToNative(encoded, (pointer) => {'pointer': pointer.address, 'length': encoded.length});
      }
      return await _decode(encoded, width, height);
    } catch (e) {
      _log.warning('Could not load local ${isVideo ? 'video' : 'image'} $assetId', e);
      return null;
    } finally {
      _cancelled.remove(requestId);
    }
  }

  static Map<String, int> _copyToNative(Uint8List bytes, Map<String, int> Function(Pointer<Uint8> pointer) info) {
    final pointer = malloc<Uint8>(bytes.length);
    pointer.asTypedList(bytes.length).setAll(0, bytes);
    return info(pointer);
  }

  static Future<Map<String, int>?> _decode(Uint8List encoded, int width, int height) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final scale = width > 0 && height > 0
          ? [width / descriptor.width, height / descriptor.height].reduce((a, b) => a > b ? a : b).clamp(0.0, 1.0)
          : 1.0;
      final codec = await descriptor.instantiateCodec(
        targetWidth: (descriptor.width * scale).round().clamp(1, descriptor.width),
        targetHeight: (descriptor.height * scale).round().clamp(1, descriptor.height),
      );
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      try {
        final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (rgba == null) {
          return null;
        }
        final w = image.width;
        final h = image.height;
        return _copyToNative(
          rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
          (pointer) => {'pointer': pointer.address, 'width': w, 'height': h, 'rowBytes': w * 4},
        );
      } finally {
        image.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  @override
  Future<void> cancelRequest(int requestId) async => _cancelled.add(requestId);

  @override
  Future<void> releaseHeldImage() async {}

  @override
  Future<Map<String, int>> getThumbhash(String thumbhash) async {
    final hash = base64.decode(thumbhash);
    final input = malloc<Uint8>(hash.length);
    final width = malloc<Int32>();
    final height = malloc<Int32>();
    try {
      input.asTypedList(hash.length).setAll(0, hash);
      final pixels = native_core.native_core_thumbhash(input, hash.length, width, height);
      if (pixels == nullptr) {
        throw ArgumentError.value(thumbhash, 'thumbhash', 'could not be decoded');
      }
      return {'pointer': pixels.address, 'width': width.value, 'height': height.value, 'rowBytes': width.value * 4};
    } finally {
      malloc
        ..free(input)
        ..free(width)
        ..free(height);
    }
  }
}

class _FrameGrabber {
  static final _log = Logger('LinuxFrameGrabber');

  Future<void> _queue = Future.value();
  final _pending = <String, Future<Uint8List?>>{};

  Future<Uint8List?> frame(String path) => _pending[path] ??= _cachedOrGrabOnce(path);

  Future<Uint8List?> _cachedOrGrabOnce(String path) async {
    try {
      return await _cachedOrGrab(path);
    } finally {
      unawaited(_pending.remove(path));
    }
  }

  Future<Uint8List?> _cachedOrGrab(String path) async {
    final stat = File(path).statSync();
    final key = sha1.convert(utf8.encode('$path:${stat.modified.millisecondsSinceEpoch}')).toString();
    final cached = File(p.join((await getApplicationCacheDirectory()).path, 'local_frames', '$key.jpg'));
    if (cached.existsSync()) {
      return cached.readAsBytes();
    }

    final completer = Completer<Uint8List?>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _grab(path));
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    final bytes = await completer.future;
    if (bytes != null) {
      await cached.parent.create(recursive: true);
      await cached.writeAsBytes(bytes, flush: true);
    }
    return bytes;
  }

  Future<Uint8List?> _grab(String path) async {
    final outputDir = await Directory.systemTemp.createTemp('immich_frame_');
    try {
      final frame = await Isolate.run(() => _Libmpv.open().grab(path, outputDir.path));
      if (frame == null) {
        _log.warning('No picture in $path');
      }
      return frame;
    } catch (e) {
      _log.warning('Could not grab a frame of $path', e);
      return null;
    } finally {
      await outputDir.delete(recursive: true);
    }
  }
}

typedef _MpvHandle = Pointer<Void>;

final class _Libmpv {
  static const _eventShutdown = 1;
  static const _eventEndFile = 7;

  final _MpvHandle Function() _create;
  final int Function(_MpvHandle, Pointer<Utf8>, Pointer<Utf8>) _setOption;
  final int Function(_MpvHandle) _initialize;
  final int Function(_MpvHandle, Pointer<Pointer<Utf8>>) _command;
  final Pointer<Int32> Function(_MpvHandle, double) _waitEvent;
  final void Function(_MpvHandle) _terminateDestroy;

  _Libmpv._(DynamicLibrary lib)
    : _create = lib.lookupFunction<_MpvHandle Function(), _MpvHandle Function()>('mpv_create'),
      _setOption = lib
          .lookupFunction<
            Int32 Function(_MpvHandle, Pointer<Utf8>, Pointer<Utf8>),
            int Function(_MpvHandle, Pointer<Utf8>, Pointer<Utf8>)
          >('mpv_set_option_string'),
      _initialize = lib.lookupFunction<Int32 Function(_MpvHandle), int Function(_MpvHandle)>('mpv_initialize'),
      _command = lib
          .lookupFunction<
            Int32 Function(_MpvHandle, Pointer<Pointer<Utf8>>),
            int Function(_MpvHandle, Pointer<Pointer<Utf8>>)
          >('mpv_command'),
      _waitEvent = lib
          .lookupFunction<Pointer<Int32> Function(_MpvHandle, Double), Pointer<Int32> Function(_MpvHandle, double)>(
            'mpv_wait_event',
          ),
      _terminateDestroy = lib.lookupFunction<Void Function(_MpvHandle), void Function(_MpvHandle)>(
        'mpv_terminate_destroy',
      );

  factory _Libmpv.open() {
    try {
      return _Libmpv._(DynamicLibrary.open('libmpv.so.2'));
    } on ArgumentError {
      return _Libmpv._(DynamicLibrary.open('libmpv.so'));
    }
  }

  Uint8List? grab(String path, String outputDir) {
    final handle = _create();
    if (handle == nullptr) {
      return null;
    }
    try {
      using((arena) {
        Pointer<Utf8> text(String value) => value.toNativeUtf8(allocator: arena);
        for (final MapEntry(:key, :value) in {
          'vo': 'image',
          'vo-image-format': 'jpg',
          'vo-image-jpeg-quality': '90',
          'vo-image-outdir': outputDir,
          'ao': 'null',
          'aid': 'no',
          'sid': 'no',
          'hwdec': 'no',
          'ytdl': 'no',
          'load-scripts': 'no',
          'start': '10%',
          'frames': '1',
        }.entries) {
          _setOption(handle, text(key), text(value));
        }
        if (_initialize(handle) < 0) {
          return;
        }
        final command = arena<Pointer<Utf8>>(3);
        command[0] = text('loadfile');
        command[1] = text(path);
        command[2] = nullptr;
        if (_command(handle, command) < 0) {
          return;
        }
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (DateTime.now().isBefore(deadline)) {
          final event = _waitEvent(handle, 0.5).value;
          if (event == _eventEndFile || event == _eventShutdown) {
            return;
          }
        }
      });
    } finally {
      _terminateDestroy(handle);
    }
    final frames = Directory(outputDir).listSync().whereType<File>().toList();
    return frames.isEmpty ? null : frames.first.readAsBytesSync();
  }
}
