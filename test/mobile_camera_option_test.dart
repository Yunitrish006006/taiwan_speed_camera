import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

class FakeCameraRepository extends SpeedCameraRepository {
  FakeCameraRepository({required this.isMobile})
    : super(baseUrl: 'https://example.test', mobile: isMobile);
  final bool isMobile;
  final download = Completer<SpeedCameraCatalog>();
  int refreshCalls = 0;
  SpeedCameraCatalog? cached;
  bool fail = false;
  SpeedCameraCatalog get fixed => SpeedCameraCatalog(
    version: 'fixed',
    generatedAt: '2026-01-01T00:00:00Z',
    points: const [],
  );
  @override
  Future<SpeedCameraCatalog> refresh() async {
    refreshCalls++;
    if (fail) throw StateError('offline');
    if (!isMobile) return fixed;
    cached = await download.future;
    return cached!;
  }

  @override
  Future<SpeedCameraCatalog?> readCached() async => cached;
}

void main() {
  testWidgets(
    'mobile points download only on opt-in and disable without deleting cache',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fixed = FakeCameraRepository(isMobile: false);
      final mobile = FakeCameraRepository(isMobile: true);
      await tester.pumpWidget(
        MaterialApp(
          home: SpeedCameraPage(
            apiBaseUrl: 'https://example.test',
            repository: fixed,
            mobileRepository: mobile,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('測速設定'));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('mobileCameraToggle'));
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(mobile.refreshCalls, 0);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('正在下載…'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      mobile.download.complete(
        SpeedCameraCatalog(
          version: 'v1',
          coverage: '彰化縣和美、芳苑及新竹市',
          generatedAt: '2026-12-01T00:00:00Z',
          points: const [
            SpeedCameraPoint(
              id: 'mobile:hemei:1',
              latitude: 24.1,
              longitude: 120.5,
              address: '測試路',
              directionRaw: '雙向',
              speedLimitKmh: 50,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(mobile.refreshCalls, 1);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          'speed_camera_mobile_enabled_v1',
        ),
        isTrue,
      );
      expect(find.textContaining('彰化縣和美、芳苑'), findsOneWidget);
      mobile.fail = true;
      await tester.tap(find.byKey(const ValueKey('refreshMobileCameraData')));
      await tester.pumpAndSettle();
      expect(find.text('下載失敗，繼續使用已下載的資料。'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(mobile.cached, isNotNull);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          'speed_camera_mobile_enabled_v1',
        ),
        isFalse,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.text('已啟用先前下載的資料。'), findsOneWidget);
      expect(mobile.refreshCalls, 2);
    },
  );
}
