import 'package:flutter/material.dart';

class VoiceSettings {
  const VoiceSettings({
    this.distances = const {100, 200, 300, 500, 800},
    this.seconds = 0,
  });

  final Set<int> distances;
  final int seconds;
  static const maxSeconds = 10;
  static final choices = List.generate(20, (i) => (i + 1) * 100);

  // Store the lead time and selection together, including an empty selection.
  List<String> encode() => ['$seconds', ...distances.map((d) => '$d')];

  factory VoiceSettings.decode(List<String>? saved) {
    if (saved == null || saved.isEmpty) return const VoiceSettings();
    return VoiceSettings(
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
              VoiceSettings(distances: selected, seconds: seconds),
            ),
            child: const Text('儲存'),
          ),
        ],
      ),
    ),
  );
}
