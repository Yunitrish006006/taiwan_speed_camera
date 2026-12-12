import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

enum VoicePlayback {
  media('媒體音量'),
  navigation('導航語音'),
  notification('通知音量');

  const VoicePlayback(this.label);
  final String label;

  static List<VoicePlayback> available(TargetPlatform platform) => [
    media,
    navigation,
    if (platform == TargetPlatform.android) notification,
  ];
}

class VoiceSettings {
  const VoiceSettings({
    this.distances = const {100, 200, 300, 500, 800},
    this.seconds = 0,
    this.playback = VoicePlayback.media,
    this.duck = true,
  });

  final Set<int> distances;
  final int seconds;
  final VoicePlayback playback;
  final bool duck;
  static const maxSeconds = 10;
  static final choices = List.generate(20, (i) => (i + 1) * 100);

  // Store the lead time and selection together, including an empty selection.
  List<String> encode() => [
    '$seconds',
    ...distances.map((d) => '$d'),
    playback.name,
    if (!duck) 'mix',
  ];

  factory VoiceSettings.decode(List<String>? saved) {
    if (saved == null || saved.isEmpty) return const VoiceSettings();
    return VoiceSettings(
      playback:
          VoicePlayback.available(
            defaultTargetPlatform,
          ).where((mode) => saved.contains(mode.name)).firstOrNull ??
          VoicePlayback.media,
      duck: !saved.contains('mix'),
      seconds: (int.tryParse(saved.first) ?? 0).clamp(0, maxSeconds),
      distances: saved
          .skip(1)
          .map(int.tryParse)
          .whereType<int>()
          .where(choices.contains)
          .toSet(),
    );
  }

  double radius(double speedMps) {
    final farthest = choices.lastWhere(distances.contains, orElse: () => 0);
    // Allow an approach sample before the first announcement.
    return (farthest + seconds * speedMps + 200)
        .clamp(1000.0, double.infinity)
        .toDouble();
  }
}

Future<VoiceSettings?> editVoiceSettings(
  BuildContext context,
  VoiceSettings initial,
) {
  var seconds = initial.seconds;
  var playback = initial.playback;
  var duck = initial.duck;
  final selected = {...initial.distances};
  return showDialog<VoiceSettings>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, refresh) => AlertDialog(
        scrollable: true,
        title: const Text('語音提醒設定'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('語音提前量：$seconds 秒'),
            Slider(
              key: const ValueKey('voiceLead'),
              value: seconds.toDouble(),
              max: VoiceSettings.maxSeconds.toDouble(),
              divisions: VoiceSettings.maxSeconds,
              label: '$seconds 秒',
              onChanged: (v) => refresh(() => seconds = v.round()),
            ),
            const Text('依目前車速提早開始播報，唸出的公尺數不變。'),
            const SizedBox(height: 16),
            Text('提醒距離（公尺） · 已選 ${selected.length} 項'),
            Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      refresh(() => selected.addAll(VoiceSettings.choices)),
                  child: const Text('全選'),
                ),
                TextButton(
                  onPressed: () => refresh(selected.clear),
                  child: const Text('全不選'),
                ),
                TextButton(
                  onPressed: () => refresh(() {
                    selected
                      ..clear()
                      ..addAll(const VoiceSettings().distances);
                    seconds = 0;
                    playback = VoicePlayback.media;
                    duck = true;
                  }),
                  child: const Text('恢復預設'),
                ),
              ],
            ),
            if (selected.isEmpty) const Text('未選距離時，不會播報限速、距離或通過。'),
            Wrap(
              spacing: 6,
              children: [
                for (final d in VoiceSettings.choices.reversed)
                  FilterChip(
                    label: Text('$d'),
                    selected: selected.contains(d),
                    onSelected: (on) => refresh(
                      () => on ? selected.add(d) : selected.remove(d),
                    ),
                  ),
              ],
            ),
            const Divider(height: 32),
            Text('音訊播放方式', style: Theme.of(context).textTheme.titleMedium),
            RadioGroup<VoicePlayback>(
              groupValue: playback,
              onChanged: (value) => refresh(() => playback = value!),
              child: Column(
                children: [
                  for (final mode in VoicePlayback.available(
                    defaultTargetPlatform,
                  ))
                    RadioListTile<VoicePlayback>(
                      contentPadding: EdgeInsets.zero,
                      title: Text(mode.label),
                      value: mode,
                    ),
                ],
              ),
            ),
            if (playback == VoicePlayback.notification)
              const Text('通知音量為零或開啟勿擾模式時，可能聽不到提醒。'),
            SwitchListTile(
              key: const ValueKey('voiceDuck'),
              contentPadding: EdgeInsets.zero,
              title: const Text('播報時降低背景音樂音量'),
              subtitle: const Text('實際效果依系統及音樂 App 而定。'),
              value: duck,
              onChanged: (value) => refresh(() => duck = value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              context,
              VoiceSettings(
                distances: selected,
                seconds: seconds,
                playback: playback,
                duck: duck,
              ),
            ),
            child: const Text('儲存'),
          ),
        ],
      ),
    ),
  );
}
