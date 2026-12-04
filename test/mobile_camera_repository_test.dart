import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

void main() {
  final mobileSnapshot = {
    'schemaVersion': 1,
    'source': 'POLICE-MOBILE',
    'generatedAt': '2026-12-01T00:00:00Z',
    'contentSha256': 'version-1',
    'recordCount': 1,
    'points': [
      {
        'id': 'mobile:hemei:1',
        'address': '測試路',
        'latitude': 24.1,
        'longitude': 120.5,
        'directionRaw': '雙向',
        'speedLimitKmh': 50,
      },
    ],
  };

  test(
    'optional mobile dataset is stored separately and survives failed updates',
    () async {
      SharedPreferences.setMockInitialValues({
        'speed_camera_npa7320_snapshot_v1': 'unchanged',
      });
      var calls = 0;
      var fail = false;
      final repository = SpeedCameraRepository(
        baseUrl: 'https://example.test',
        mobile: true,
        client: MockClient((request) async {
          calls++;
          expect(request.url.path, startsWith('/api/speed-cameras/'));
          expect(request.url.queryParameters['dataset'], 'mobile');
          if (fail) return http.Response('offline', 503);
          if (request.url.path.endsWith('/manifest')) {
            return http.Response(
              jsonEncode({'version': 'version-1', 'recordCount': 1}),
              200,
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(mobileSnapshot)),
            200,
          );
        }),
      );
      expect(await repository.readCached(), isNull);
      expect(calls, 0);
      final downloaded = await repository.refresh();
      expect(downloaded.points.single.isMobile, isTrue);
      expect(calls, 2);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('speed_camera_npa7320_snapshot_v1'), 'unchanged');
      expect((await repository.readCached())!.version, 'version-1');
      fail = true;
      await expectLater(repository.refresh(), throwsStateError);
      expect((await repository.readCached())!.version, 'version-1');
      repository.dispose();
    },
  );

  test('fixed and mobile snapshots cannot impersonate each other', () {
    expect(
      () => SpeedCameraCatalog.fromJson(mobileSnapshot),
      throwsFormatException,
    );
    final bad = Map<String, dynamic>.from(mobileSnapshot)
      ..['source'] = 'NPA-7320';
    expect(() => SpeedCameraCatalog.fromJson(bad), throwsFormatException);
  });
}
