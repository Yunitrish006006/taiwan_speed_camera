import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

void main() {
  const osm = SpeedCameraPoint(
    id: 'osm:1',
    latitude: 24,
    longitude: 121,
    address: '社群點',
    directionRaw: '',
    speedLimitKmh: null,
  );
  const official = SpeedCameraPoint(
    id: 'npa7320:1',
    latitude: 24,
    longitude: 121.00005,
    address: '官方點',
    directionRaw: '往東',
    speedLimitKmh: 60,
  );
  test(
    'nearby compatible points use the official alert without dropping distant points',
    () {
      final result = suppressDuplicateOsm([
        const SpeedCameraCandidate(osm, 100),
        const SpeedCameraCandidate(official, 105),
      ]);
      expect(result.map((x) => x.point.id), ['npa7320:1']);
      const distant = SpeedCameraPoint(
        id: 'osm:2',
        latitude: 24,
        longitude: 121.001,
        address: '另一點',
        directionRaw: '',
        speedLimitKmh: null,
      );
      expect(
        suppressDuplicateOsm([
          const SpeedCameraCandidate(distant, 100),
          const SpeedCameraCandidate(official, 105),
        ]).length,
        2,
      );
    },
  );
  test(
    'OSM points with unspecified direction can alert based on approach bearing',
    () {
      final found = SpeedCameraDetector.findAhead(
        [osm],
        latitude: 24,
        longitude: 120.998,
        accuracyMeters: 8,
        headingDegrees: 90,
      );
      expect(found.single.directionSupported, isTrue);
    },
  );
  test('OSM source uses a separate cache and dataset endpoint', () async {
    SharedPreferences.setMockInitialValues({
      'speed_camera_npa7320_snapshot_v1': 'original',
    });
    final snapshot = {
      'schemaVersion': 1,
      'source': 'OSM-SPEED-CAMERA',
      'generatedAt': '2026-12-04T00:00:00Z',
      'dataAsOf': '2026-12-03T00:00:00Z',
      'contentSha256': 'v1',
      'recordCount': 1,
      'points': [
        {
          'id': 'osm:1',
          'address': '社群點',
          'latitude': 24,
          'longitude': 121,
          'directionRaw': '',
          'speedLimitKmh': null,
        },
      ],
    };
    var sourceDate = '2026-12-03T00:00:00Z';
    var snapshots = 0;
    final repo = SpeedCameraRepository(
      baseUrl: 'https://example.test',
      osm: true,
      client: MockClient((request) async {
        expect(request.url.queryParameters['dataset'], 'osm');
        if (!request.url.path.endsWith('/manifest')) {
          snapshots++;
          snapshot['dataAsOf'] = sourceDate;
        }
        return request.url.path.endsWith('/manifest')
            ? http.Response(
                jsonEncode({
                  'version': 'v1',
                  'recordCount': 1,
                  'dataAsOf': sourceDate,
                }),
                200,
              )
            : http.Response.bytes(utf8.encode(jsonEncode(snapshot)), 200);
      }),
    );
    expect((await repo.refresh()).points.single.isOsm, isTrue);
    expect((await repo.readCached())!.version, 'v1');
    sourceDate = '2026-12-04T00:00:00Z';
    expect((await repo.refresh()).dataAsOf, sourceDate);
    expect(snapshots, 2);
    expect(
      (await SharedPreferences.getInstance()).getString(
        'speed_camera_npa7320_snapshot_v1',
      ),
      'original',
    );
    expect(() => SpeedCameraCatalog.fromJson(snapshot), throwsFormatException);
    repo.dispose();
  });
}
