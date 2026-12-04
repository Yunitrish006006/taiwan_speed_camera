import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

SpeedCameraCatalog catalog(String version, String date) =>
    SpeedCameraCatalog.fromJson(
      jsonDecode(
            jsonEncode({
              'schemaVersion': 1,
              'source': 'NPA-7320',
              'generatedAt': date,
              'contentSha256': version,
              'recordCount': 1,
              'points': [
                {
                  'id': 'npa7320:test',
                  'address': '測試路',
                  'latitude': 25,
                  'longitude': 121,
                },
              ],
            }),
          )
          as Map<String, dynamic>,
    );

String localDate(String value) {
  final date = DateTime.parse(value).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${date.year}/${two(date.month)}/${two(date.day)}';
}

class TestRepository extends SpeedCameraRepository {
  TestRepository() : super(baseUrl: 'https://example.test');
  final next = Completer<SpeedCameraCatalog>();
  var current = catalog('v1', '2026-01-01T12:00:00Z');
  int calls = 0;
  bool failing = false;

  @override
  Future<SpeedCameraCatalog> refresh() async {
    calls++;
    if (failing) throw StateError('offline');
    if (calls == 1) return current;
    current = await next.future;
    return current;
  }

  @override
  Future<SpeedCameraCatalog?> readCached() async => current;
}

void main() {
  testWidgets(
    'settings refresh displays progress, updated date, and offline failure',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repository = TestRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: SpeedCameraPage(
            apiBaseUrl: 'https://example.test',
            repository: repository,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('檢查資料更新'), findsNothing);
      await tester.tap(find.byTooltip('測速設定'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining("資料最後更新：${localDate('2026-01-01T12:00:00Z')}"),
        findsOneWidget,
      );
      expect(find.textContaining('浮窗車速數字大小'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('refreshSpeedCameraData')));
      await tester.pump();
      expect(find.text('正在檢查更新…'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('refreshSpeedCameraData')),
            )
            .onPressed,
        isNull,
      );
      repository.next.complete(catalog('v2', '2026-02-02T12:00:00Z'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining("資料最後更新：${localDate('2026-02-02T12:00:00Z')}"),
        findsOneWidget,
      );
      expect(find.text('資料已更新或已是最新版本。'), findsOneWidget);
      repository.failing = true;
      await tester.tap(find.byKey(const ValueKey('refreshSpeedCameraData')));
      await tester.pumpAndSettle();
      expect(find.text('連線失敗，繼續使用已下載的離線資料。'), findsOneWidget);
      expect(
        find.textContaining("資料最後更新：${localDate('2026-02-02T12:00:00Z')}"),
        findsOneWidget,
      );
    },
  );
}
