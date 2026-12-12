import 'speed_camera_data.dart';
import 'voice_settings.dart';

/// Unknown directions remain visible but must not hide a later valid alert.
SpeedCameraCandidate? selectVoiceCandidate(
  Iterable<SpeedCameraCandidate> candidates, {
  bool Function(SpeedCameraCandidate)? allows,
}) => candidates
    .where(
      (candidate) =>
          candidate.directionSupported && (allows == null || allows(candidate)),
    )
    .firstOrNull;

class SpeedCameraVoiceEvent {
  const SpeedCameraVoiceEvent({
    required this.point,
    this.distanceMeters,
    this.introduction = false,
    this.passed = false,
  });
  final SpeedCameraPoint point;
  final int? distanceMeters;
  final bool introduction;
  final bool passed;

  List<String> get speechParts {
    if (passed) return const ['通過'];
    final distance = '$distanceMeters公尺';
    if (!introduction) return [distance];
    final kind = point.isOsm
        ? '社群測速照相'
        : (point.isMobile ? '移動測速照相' : '固定測速照相');
    final limit = point.speedLimitKmh == null
        ? '限速未提供'
        : '限速${point.speedLimitKmh}';
    final precision = point.isApproximate ? '參考位置，' : '';
    return ['$kind，$precision$limit', distance];
  }
}

/// Tracks one approaching camera in memory; no location history is persisted.
class SpeedCameraAlerts {
  SpeedCameraAlerts([this.settings = const VoiceSettings()]);
  final VoiceSettings settings;
  SpeedCameraPoint? _point;
  double? _previousDistance;
  double? _minimumDistance;
  DateTime? _previousAt;
  int? _lastThreshold;
  int _movingAwaySamples = 0;
  final _completed = <SpeedCameraPoint, DateTime>{};

  SpeedCameraPoint? get trackedPoint => _point;

  void invalidate() {
    _point = null;
    _previousDistance = null;
    _minimumDistance = null;
    _previousAt = null;
    _lastThreshold = null;
    _movingAwaySamples = 0;
  }

  SpeedCameraVoiceEvent? update(
    SpeedCameraCandidate? candidate,
    DateTime sampleTime, {
    double? trackedDistance,
    double speedMps = 0,
  }) {
    _completed.removeWhere(
      (_, time) => sampleTime.difference(time) >= const Duration(minutes: 4),
    );
    final tracked = _point;
    final lastAt = _previousAt;
    if (tracked != null &&
        trackedDistance != null &&
        trackedDistance.isFinite &&
        lastAt != null &&
        sampleTime.isAfter(lastAt) &&
        sampleTime.difference(lastAt) <= const Duration(seconds: 15)) {
      final previous = _previousDistance;
      final minimum = _minimumDistance;
      if (_lastThreshold != null &&
          minimum != null &&
          minimum <= 60 &&
          previous != null &&
          trackedDistance >= minimum + 15 &&
          trackedDistance > previous + 3) {
        _movingAwaySamples++;
        if (_movingAwaySamples >= 2) {
          _completed[tracked] = sampleTime;
          invalidate();
          return SpeedCameraVoiceEvent(point: tracked, passed: true);
        }
      } else if (minimum == null || trackedDistance < minimum) {
        _minimumDistance = trackedDistance;
        _movingAwaySamples = 0;
      } else {
        _movingAwaySamples = 0;
      }
      if (candidate == null || candidate.point.id != tracked.id) {
        _previousDistance = trackedDistance;
        _previousAt = sampleTime;
        if (trackedDistance > settings.radius(speedMps) ||
            (candidate != null &&
                (_minimumDistance ?? trackedDistance) > 60 &&
                candidate.distanceMeters + 100 < trackedDistance)) {
          invalidate();
        } else {
          return null;
        }
      }
    } else if (tracked != null &&
        lastAt != null &&
        (!sampleTime.isAfter(lastAt) ||
            sampleTime.difference(lastAt) > const Duration(seconds: 15))) {
      invalidate();
    }

    if (candidate == null || !candidate.directionSupported) return null;
    final point = candidate.point;
    if (_completed.keys.any(
      (old) =>
          old.id == point.id ||
          SpeedCameraDetector.distanceMeters(
                old.latitude,
                old.longitude,
                point.latitude,
                point.longitude,
              ) <=
              90,
    )) {
      return null;
    }
    if (_point?.id != point.id) {
      invalidate();
      _point = point;
    }
    final previous = _previousDistance;
    final previousAt = _previousAt;
    _previousDistance = candidate.distanceMeters;
    _previousAt = sampleTime;
    _minimumDistance =
        _minimumDistance == null || candidate.distanceMeters < _minimumDistance!
        ? candidate.distanceMeters
        : _minimumDistance;
    if (previous == null ||
        previousAt == null ||
        !sampleTime.isAfter(previousAt) ||
        sampleTime.difference(previousAt) > const Duration(seconds: 15) ||
        previous - candidate.distanceMeters < 3) {
      return null;
    }
    // Find the current 100 m interval before filtering muted distances.
    // Joining the route late must not replay a distant selected reminder.
    final remaining = candidate.distanceMeters - settings.seconds * speedMps;
    final threshold = VoiceSettings.choices
        .where((distance) => remaining <= distance)
        .firstOrNull;
    if (threshold == null ||
        !settings.distances.contains(threshold) ||
        (_lastThreshold != null && threshold >= _lastThreshold!)) {
      return null;
    }
    final introduction = _lastThreshold == null;
    _lastThreshold = threshold;
    return SpeedCameraVoiceEvent(
      point: point,
      distanceMeters: threshold,
      introduction: introduction,
    );
  }
}
