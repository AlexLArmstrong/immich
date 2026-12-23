import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:math' show Point;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:http/http.dart' as http;
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:logging/logging.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart' as vmt;

class LinuxMapLibrePlatform extends MapLibrePlatform {
  static final _log = Logger('LinuxMapLibrePlatform');
  static int _nextViewId = 0;

  static void register() {
    if (CurrentPlatform.isLinux) {
      MapLibrePlatform.createInstance = LinuxMapLibrePlatform.new;
    }
  }

  static const _zoomOffset = 1.0;

  final fm.MapController _map = fm.MapController();
  final _revision = ValueNotifier<int>(0);
  final _ready = Completer<void>();
  final _sources = <String, Map<String, dynamic>>{};
  final _layers = <_OverlayLayer>[];
  final _images = <String, ui.Image>{};

  _LoadedStyle? _style;
  Future<void> _styleLoad = Future.value();
  String? _styleString;
  bool _moving = false;
  Timer? _idleTimer;
  Timer? _animation;
  bool _disposed = false;

  fm.MapCamera get _camera => _map.camera;

  void _changed() => _revision.value++;

  CameraPosition _position(fm.MapCamera camera) => CameraPosition(
    target: LatLng(camera.center.latitude, camera.center.longitude),
    zoom: camera.zoom - _zoomOffset,
    bearing: -camera.rotation,
  );

  void _onCameraChanged(fm.MapCamera camera) {
    if (_disposed) {
      return;
    }
    if (!_moving) {
      _moving = true;
      onCameraMoveStartedPlatform(null);
    }
    onCameraMovePlatform(_position(camera));
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(milliseconds: 150), () {
      if (_disposed) {
        return;
      }
      _moving = false;
      onCameraIdlePlatform(_position(_camera));
      onMapIdlePlatform(null);
    });
  }

  Future<void> _loadStyle(String styleString) async {
    _styleString = styleString;
    try {
      _style = await _LoadedStyle.load(styleString);
    } catch (e, s) {
      _log.warning('Could not load map style $styleString', e, s);
      _style = null;
    }
    _changed();
  }

  @override
  Widget buildView(
    Map<String, dynamic> creationParams,
    OnPlatformViewCreatedCallback onPlatformViewCreated,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  ) {
    return _LinuxMapView(platform: this, creationParams: creationParams, onPlatformViewCreated: onPlatformViewCreated);
  }

  @override
  Future<void> initPlatform(int id) async {
    await _ready.future;
    await _styleLoad;
    scheduleMicrotask(() {
      if (!_disposed) {
        onMapStyleLoadedPlatform(null);
      }
    });
  }

  @override
  Future<void> setStyle(String styleString) async {
    _sources.clear();
    _layers.clear();
    await _loadStyle(styleString);
    if (!_disposed) {
      onMapStyleLoadedPlatform(null);
    }
  }

  @override
  Future<String?> getStyle() async => _style == null ? null : jsonEncode(_style!.json);

  @override
  Future<CameraPosition?> queryCameraPosition() async => _position(_camera);

  @override
  Future<CameraPosition?> updateMapOptions(Map<String, dynamic> optionsUpdate) async => _position(_camera);

  @override
  Future<bool?> moveCamera(CameraUpdate cameraUpdate) async {
    final target = _target(cameraUpdate);
    if (target == null) {
      return false;
    }
    _animation?.cancel();
    _map.moveAndRotate(target.center, target.zoom, target.rotation);
    return true;
  }

  @override
  Future<bool?> animateCamera(CameraUpdate cameraUpdate, {Duration? duration}) =>
      _animate(cameraUpdate, duration ?? const Duration(milliseconds: 500));

  @override
  Future<bool> easeCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) async => await _animate(cameraUpdate, duration ?? const Duration(milliseconds: 500)) ?? false;

  Future<bool?> _animate(CameraUpdate cameraUpdate, Duration duration) {
    final target = _target(cameraUpdate);
    if (target == null) {
      return Future.value(false);
    }
    _animation?.cancel();
    final start = _camera;
    final done = Completer<bool>();
    final stopwatch = Stopwatch()..start();
    _animation = Timer.periodic(const Duration(milliseconds: 16), (timer) {
      if (_disposed) {
        timer.cancel();
        done.complete(false);
        return;
      }
      final t = duration.inMicroseconds == 0
          ? 1.0
          : (stopwatch.elapsedMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0);
      final e = Curves.easeInOut.transform(t);
      double lerp(double a, double b) => a + (b - a) * e;
      _map.moveAndRotate(
        ll.LatLng(
          lerp(start.center.latitude, target.center.latitude),
          lerp(start.center.longitude, target.center.longitude),
        ),
        lerp(start.zoom, target.zoom),
        lerp(start.rotation, target.rotation),
      );
      if (t >= 1) {
        timer.cancel();
        done.complete(true);
      }
    });
    return done.future;
  }

  ({ll.LatLng center, double zoom, double rotation})? _target(CameraUpdate update) {
    final target = _unclampedTarget(update);
    if (target == null) {
      return null;
    }
    final options = _map.camera;
    return (
      center: target.center,
      zoom: target.zoom.clamp(options.minZoom ?? 0, options.maxZoom ?? 22 + _zoomOffset),
      rotation: target.rotation,
    );
  }

  ({ll.LatLng center, double zoom, double rotation})? _unclampedTarget(CameraUpdate update) {
    final camera = _camera;
    final json = update.toJson() as List;
    ll.LatLng latLng(dynamic value) => ll.LatLng((value as List)[0].toDouble(), value[1].toDouble());
    double zoom(dynamic value) => (value as num).toDouble() + _zoomOffset;
    final current = (center: camera.center, zoom: camera.zoom, rotation: camera.rotation);
    switch (json[0]) {
      case 'newCameraPosition':
        final position = _cameraFromMap(json[1])!;
        return (
          center: ll.LatLng(position.target.latitude, position.target.longitude),
          zoom: position.zoom + _zoomOffset,
          rotation: -position.bearing,
        );
      case 'newLatLng':
        return (center: latLng(json[1]), zoom: camera.zoom, rotation: camera.rotation);
      case 'newLatLngZoom':
        return (center: latLng(json[1]), zoom: zoom(json[2]), rotation: camera.rotation);
      case 'newLatLngBounds':
        final corners = json[1] as List;
        final fitted = fm.CameraFit.bounds(
          bounds: fm.LatLngBounds(latLng(corners[0]), latLng(corners[1])),
          padding: EdgeInsets.fromLTRB(
            (json[2] as num).toDouble(),
            (json[3] as num).toDouble(),
            (json[4] as num).toDouble(),
            (json[5] as num).toDouble(),
          ),
        ).fit(camera);
        return (center: fitted.center, zoom: fitted.zoom, rotation: camera.rotation);
      case 'scrollBy':
        final origin = camera.latLngToScreenOffset(camera.center);
        final moved = camera.screenOffsetToLatLng(
          origin + Offset((json[1] as num).toDouble(), (json[2] as num).toDouble()),
        );
        return (center: moved, zoom: camera.zoom, rotation: camera.rotation);
      case 'zoomBy':
        return (center: camera.center, zoom: camera.zoom + (json[1] as num).toDouble(), rotation: camera.rotation);
      case 'zoomIn':
        return (center: camera.center, zoom: camera.zoom + 1, rotation: camera.rotation);
      case 'zoomOut':
        return (center: camera.center, zoom: camera.zoom - 1, rotation: camera.rotation);
      case 'zoomTo':
        return (center: camera.center, zoom: zoom(json[1]), rotation: camera.rotation);
      case 'bearingTo':
        return (center: camera.center, zoom: camera.zoom, rotation: -(json[1] as num).toDouble());
      case 'tiltTo':
        return current;
    }
    _log.warning('Unsupported camera update ${json[0]}');
    return null;
  }

  @override
  Future<LatLngBounds> getVisibleRegion() async {
    final bounds = _camera.visibleBounds;
    return LatLngBounds(southwest: LatLng(bounds.south, bounds.west), northeast: LatLng(bounds.north, bounds.east));
  }

  @override
  Future<void> setCameraBounds({
    required double west,
    required double north,
    required double south,
    required double east,
    required int padding,
  }) async {
    await moveCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(southwest: LatLng(south, west), northeast: LatLng(north, east)),
        left: padding.toDouble(),
        top: padding.toDouble(),
        right: padding.toDouble(),
        bottom: padding.toDouble(),
      ),
    );
  }

  @override
  Future<Point> toScreenLocation(LatLng latLng) async {
    final offset = _camera.latLngToScreenOffset(ll.LatLng(latLng.latitude, latLng.longitude));
    return Point(offset.dx, offset.dy);
  }

  @override
  Future<List<Point>> toScreenLocationBatch(Iterable<LatLng> latLngs) async => [
    for (final latLng in latLngs) await toScreenLocation(latLng),
  ];

  @override
  Future<LatLng> toLatLng(Point screenLocation) async {
    final latLng = _camera.screenOffsetToLatLng(Offset(screenLocation.x.toDouble(), screenLocation.y.toDouble()));
    return LatLng(latLng.latitude, latLng.longitude);
  }

  @override
  Future<double> getMetersPerPixelAtLatitude(double latitude) async =>
      40075016.686 * math.cos(latitude * math.pi / 180) / (256 * math.pow(2, _camera.zoom));

  @override
  Future<void> addSource(String sourceId, SourceProperties properties) async {
    final json = properties.toJson();
    _sources[sourceId] = {...json, if (json['data'] is! Map) 'data': _emptyCollection};
    _changed();
  }

  @override
  Future<void> addGeoJsonSource(String sourceId, Map<String, dynamic> geojson, {String? promoteId}) async {
    _sources[sourceId] = {'type': 'geojson', 'data': geojson};
    _changed();
  }

  @override
  Future<void> setGeoJsonSource(String sourceId, Map<String, dynamic> geojson) async {
    _log.fine('Source $sourceId: ${(geojson['features'] as List?)?.length} features');
    (_sources[sourceId] ??= {'type': 'geojson'})['data'] = geojson;
    _changed();
  }

  @override
  Future<bool> editGeoJsonSource(String id, String data) async {
    await setGeoJsonSource(id, jsonDecode(data) as Map<String, dynamic>);
    return true;
  }

  @override
  Future<bool> editGeoJsonUrl(String id, String url) async => false;

  @override
  Future<void> setFeatureForGeoJsonSource(String sourceId, Map<String, dynamic> geojsonFeature) async {
    final data = _sources[sourceId]?['data'];
    if (data is! Map || data['features'] is! List) {
      return;
    }
    final features = List<dynamic>.of(data['features'] as List);
    final index = features.indexWhere((f) => f is Map && f['id'] == geojsonFeature['id']);
    if (index >= 0) {
      features[index] = geojsonFeature;
    } else {
      features.add(geojsonFeature);
    }
    await setGeoJsonSource(sourceId, {...data.cast<String, dynamic>(), 'features': features});
  }

  @override
  Future<void> removeSource(String sourceId) async {
    _sources.remove(sourceId);
    _changed();
  }

  @override
  Future<List> getSourceIds() async => [...?_style?.sources.keys, ..._sources.keys];

  @override
  Future<Map<String, dynamic>?> getSourceProperties(String sourceId) async {
    final source = _sources[sourceId] ?? _style?.sources[sourceId];
    return source == null ? null : (Map<String, dynamic>.of(source)..remove('data'));
  }

  @override
  Future<List> querySourceFeatures(String sourceId, String? sourceLayerId, List<Object>? filter) async =>
      _features(sourceId).toList();

  Iterable<Map<String, dynamic>> _features(String sourceId) sync* {
    final data = _sources[sourceId]?['data'];
    if (data is Map && data['type'] == 'FeatureCollection') {
      yield* (data['features'] as List).whereType<Map>().map((f) => f.cast<String, dynamic>());
    } else if (data is Map && data['type'] == 'Feature') {
      yield data.cast<String, dynamic>();
    }
  }

  void _addLayer(
    _LayerKind kind,
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
  }) {
    _log.fine('Layer $layerId (${kind.name}) on $sourceId');
    _layers.removeWhere((l) => l.id == layerId);
    final layer = _OverlayLayer(
      id: layerId,
      sourceId: sourceId,
      kind: kind,
      properties: Map.of(properties),
      minZoom: minzoom,
      maxZoom: maxzoom,
    );
    final below = belowLayerId == null ? -1 : _layers.indexWhere((l) => l.id == belowLayerId);
    if (below >= 0) {
      _layers.insert(below, layer);
    } else {
      _layers.add(layer);
    }
    _changed();
  }

  @override
  Future<void> addCircleLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async => _addLayer(
    _LayerKind.circle,
    sourceId,
    layerId,
    properties,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
  );

  @override
  Future<void> addSymbolLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async => _addLayer(
    _LayerKind.symbol,
    sourceId,
    layerId,
    properties,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
  );

  @override
  Future<void> addHeatmapLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async => _addLayer(
    _LayerKind.heatmap,
    sourceId,
    layerId,
    properties,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
  );

  @override
  Future<void> addLineLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addFillLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addFillExtrusionLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addRasterLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addHillshadeLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addColorReliefLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
  }) async => _addLayer(_LayerKind.other, sourceId, layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addBackgroundLayer(
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
  }) async => _addLayer(_LayerKind.other, '', layerId, properties, belowLayerId: belowLayerId);

  @override
  Future<void> addLayer(String imageLayerId, String imageSourceId, double? minzoom, double? maxzoom) async =>
      _addLayer(_LayerKind.other, imageSourceId, imageLayerId, const {});

  @override
  Future<void> addLayerBelow(
    String imageLayerId,
    String imageSourceId,
    String belowLayerId,
    double? minzoom,
    double? maxzoom,
  ) async => _addLayer(_LayerKind.other, imageSourceId, imageLayerId, const {}, belowLayerId: belowLayerId);

  @override
  Future<void> removeLayer(String imageLayerId) async {
    _layers.removeWhere((l) => l.id == imageLayerId);
    _changed();
  }

  @override
  Future<void> setLayerProperties(String layerId, Map<String, dynamic> properties) async {
    for (final layer in _layers.where((l) => l.id == layerId)) {
      layer.properties.addAll(properties);
    }
    _changed();
  }

  @override
  Future<List> getLayerIds() async => [...?_style?.layerIds, ..._layers.map((l) => l.id)];

  @override
  Future<Map<String, dynamic>?> getLayerProperties(String layerId) async =>
      _layers.where((l) => l.id == layerId).firstOrNull?.properties;

  @override
  Future<void> setLayerVisibility(String layerId, bool visible) async {
    for (final layer in _layers.where((l) => l.id == layerId)) {
      layer.visible = visible;
    }
    _changed();
  }

  @override
  Future<bool?> getLayerVisibility(String layerId) async => _layers.where((l) => l.id == layerId).firstOrNull?.visible;

  @override
  Future<void> setFilter(String layerId, dynamic filter) async {}

  @override
  Future<dynamic> getFilter(String layerId) async => null;

  @override
  Future<bool> setLayerFilter(String layerId, String filter) async => false;

  @override
  Future<void> addImage(String name, Uint8List bytes, [bool sdf = false]) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    codec.dispose();
    _images.remove(name)?.dispose();
    _images[name] = frame.image;
    _changed();
  }

  @override
  Future<void> addImageSource(String imageSourceId, Uint8List bytes, LatLngQuad coordinates) async {}

  @override
  Future<void> updateImageSource(String imageSourceId, Uint8List? bytes, LatLngQuad? coordinates) async {}

  @override
  Future<List> queryRenderedFeatures(Point<double> point, List<String> layerIds, List<Object>? filter) async =>
      _hitTest(Offset(point.x, point.y), layerIds);

  @override
  Future<List> queryRenderedFeaturesInRect(Rect rect, List<String> layerIds, String? filter) async => [
    for (final layer in _layers.reversed)
      if (layer.drawn && (layerIds.isEmpty || layerIds.contains(layer.id)))
        for (final feature in _features(layer.sourceId))
          if (_pointOf(feature) case final point? when rect.contains(_camera.latLngToScreenOffset(point))) feature,
  ];

  List<Map<String, dynamic>> _hitTest(Offset offset, List<String> layerIds) => [
    for (final layer in _layers.reversed)
      if (layer.drawn && (layerIds.isEmpty || layerIds.contains(layer.id)))
        for (final feature in _features(layer.sourceId))
          if (_pointOf(feature) case final point?
              when (_camera.latLngToScreenOffset(point) - offset).distance <= layer.hitRadius(feature, _images))
            feature,
  ];

  @override
  Future<int> getClusterExpansionZoom(String sourceId, int clusterId) async => _camera.zoom.round();

  @override
  Future<List<Map<String, dynamic>>> getClusterChildren(String sourceId, int clusterId) async => const [];

  @override
  Future<List<Map<String, dynamic>>> getClusterLeaves(
    String sourceId,
    int clusterId, {
    int limit = 10,
    int offset = 0,
  }) async => const [];

  @override
  Future<void> updateMyLocationTrackingMode(MyLocationTrackingMode myLocationTrackingMode) async {}

  @override
  Future<bool> setTrackingCameraOptions({required double tilt, Duration? duration}) async => false;

  @override
  Future<void> setManualLocation(ManualLocationUpdate update) async {}

  @override
  Future<void> matchMapLanguageWithDeviceDefault() async {}

  @override
  void resizeWebMap() {}

  @override
  void forceResizeWebMap() {}

  @override
  Future<void> updateContentInsets(EdgeInsets insets, bool animated) async {}

  @override
  Future<void> setMapLanguage(String language) async {}

  @override
  Future<void> setTelemetryEnabled(bool enabled) async {}

  @override
  Future<bool> getTelemetryEnabled() async => false;

  @override
  Future<void> setMaximumFps(int fps) async {}

  @override
  Future<void> forceOnlineMode() async {}

  @override
  Future<void> pauseMap() async {}

  @override
  Future<void> resumeMap() async {}

  @override
  Future<void> setCustomHeaders(Map<String, String> headers, List<String> filter) async {}

  @override
  Future<Map<String, String>> getCustomHeaders() async => const {};

  @override
  Future invalidateAmbientCache() async {}

  @override
  Future clearAmbientCache() async {}

  @override
  Future<LatLng?> requestMyLocationLatLng() async => null;

  @override
  Future<void> setFeatureState(
    String sourceId,
    String featureId,
    Map<String, dynamic> state, {
    String? sourceLayer,
  }) async {}

  @override
  Future<void> removeFeatureState(String sourceId, {String? featureId, String? stateKey, String? sourceLayer}) async {}

  @override
  Future<Map<String, dynamic>?> getFeatureState(String sourceId, String featureId, {String? sourceLayer}) async => null;

  @override
  Future<void> setSky(SkyProperties sky) async {}

  @override
  Future<void> setTerrain(TerrainProperties? terrain) async {}

  @override
  Future<void> setProjection(Object type) async {}

  @override
  Future<void> setLight(LightProperties light) async {}

  @override
  Future<void> setGlobalStateProperty(String name, Object? value) async {}

  @override
  Future<Size> setWebMapToCustomSize(Size size) async => size;

  @override
  Future<void> waitUntilMapIsIdleAfterMovement() async {
    while (_moving && !_disposed) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  @override
  Future<void> waitUntilMapTilesAreLoaded() async {}

  @override
  Future<Uint8List> takeSnapshot({int? width, int? height}) =>
      Future.error(UnsupportedError('Map snapshots are not available on Linux'));

  @override
  void dispose() {
    _disposed = true;
    _idleTimer?.cancel();
    _animation?.cancel();
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _revision.dispose();
    _map.dispose();
    super.dispose();
  }
}

CameraPosition? _cameraFromMap(Object? json) {
  if (json is! Map || json['target'] is! List) {
    return null;
  }
  final target = json['target'] as List;
  return CameraPosition(
    target: LatLng((target[0] as num).toDouble(), (target[1] as num).toDouble()),
    zoom: (json['zoom'] as num?)?.toDouble() ?? 0,
    bearing: (json['bearing'] as num?)?.toDouble() ?? 0,
    tilt: (json['tilt'] as num?)?.toDouble() ?? 0,
  );
}

const _emptyCollection = {'type': 'FeatureCollection', 'features': <dynamic>[]};

ll.LatLng? _pointOf(Map<String, dynamic> feature) {
  final geometry = feature['geometry'];
  if (geometry is Map && geometry['type'] == 'Point' && geometry['coordinates'] is List) {
    final coordinates = geometry['coordinates'] as List;
    return ll.LatLng((coordinates[1] as num).toDouble(), (coordinates[0] as num).toDouble());
  }
  return null;
}

class _LoadedStyle {
  static final _cache = <String, Future<_LoadedStyle>>{};

  final Map<String, dynamic> json;
  final vmt.Style style;

  _LoadedStyle(this.json, this.style);

  Map<String, Map<String, dynamic>> get sources => {
    for (final MapEntry(:key, :value) in ((json['sources'] as Map?) ?? const {}).entries)
      key as String: (value as Map).cast<String, dynamic>(),
  };

  List<String> get layerIds => [
    for (final layer in (json['layers'] as List?) ?? const []) (layer as Map)['id'] as String,
  ];

  static Future<_LoadedStyle> load(String styleString) async {
    try {
      return await (_cache[styleString] ??= _load(styleString));
    } catch (_) {
      unawaited(_cache.remove(styleString));
      rethrow;
    }
  }

  static Future<_LoadedStyle> _load(String styleString) async {
    final uri = Uri.tryParse(styleString);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      throw ArgumentError.value(styleString, 'styleString', 'only style URLs are supported on Linux');
    }
    final response = await http.get(uri);
    if (response.statusCode != 200) {
      throw HttpException('Style request failed with ${response.statusCode}', uri: uri);
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final style = await vmt.StyleReader(uri: styleString).read();
    return _LoadedStyle(json, style);
  }
}

enum _LayerKind { circle, symbol, heatmap, other }

class _OverlayLayer {
  final String id;
  final String sourceId;
  final _LayerKind kind;
  final Map<String, dynamic> properties;
  final double? minZoom;
  final double? maxZoom;
  bool visible = true;

  _OverlayLayer({
    required this.id,
    required this.sourceId,
    required this.kind,
    required this.properties,
    this.minZoom,
    this.maxZoom,
  });

  bool get drawn => visible && kind != _LayerKind.other;

  bool shownAt(double maplibreZoom) =>
      (minZoom == null || maplibreZoom >= minZoom!) && (maxZoom == null || maplibreZoom < maxZoom!);

  Object? value(String key, Map<String, dynamic> feature) {
    final value = properties[key];
    if (value is List && value.isNotEmpty) {
      switch (value[0]) {
        case 'get':
          return (feature['properties'] as Map?)?[value[1]];
        case 'literal':
          return value[1];
      }
    }
    return value;
  }

  double number(String key, Map<String, dynamic> feature, double fallback) =>
      (value(key, feature) as num?)?.toDouble() ?? fallback;

  Color color(String key, Map<String, dynamic> feature, Color fallback) => _parseColor(value(key, feature)) ?? fallback;

  double hitRadius(Map<String, dynamic> feature, Map<String, ui.Image> images) {
    switch (kind) {
      case _LayerKind.circle:
        return number('circle-radius', feature, 5) + number('circle-stroke-width', feature, 0);
      case _LayerKind.symbol:
        final image = images[value('icon-image', feature)];
        final size = number('icon-size', feature, 1);
        return image == null ? 0 : math.max(image.width, image.height) * size / 2;
      case _LayerKind.heatmap:
      case _LayerKind.other:
        return 0;
    }
  }
}

Color? _parseColor(Object? value) {
  if (value is! String) {
    return null;
  }
  final text = value.trim().toLowerCase();
  if (text.startsWith('#')) {
    var hex = text.substring(1);
    if (hex.length == 3 || hex.length == 4) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) {
      return null;
    }
    return hex.length == 8 ? Color(((parsed & 0xff) << 24) | (parsed >> 8)) : Color(0xff000000 | parsed);
  }
  final match = RegExp(r'^rgba?\(([^)]*)\)$').firstMatch(text);
  if (match != null) {
    final parts = match.group(1)!.split(',').map((p) => double.tryParse(p.trim()) ?? 0).toList();
    if (parts.length >= 3) {
      return Color.fromRGBO(
        parts[0].round(),
        parts[1].round(),
        parts[2].round(),
        parts.length > 3 ? parts[3].clamp(0.0, 1.0) : 1,
      );
    }
  }
  return switch (text) {
    'white' => Colors.white,
    'black' => Colors.black,
    'red' => Colors.red,
    'blue' => Colors.blue,
    'green' => Colors.green,
    'transparent' => Colors.transparent,
    _ => null,
  };
}

class _LinuxMapView extends StatefulWidget {
  final LinuxMapLibrePlatform platform;
  final Map<String, dynamic> creationParams;
  final OnPlatformViewCreatedCallback onPlatformViewCreated;

  const _LinuxMapView({required this.platform, required this.creationParams, required this.onPlatformViewCreated});

  @override
  State<_LinuxMapView> createState() => _LinuxMapViewState();
}

class _LinuxMapViewState extends State<_LinuxMapView> {
  late final CameraPosition? _initialCamera = _cameraFromMap(widget.creationParams['initialCameraPosition']);

  LinuxMapLibrePlatform get _platform => widget.platform;

  Map<String, dynamic> get _options => (widget.creationParams['options'] as Map?)?.cast<String, dynamic>() ?? const {};

  @override
  void initState() {
    super.initState();
    widget.onPlatformViewCreated(LinuxMapLibrePlatform._nextViewId++);
    final styleString = widget.creationParams['styleString'] as String?;
    if (styleString != null) {
      _platform._styleLoad = _platform._loadStyle(styleString);
    }
  }

  int get _flags {
    final drag = widget.creationParams['dragEnabled'] != false && _options['scrollGesturesEnabled'] != false;
    final zoom = _options['zoomGesturesEnabled'] != false;
    final rotate = _options['rotateGesturesEnabled'] == true;
    final doubleTap = _options['doubleClickZoomEnabled'] != false && zoom;
    return (drag ? fm.InteractiveFlag.drag | fm.InteractiveFlag.flingAnimation : 0) |
        (zoom ? fm.InteractiveFlag.pinchZoom | fm.InteractiveFlag.scrollWheelZoom | fm.InteractiveFlag.pinchMove : 0) |
        (doubleTap ? fm.InteractiveFlag.doubleTapZoom : 0) |
        (rotate ? fm.InteractiveFlag.rotate : 0);
  }

  void _onTap(fm.TapPosition position, ll.LatLng latLng, {bool long = false}) {
    final point = Point<double>(position.relative?.dx ?? 0, position.relative?.dy ?? 0);
    final hits = _platform._hitTest(Offset(point.x, point.y), const []);
    if (hits.isNotEmpty && !long) {
      final feature = hits.first;
      _platform.onFeatureTappedPlatform({
        'id': feature['id'] ?? (feature['properties'] as Map?)?['id'],
        'point': point,
        'latLng': LatLng(latLng.latitude, latLng.longitude),
        'layerId': '',
      });
    }
    final payload = {'point': point, 'latLng': LatLng(latLng.latitude, latLng.longitude)};
    if (long) {
      _platform.onMapLongClickPlatform(payload);
    } else {
      _platform.onMapClickPlatform(payload);
    }
  }

  @override
  Widget build(BuildContext context) {
    final camera = _initialCamera;
    final zoomPreference = _options['minMaxZoomPreference'] as List?;
    return LayoutBuilder(
      builder: (context, constraints) => ValueListenableBuilder<int>(
        valueListenable: _platform._revision,
        builder: (context, _, _) {
          final style = _platform._style;
          final side = math.max(constraints.maxWidth, constraints.maxHeight);
          final fillZoom = side.isFinite && side > 256 ? math.log(side / 256) / math.ln2 : 0.0;
          final minZoom = math.max(
            fillZoom,
            ((zoomPreference?[0] as num?)?.toDouble() ?? 0) + LinuxMapLibrePlatform._zoomOffset,
          );
          return ClipRect(
            child: fm.FlutterMap(
              mapController: _platform._map,
              options: fm.MapOptions(
                initialCenter: camera == null
                    ? const ll.LatLng(0, 0)
                    : ll.LatLng(camera.target.latitude, camera.target.longitude),
                initialZoom: math.max(minZoom, (camera?.zoom ?? 0) + LinuxMapLibrePlatform._zoomOffset),
                initialRotation: -(camera?.bearing ?? 0),
                minZoom: minZoom,
                maxZoom: ((zoomPreference?[1] as num?)?.toDouble() ?? 21) + LinuxMapLibrePlatform._zoomOffset,
                backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
                interactionOptions: fm.InteractionOptions(flags: _flags),
                onTap: _onTap,
                onLongPress: (position, latLng) => _onTap(position, latLng, long: true),
                onPositionChanged: (camera, _) => _platform._onCameraChanged(camera),
                onMapReady: () {
                  if (!_platform._ready.isCompleted) {
                    _platform._ready.complete();
                  }
                },
              ),
              children: [
                if (style != null)
                  vmt.VectorTileLayer(
                    key: ValueKey(_platform._styleString),
                    theme: style.style.theme,
                    sprites: style.style.sprites,
                    tileProviders: style.style.providers,
                    tileOffset: vmt.TileOffset.mapbox,
                    layerMode: vmt.VectorTileLayerMode.vector,
                  ),
                _OverlayFeatures(platform: _platform),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _OverlayFeatures extends StatelessWidget {
  final LinuxMapLibrePlatform platform;

  const _OverlayFeatures({required this.platform});

  @override
  Widget build(BuildContext context) {
    final camera = fm.MapCamera.of(context);
    return IgnorePointer(
      child: CustomPaint(
        size: Size.infinite,
        painter: _OverlayPainter(
          camera: camera,
          layers: platform._layers.where((l) => l.drawn).toList(),
          features: platform._features,
          images: platform._images,
        ),
      ),
    );
  }
}

class _OverlayPainter extends CustomPainter {
  final fm.MapCamera camera;
  final List<_OverlayLayer> layers;
  final Iterable<Map<String, dynamic>> Function(String sourceId) features;
  final Map<String, ui.Image> images;

  _OverlayPainter({required this.camera, required this.layers, required this.features, required this.images});

  @override
  void paint(Canvas canvas, Size size) {
    final maplibreZoom = camera.zoom - LinuxMapLibrePlatform._zoomOffset;
    final bounds = Offset.zero & size;
    for (final layer in layers) {
      if (!layer.shownAt(maplibreZoom)) {
        continue;
      }
      for (final feature in features(layer.sourceId)) {
        final point = _pointOf(feature);
        if (point == null) {
          continue;
        }
        final offset = camera.latLngToScreenOffset(point);
        if (!bounds.inflate(64).contains(offset)) {
          continue;
        }
        switch (layer.kind) {
          case _LayerKind.circle:
            _paintCircle(canvas, layer, feature, offset);
          case _LayerKind.heatmap:
            _paintHeat(canvas, layer, feature, offset);
          case _LayerKind.symbol:
            _paintSymbol(canvas, layer, feature, offset);
          case _LayerKind.other:
            break;
        }
      }
    }
  }

  void _paintCircle(Canvas canvas, _OverlayLayer layer, Map<String, dynamic> feature, Offset offset) {
    final radius = layer.number('circle-radius', feature, 5);
    final opacity = layer.number('circle-opacity', feature, 1);
    final blur = layer.number('circle-blur', feature, 0);
    final fill = Paint()
      ..color = layer.color('circle-color', feature, Colors.black).withValues(alpha: opacity)
      ..maskFilter = blur > 0 ? MaskFilter.blur(BlurStyle.normal, radius * blur / 2) : null;
    canvas.drawCircle(offset, radius, fill);
    final strokeWidth = layer.number('circle-stroke-width', feature, 0);
    if (strokeWidth > 0) {
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..color = layer
            .color('circle-stroke-color', feature, Colors.black)
            .withValues(alpha: layer.number('circle-stroke-opacity', feature, 1));
      canvas.drawCircle(offset, radius, stroke);
    }
  }

  void _paintHeat(Canvas canvas, _OverlayLayer layer, Map<String, dynamic> feature, Offset offset) {
    final radius = layer.number('heatmap-radius', feature, 30) / 2;
    final opacity = layer.number('heatmap-opacity', feature, 1);
    final paint = Paint()
      ..shader = ui.Gradient.radial(offset, radius, [
        Colors.deepOrange.withValues(alpha: 0.5 * opacity),
        Colors.deepOrange.withValues(alpha: 0),
      ]);
    canvas.drawCircle(offset, radius, paint);
  }

  void _paintSymbol(Canvas canvas, _OverlayLayer layer, Map<String, dynamic> feature, Offset offset) {
    final image = images[layer.value('icon-image', feature)];
    if (image != null) {
      final scale = layer.number('icon-size', feature, 1);
      final size = Size(image.width * scale, image.height * scale);
      final iconOffset = layer.value('icon-offset', feature);
      final shift = iconOffset is List && iconOffset.length == 2
          ? Offset((iconOffset[0] as num).toDouble() * scale, (iconOffset[1] as num).toDouble() * scale)
          : Offset.zero;
      final anchor = switch (layer.value('icon-anchor', feature)) {
        'bottom' => Offset(size.width / 2, size.height),
        'top' => Offset(size.width / 2, 0),
        'left' => Offset(0, size.height / 2),
        'right' => Offset(size.width, size.height / 2),
        'top-left' => Offset.zero,
        'top-right' => Offset(size.width, 0),
        'bottom-left' => Offset(0, size.height),
        'bottom-right' => Offset(size.width, size.height),
        _ => Offset(size.width / 2, size.height / 2),
      };
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Colors.white.withValues(alpha: layer.number('icon-opacity', feature, 1));
      canvas.drawImageRect(
        image,
        Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
        (offset - anchor + shift) & size,
        paint,
      );
    }
    final text = layer.value('text-field', feature);
    if (text is String && text.isNotEmpty) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: layer.number('text-size', feature, 16),
            color: layer.color('text-color', feature, Colors.black),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, offset - Offset(painter.width / 2, painter.height / 2));
      painter.dispose();
    }
  }

  @override
  bool shouldRepaint(_OverlayPainter oldDelegate) => true;
}
