import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

class _Repository extends SpeedCameraRepository {
  _Repository(this.catalog) : super(baseUrl: 'https://example.test');
  final SpeedCameraCatalog catalog;
  int calls = 0;
  SpeedCameraCatalog? cached;
  @override
  Future<SpeedCameraCatalog> refresh() async {
    calls++;
    return cached = catalog;
  }

  @override
  Future<SpeedCameraCatalog?> readCached() async => cached;
}

void main() {
  testWidgets('official and OSM selections persist independently', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final catalog = SpeedCameraCatalog(
      version: 'v',
      generatedAt: '2026-12-04T00:00:00Z',
      points: const [],
    );
    final fixed = _Repository(catalog);
    final osm = _Repository(catalog);
    final mobile = _Repository(catalog);
    await tester.pumpWidget(
      MaterialApp(
        home: SpeedCameraPage(
          apiBaseUrl: 'https://example.test',
          repository: fixed,
          osmRepository: osm,
          mobileRepository: mobile,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('測速設定'));
    await tester.pumpAndSettle();
    final official = find.byKey(const ValueKey('officialCameraToggle'));
    final osmToggle = find.byKey(const ValueKey('osmCameraToggle'));
    expect(tester.widget<SwitchListTile>(official).value, isTrue);
    expect(osm.calls, 0);
    await tester.tap(official);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      osmToggle,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    expect(tester.widget<SwitchListTile>(osmToggle).value, isFalse);
    await tester.tap(osmToggle);
    await tester.pumpAndSettle();
    expect(osm.calls, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('speed_camera_official_enabled_v1'), isFalse);
    expect(prefs.getBool('speed_camera_osm_enabled_v1'), isTrue);
    await tester.scrollUntilVisible(
      official,
      -120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(official);
    await tester.pumpAndSettle();
    expect(prefs.getBool('speed_camera_official_enabled_v1'), isTrue);
    expect(prefs.getBool('speed_camera_osm_enabled_v1'), isTrue);
  });
}
