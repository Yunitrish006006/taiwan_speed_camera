import 'package:taiwan_speed_camera/src/voice_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taiwan_speed_camera/src/speed_camera_alerts.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

SpeedCameraPoint point(String id, double longitude, String direction) =>
    SpeedCameraPoint(
      id: id,
      latitude: 25.025,
      longitude: longitude,
      address: '測試路',
      directionRaw: direction,
      speedLimitKmh: 60,
    );

void main() {
  test(
    'lead time advances selected thresholds without changing spoken meters',
    () {
      const settings = VoiceSettings(distances: {2000, 1400, 100}, seconds: 3);
      final alerts = SpeedCameraAlerts(VoiceSettings.decode(settings.encode()));
      expect(settings.radius(20), 2260);
      final camera = point('test', 121.535, '往東');
      var tick = 0;
      SpeedCameraVoiceEvent? sample(double meters) => alerts.update(
        SpeedCameraCandidate(camera, meters, directionSupported: true),
        DateTime.utc(2026, 11, 19, 0, 0, tick++),
        speedMps: 20,
      );
      expect(sample(2100), isNull);
      expect(sample(2065), isNull);
      expect(sample(2060)!.speechParts, ['固定測速照相，限速60', '2000公尺']);
      expect(sample(2050), isNull);
      expect(sample(1960), isNull);
      expect(sample(1460)!.speechParts, ['1400公尺']);
      expect(sample(860), isNull);
      expect(sample(160)!.speechParts, ['100公尺']);
    },
  );

  test('every 100 m can be enabled separately or muted', () {
    for (var d = 100; d <= 2000; d += 100) {
      for (final enabled in [true, false]) {
        final settings = VoiceSettings(distances: {if (enabled) d});
        final alerts = SpeedCameraAlerts(
          VoiceSettings.decode(settings.encode()),
        );
        final camera = point('test', 121.535, '往東');
        for (final offset in [20, 0]) {
          final event = alerts.update(
            SpeedCameraCandidate(
              camera,
              (d + offset).toDouble(),
              directionSupported: true,
            ),
            DateTime.utc(2026, 11, 19, 0, 0, offset == 20 ? 0 : 1),
          );
          expect(event?.distanceMeters, enabled && offset == 0 ? d : null);
        }
      }
    }
  });

  test('approximate mobile reference announces its precision', () {
    final parsed = SpeedCameraPoint.fromJson({
      'id': 'mobile:taichung-city:test',
      'latitude': 24.1,
      'longitude': 120.6,
      'address': '參考位置',
      'directionRaw': '往東',
      'speedLimitKmh': 50,
      'locationPrecision': 'approximate',
      'coordinateSource': 'osm_intersection_reference',
    }, idPrefix: 'mobile:');
    expect(parsed.isApproximate, isTrue);
    expect(
      SpeedCameraVoiceEvent(
        point: parsed,
        introduction: true,
        distanceMeters: 800,
      ).speechParts,
      ['移動測速照相，參考位置，限速50', '800公尺'],
    );
  });

  test('unknown mobile direction does not block a later eligible warning', () {
    final unknown = SpeedCameraCandidate(
      point('mobile:unknown', 121.535, ''),
      80,
    );
    final known = SpeedCameraCandidate(
      point('npa7320:fixed', 121.536, '往東'),
      150,
      directionSupported: true,
    );
    expect(selectVoiceCandidate([unknown, known]), same(known));
    expect(
      selectVoiceCandidate([unknown, known], allows: (_) => false),
      isNull,
    );
  });
  test('filters opposing compass labels, preserves unknown candidates', () {
    final result = SpeedCameraDetector.findAhead(
      [
        point('opposing', 121.535, '東向西'),
        point('matching', 121.536, '東西雙向（區間測速）'),
        point('unknown', 121.537, '往大溪方向'),
      ],
      latitude: 25.025,
      longitude: 121.532,
      accuracyMeters: 8,
      headingDegrees: 90,
    );
    expect(result.map((candidate) => candidate.point.id), [
      'matching',
      'unknown',
    ]);
    expect(result.map((candidate) => candidate.directionSupported), [
      true,
      false,
    ]);
  });

  test('announces requested thresholds once and confirms passage', () {
    final alerts = SpeedCameraAlerts();
    final time = DateTime.utc(2026, 11, 19);
    final original = point('npa7320:first', 121.535, '往東');
    SpeedCameraVoiceEvent? sample(
      double meters,
      int seconds, {
      bool ahead = true,
    }) => alerts.update(
      ahead
          ? SpeedCameraCandidate(original, meters, directionSupported: true)
          : null,
      time.add(Duration(seconds: seconds)),
      trackedDistance: alerts.trackedPoint == null ? null : meters,
    );
    expect(sample(850, 0), isNull);
    expect(sample(795, 3)!.speechParts, ['固定測速照相，限速60', '800公尺']);
    expect(sample(792, 5), isNull);
    expect(sample(490, 7)!.speechParts, ['500公尺']);
    expect(sample(285, 9)!.speechParts, ['300公尺']);
    expect(sample(195, 11)!.speechParts, ['200公尺']);
    expect(sample(95, 13)!.speechParts, ['100公尺']);
    expect(sample(45, 15), isNull);
    expect(sample(61, 17, ahead: false), isNull);
    expect(sample(80, 19, ahead: false)!.speechParts, ['通過']);
    expect(sample(85, 21, ahead: false), isNull);
    expect(sample(150, 23), isNull);
  });

  test(
    'missed thresholds do not play a backlog and invalid fixes cannot pass',
    () {
      final alerts = SpeedCameraAlerts();
      final time = DateTime.utc(2026, 11, 19);
      final mobile = point('mobile:test', 121.535, '往東');
      SpeedCameraVoiceEvent? sample(double meters, int seconds) =>
          alerts.update(
            SpeedCameraCandidate(mobile, meters, directionSupported: true),
            time.add(Duration(seconds: seconds)),
            trackedDistance: alerts.trackedPoint == null ? null : meters,
          );
      expect(sample(900, 0), isNull);
      expect(sample(750, 2)!.speechParts, ['移動測速照相，限速60', '800公尺']);
      expect(sample(250, 4)!.speechParts, ['300公尺']);
      expect(sample(245, 6), isNull);
      sample(40, 8);
      alerts.invalidate();
      expect(
        alerts.update(
          null,
          time.add(const Duration(seconds: 10)),
          trackedDistance: 100,
        ),
        isNull,
      );
    },
  );
}
