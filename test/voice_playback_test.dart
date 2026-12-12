import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taiwan_speed_camera/src/voice_settings.dart';
import 'package:taiwan_speed_camera/taiwan_speed_camera.dart';

void main() {
  test('old voice preferences preserve distances and lead time', () {
    final settings = VoiceSettings.decode(['4', '700', '1500']);
    expect(settings.seconds, 4);
    expect(settings.distances, {700, 1500});
    expect(settings.playback, VoicePlayback.media);
    expect(settings.duck, isTrue);
    expect(VoicePlayback.available(TargetPlatform.iOS), [
      VoicePlayback.media,
      VoicePlayback.navigation,
    ]);
  });

  for (final mode in [VoicePlayback.navigation, VoicePlayback.notification]) {
    testWidgets(
      'Android preview uses ${mode.name} for both utterances',
      (tester) async {
        final calls = <MethodCall>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('taiwan_speed_camera/speech'),
          (call) async {
            calls.add(call);
            return call.method == 'speak' ? 1 : null;
          },
        );
        SharedPreferences.setMockInitialValues({
          'speed_camera_voice_settings_v1': VoiceSettings(
            playback: mode,
            duck: false,
          ).encode(),
        });
        await tester.pumpWidget(
          const MaterialApp(
            home: SpeedCameraPage(apiBaseUrl: 'https://example.test'),
          ),
        );
        await tester.pumpAndSettle();
        final preview = find.text('試播語音提醒');
        await tester.ensureVisible(preview);
        await tester.tap(preview);
        await tester.pumpAndSettle();
        expect(calls.map((c) => c.arguments), [
          for (final text in ['固定測速照相，限速60', '800公尺'])
            {'mode': mode.name, 'duck': false, 'text': text},
        ]);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(calls.last.method, 'stop');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
