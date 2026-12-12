import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'speed_camera_alerts.dart';
import 'speed_camera_data.dart';
import 'speed_camera_motion.dart';
import 'speed_camera_repository.dart';
import 'speed_camera_road_matcher.dart';
import 'voice_settings.dart';

/// Starts a user-controlled driving session with optional native background location.
class SpeedCameraPage extends StatefulWidget {
  const SpeedCameraPage({
    super.key,
    required this.apiBaseUrl,
    this.backgroundLocationAvailable = false,
    this.roadMatcher,
    this.androidOverlayAvailable = false,
    this.repository,
    this.mobileRepository,
    this.osmRepository,
  });
  final String apiBaseUrl;
  final bool backgroundLocationAvailable;
  final bool androidOverlayAvailable;
  final SpeedCameraRoadMatcher? roadMatcher;

  /// When supplied, the page owns and disposes this repository.
  final SpeedCameraRepository? repository;

  /// When supplied, the page owns and disposes this repository.
  final SpeedCameraRepository? mobileRepository;
  final SpeedCameraRepository? osmRepository;

  @override
  State<SpeedCameraPage> createState() => _SpeedCameraPageState();
}

class _SpeedCameraPageState extends State<SpeedCameraPage>
    with WidgetsBindingObserver {
  late final SpeedCameraRepository _repository;
  late final SpeedCameraRepository _mobileRepository;
  late final SpeedCameraRepository _osmRepository;
  final FlutterTts _tts = FlutterTts();
  SpeedCameraAlerts _alerts = SpeedCameraAlerts();
  StreamSubscription<Position>? _positionSubscription;
  StreamSubscription<ServiceStatus>? _serviceSubscription;
  SpeedCameraCatalog? _catalog;
  SpeedCameraCatalog? _mobileCatalog;
  SpeedCameraCatalog? _osmCatalog;
  static const _osmEnabledKey = 'speed_camera_osm_enabled_v1';
  static const _officialEnabledKey = 'speed_camera_official_enabled_v1';
  bool _osmEnabled = false;
  bool _osmLoading = false;
  bool _osmReady = false;
  bool _officialEnabled = true;
  String? _osmMessage;
  bool get _hasEnabledCatalog =>
      (_officialEnabled && _catalog != null) ||
      (_mobileEnabled && _mobileCatalog != null) ||
      (_osmEnabled && _osmCatalog != null);
  static const _mobileEnabledKey = 'speed_camera_mobile_enabled_v1';
  bool _mobileEnabled = false;
  bool _mobileLoading = false;
  bool _mobileReady = false;
  String? _mobileMessage;
  Position? _position;
  final _motion = SpeedCameraMotion();
  Timer? _fixTimeout;
  double? _measuredSpeed;
  SpeedCameraCandidate? _nearest;
  bool _loading = true;
  final ValueNotifier<int> _catalogRevision = ValueNotifier(0);
  bool _tracking = false;
  bool _starting = false;
  bool _stopping = false;
  bool _continueInBackground = false;
  bool _drivingPreferencesReady = false;
  static const _voiceEnabledKey = 'speed_camera_voice_enabled_v1';
  static const _backgroundEnabledKey = 'speed_camera_background_enabled_v1';
  static const _overlayEnabledKey = 'speed_camera_overlay_enabled_v1';
  static const _overlay = MethodChannel('taiwan_brawl/speed_overlay');
  static const _sizeKey = 'speed_camera_overlay_speed_sp';
  static const _minSize = 32;
  static const _maxSize = 352;
  static const _defaultSize = 176;
  int _overlaySize = _defaultSize;
  static const _inkKey = 'speed_camera_overlay_ink';
  static const _fillKey = 'speed_camera_overlay_fill';
  static const _transparencyKey = 'speed_camera_overlay_transparency';
  static const _palette = {
    0xffffffff: '白色',
    0xff111f2b: '深藍',
    0xff000000: '黑色',
    0xffffd54f: '黃色',
    0xffff7043: '橘紅',
    0xff69f0ae: '薄荷綠',
    0xff64b5f6: '淺藍',
    0xffce93d8: '淡紫',
  };
  int _ink = 0xffffffff;
  int _fill = 0xff111f2b;
  int _transparency = 0;
  int _savedColor(SharedPreferences prefs, String key, int fallback) {
    final value = prefs.getInt(key);
    return value != null && _palette.containsKey(value) ? value : fallback;
  }

  Future<void> _loadOverlaySize() async {
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _ink = _savedColor(preferences, _inkKey, 0xffffffff);
      _fill = _savedColor(preferences, _fillKey, 0xff111f2b);
      _transparency = (preferences.getInt(_transparencyKey) ?? 0).clamp(0, 100);
      _overlaySize = (preferences.getInt(_sizeKey) ?? _defaultSize).clamp(
        _minSize,
        _maxSize,
      );
    });
    await _updateOverlay();
  }

  bool _overlayEnabled = false;
  bool _awaitingOverlayPermission = false;
  String? _drivingSettingsMessage;
  bool get _backgroundSession => _continueInBackground || _overlayEnabled;

  Future<void> _loadDrivingPreferences() async {
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _officialEnabled = preferences.getBool(_officialEnabledKey) ?? true;
      _voiceSettings = VoiceSettings.decode(
        preferences.getStringList(_voiceSettingsKey),
      );
      _voiceEnabled = preferences.getBool(_voiceEnabledKey) ?? true;
      _continueInBackground =
          preferences.getBool(_backgroundEnabledKey) ?? false;
      _overlayEnabled =
          widget.androidOverlayAvailable &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          (preferences.getBool(_overlayEnabledKey) ?? false);
      _drivingPreferencesReady = true;
    });
    _catalogRevision.value++;
  }

  Future<void> _saveDrivingOption(String key, bool value) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setBool(key, value)) {
      if (mounted) {
        setState(() => _drivingSettingsMessage = '無法儲存設定，請再試一次。');
        _catalogRevision.value++;
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _drivingSettingsMessage = null;
      if (key == _officialEnabledKey) {
        _officialEnabled = value;
        if (!value) {
          _alerts.invalidate();
          _pendingSpeech = null;
          _nearest = null;
        }
      }
      if (key == _voiceEnabledKey) _voiceEnabled = value;
      if (key == _backgroundEnabledKey) _continueInBackground = value;
      if (key == _overlayEnabledKey) _overlayEnabled = value;
    });
    _catalogRevision.value++;
  }

  Future<void> _enableOverlay(bool enable) async {
    try {
      if (enable && await _overlay.invokeMethod<bool>('allowed') != true) {
        if (!mounted) return;
        _awaitingOverlayPermission = true;
        await _overlay.invokeMethod<void>('settings');
        return;
      }
      await _saveDrivingOption(_overlayEnabledKey, enable);
    } on PlatformException {
      if (mounted) {
        setState(() => _drivingSettingsMessage = '無法開啟浮窗，請檢查系統權限。');
        _catalogRevision.value++;
      }
    }
  }

  Future<void> _finishOverlayPermission() async {
    _awaitingOverlayPermission = false;
    final allowed = await _overlay.invokeMethod<bool>('allowed') == true;
    if (!mounted) return;
    if (allowed) {
      await _saveDrivingOption(_overlayEnabledKey, true);
    } else {
      setState(() => _drivingSettingsMessage = '開啟桌面浮窗需要允許「顯示在其他應用程式上層」。');
      _catalogRevision.value++;
    }
  }

  Future<void> _openSettings() async {
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    var size =
        preferences.getInt(_sizeKey)?.clamp(_minSize, _maxSize) ?? _defaultSize;
    String? updateStatus;
    final hasOverlaySettings =
        widget.androidOverlayAvailable &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('測速設定')),
          body: SafeArea(
            child: StatefulBuilder(
              builder: (context, updatePreview) {
                return ValueListenableBuilder<int>(
                  valueListenable: _catalogRevision,
                  builder: (context, _, _) => ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      Text(
                        '測速資料',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      SwitchListTile(
                        key: const ValueKey('officialCameraToggle'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('啟用警政署固定測速資料'),
                        value: _officialEnabled,
                        onChanged: !_drivingPreferencesReady || _tracking
                            ? null
                            : (value) => _saveDrivingOption(
                                _officialEnabledKey,
                                value,
                              ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _catalog == null
                            ? '資料最後更新：尚無資料'
                            : '資料最後更新：${_formatCatalogDate(_catalog!.generatedAt)}',
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        key: const ValueKey('refreshSpeedCameraData'),
                        onPressed: _loading
                            ? null
                            : () async {
                                updatePreview(() => updateStatus = null);
                                await _loadCatalog();
                                if (!context.mounted) return;
                                updatePreview(() {
                                  updateStatus = _message ?? '資料已更新或已是最新版本。';
                                });
                              },
                        icon: _loading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.sync_rounded),
                        label: Text(_loading ? '正在檢查更新…' : '更新測速資料'),
                      ),
                      if (updateStatus != null) ...[
                        const SizedBox(height: 8),
                        Text(updateStatus!),
                      ],
                      const SizedBox(height: 20),
                      SwitchListTile(
                        key: const ValueKey('mobileCameraToggle'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('下載並啟用移動式測速公告點'),
                        subtitle: Text(
                          _mobileLoading
                              ? '正在下載…'
                              : '公告地點不代表當下正在執法；部分座標為門牌或路口參考位置。'
                                    '${_mobileCatalog?.coverage == null ? '' : '\n資料範圍：${_mobileCatalog!.coverage}'}'
                                    '${_mobileCatalog == null ? '' : '\n已下載 ${_mobileCatalog!.points.length} 筆，資料更新：${_formatCatalogDate(_mobileCatalog!.generatedAt)}'}',
                        ),
                        value: _mobileEnabled,
                        onChanged: !_mobileReady || _mobileLoading
                            ? null
                            : (value) => _setMobileEnabled(value),
                      ),
                      if (_mobileMessage != null) Text(_mobileMessage!),
                      if (_mobileEnabled)
                        TextButton.icon(
                          key: const ValueKey('refreshMobileCameraData'),
                          onPressed: _mobileLoading
                              ? null
                              : () => _setMobileEnabled(true),
                          icon: const Icon(Icons.sync),
                          label: const Text('更新移動式測速資料'),
                        ),
                      const SizedBox(height: 20),
                      SwitchListTile(
                        key: const ValueKey('osmCameraToggle'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('下載並啟用 OSM 社群測速資料'),
                        subtitle: Text(
                          _osmLoading
                              ? '正在下載…'
                              : '社群資料可能不完整或過期，部分方向及速限未提供；提醒依 GPS 估算。'
                                    '${_osmCatalog == null ? '' : '\n已下載 ${_osmCatalog!.points.length} 筆，地圖資料日期：${_formatCatalogDate(_osmCatalog!.dataAsOf ?? _osmCatalog!.generatedAt)}'}',
                        ),
                        value: _osmEnabled,
                        onChanged: !_osmReady || _osmLoading || _tracking
                            ? null
                            : _setOsmEnabled,
                      ),
                      if (_osmMessage != null) Text(_osmMessage!),
                      if (_osmEnabled)
                        TextButton.icon(
                          key: const ValueKey('refreshOsmCameraData'),
                          onPressed: _osmLoading || _tracking
                              ? null
                              : () => _setOsmEnabled(true),
                          icon: const Icon(Icons.sync),
                          label: const Text('更新 OSM 測速資料'),
                        ),
                      const SelectableText(
                        '測速資料：© OpenStreetMap 貢獻者\nhttps://www.openstreetmap.org/copyright\nODbL 1.0：https://opendatacommons.org/licenses/odbl/1-0/',
                      ),
                      const SizedBox(height: 24),
                      const Divider(),
                      Text(
                        '行車設定',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (_nativeMobile)
                        SwitchListTile(
                          key: const ValueKey('voiceEnabledSetting'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('語音提醒'),
                          value: _voiceEnabled,
                          onChanged:
                              !_drivingPreferencesReady ||
                                  _tracking ||
                                  _starting ||
                                  _stopping
                              ? null
                              : (value) =>
                                    _saveDrivingOption(_voiceEnabledKey, value),
                        ),
                      if (_nativeMobile)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('提醒距離、提前量與播放方式'),
                          subtitle: Text(
                            '${_voiceSettings.distances.length} 個距離 · 提前 ${_voiceSettings.seconds} 秒 · ${_voiceSettings.playback.label}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          enabled:
                              _drivingPreferencesReady &&
                              _voiceEnabled &&
                              !_tracking &&
                              !_starting &&
                              !_stopping,
                          onTap: () async {
                            final result = await editVoiceSettings(
                              context,
                              _voiceSettings,
                            );
                            if (result == null || !mounted) return;
                            final saved = await preferences.setStringList(
                              _voiceSettingsKey,
                              result.encode(),
                            );
                            if (!mounted) return;
                            setState(() {
                              if (saved) _voiceSettings = result;
                              _drivingSettingsMessage = saved
                                  ? null
                                  : '無法儲存設定，請再試一次。';
                            });
                            _catalogRevision.value++;
                          },
                        ),
                      if (_supportsBackground)
                        SwitchListTile(
                          key: const ValueKey('backgroundEnabledSetting'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('鎖定螢幕後繼續行車模式'),
                          subtitle: _overlayEnabled
                              ? const Text('使用桌面浮窗時會保持背景定位。')
                              : null,
                          value: _backgroundSession,
                          onChanged:
                              !_drivingPreferencesReady ||
                                  _tracking ||
                                  _starting ||
                                  _stopping ||
                                  _overlayEnabled
                              ? null
                              : (value) => _saveDrivingOption(
                                  _backgroundEnabledKey,
                                  value,
                                ),
                        ),
                      if (_supportsBackground && hasOverlaySettings)
                        SwitchListTile(
                          key: const ValueKey('overlayEnabledSetting'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('桌面測速浮窗'),
                          subtitle: const Text('開始行車後可在其他畫面顯示，長按拖曳可移動。'),
                          value: _overlayEnabled,
                          onChanged:
                              !_drivingPreferencesReady ||
                                  _tracking ||
                                  _starting ||
                                  _stopping
                              ? null
                              : _enableOverlay,
                        ),
                      if (_drivingSettingsMessage != null)
                        Text(_drivingSettingsMessage!),
                      if (hasOverlaySettings) ...[
                        const SizedBox(height: 24),
                        const Divider(),
                        const SizedBox(height: 16),
                        Text(
                          '浮窗車速數字大小：$size sp',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Slider(
                          min: _minSize.toDouble(),
                          max: _maxSize.toDouble(),
                          divisions: (_maxSize - _minSize) ~/ 4,
                          value: size.toDouble(),
                          label: '$size sp',
                          onChanged: (value) =>
                              updatePreview(() => size = value.round()),
                          onChangeEnd: (value) async {
                            _overlaySize = value.round();
                            await preferences.setInt(_sizeKey, _overlaySize);
                            if (mounted) await _updateOverlay();
                          },
                        ),
                        Text('背景透明度：$_transparency%'),
                        Slider(
                          key: const ValueKey('overlayTransparency'),
                          min: 0,
                          max: 100,
                          divisions: 20,
                          value: _transparency.toDouble(),
                          label: '$_transparency%',
                          onChanged: (v) =>
                              updatePreview(() => _transparency = v.round()),
                          onChangeEnd: (v) async {
                            await preferences.setInt(
                              _transparencyKey,
                              v.round(),
                            );
                            if (mounted) await _updateOverlay();
                          },
                        ),
                        for (final isInk in [true, false])
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(isInk ? '字體顏色' : '背景顏色'),
                            trailing: DropdownButton<int>(
                              key: ValueKey(
                                isInk ? 'overlayInk' : 'overlayFill',
                              ),
                              value: isInk ? _ink : _fill,
                              items: [
                                for (final entry in _palette.entries)
                                  DropdownMenuItem(
                                    value: entry.key,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 18,
                                          height: 18,
                                          decoration: BoxDecoration(
                                            color: Color(entry.key),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(entry.value),
                                      ],
                                    ),
                                  ),
                              ],
                              onChanged: (value) async {
                                if (value == null) return;
                                updatePreview(() {
                                  if (isInk) {
                                    _ink = value;
                                  } else {
                                    _fill = value;
                                  }
                                });
                                await preferences.setInt(
                                  isInk ? _inkKey : _fillKey,
                                  value,
                                );
                                if (mounted) await _updateOverlay();
                              },
                            ),
                          ),
                        const SizedBox(height: 16),
                        Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Color(
                                _fill,
                              ).withValues(alpha: 1 - _transparency / 100),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '88',
                                  semanticsLabel: '車速數字預覽',
                                  style: TextStyle(
                                    color: Color(_ink),
                                    fontWeight: FontWeight.bold,
                                    height: 1.1,
                                    fontSize: size.toDouble(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  String _formatCatalogDate(String value) {
    final date = DateTime.tryParse(value)?.toLocal();
    if (date == null) return value;
    String two(int number) => number.toString().padLeft(2, '0');
    return '${date.year}/${two(date.month)}/${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  Future<void> _updateOverlay() async {
    if (!_overlayEnabled || !_tracking) return;
    try {
      await _overlay.invokeMethod<void>('update', {
        'sizeSp': _overlaySize,
        'ink': _ink,
        'fill': _fill,
        'transparency': _transparency,
        'speed': _measuredSpeed == null
            ? null
            : (_measuredSpeed! * 3.6).clamp(0, 250).round(),
        'sampleTimeMs': _measuredSpeed == null
            ? null
            : _position?.timestamp.millisecondsSinceEpoch,
        'distance': _nearest?.distanceMeters.round(),
        'limit': _nearest?.point.speedLimitKmh,
      });
    } on PlatformException {
      if (mounted && _tracking) setState(() => _message = '浮窗無法顯示，請確認上層顯示權限。');
    }
  }

  static const _voiceSettingsKey = 'speed_camera_voice_settings_v1';
  VoiceSettings _voiceSettings = const VoiceSettings();
  bool _voiceEnabled = true;
  bool _speaking = false;
  List<String>? _pendingSpeech;
  int _session = 0;
  String? _message;
  String? _voiceMessage;

  bool get _nativeMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  bool get _supportsBackground =>
      _nativeMobile && widget.backgroundLocationAvailable;

  bool get _isVisible =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repository =
        widget.repository ?? SpeedCameraRepository(baseUrl: widget.apiBaseUrl);
    _mobileRepository =
        widget.mobileRepository ??
        SpeedCameraRepository(baseUrl: widget.apiBaseUrl, mobile: true);
    _osmRepository =
        widget.osmRepository ??
        SpeedCameraRepository(baseUrl: widget.apiBaseUrl, osm: true);
    unawaited(_loadOsmPreference());
    unawaited(_loadMobilePreference());
    unawaited(_loadDrivingPreferences());
    unawaited(_loadCatalog());
    if (widget.androidOverlayAvailable &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_loadOverlaySize());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingOverlayPermission) {
      unawaited(_finishOverlayPermission());
    }
    if (state == AppLifecycleState.detached ||
        (!_backgroundSession &&
            (state == AppLifecycleState.hidden ||
                state == AppLifecycleState.paused))) {
      unawaited(_stopTracking());
    }
  }

  Future<void> _loadCatalog() async {
    setState(() {
      _loading = true;
      _message = null;
    });
    _catalogRevision.value++;
    try {
      final catalog = await _repository.refresh();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _loading = false;
      });
      _catalogRevision.value++;
    } catch (_) {
      final backup = await _repository.readCached();
      if (!mounted) return;
      setState(() {
        _catalog = backup ?? _catalog;
        _loading = false;
        _message = _catalog == null
            ? '目前沒有可用的官方測速資料，請稍後再試。'
            : '連線失敗，繼續使用已下載的離線資料。';
      });
      _catalogRevision.value++;
    }
  }

  Future<void> _loadMobilePreference() async {
    final preferences = await SharedPreferences.getInstance();
    final enabled = preferences.getBool(_mobileEnabledKey) ?? false;
    final cached = await _mobileRepository.readCached();
    if (!mounted) return;
    setState(() {
      _mobileReady = true;
      _mobileEnabled = enabled && cached != null;
      _mobileCatalog = cached;
      if (enabled && cached == null) _mobileMessage = '尚無可用資料，請重新下載。';
    });
    _catalogRevision.value++;
  }

  Future<void> _setMobileEnabled(bool enabled) async {
    if (_mobileLoading) return;
    if (!enabled) {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_mobileEnabledKey, false)) {
        if (mounted) {
          setState(() => _mobileMessage = '無法儲存設定，請再試一次。');
          _catalogRevision.value++;
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _mobileEnabled = false;
        if (_nearest?.point.isMobile == true) _nearest = null;
        _mobileMessage = '已停用，下載資料保留於裝置。';
      });
      _catalogRevision.value++;
      unawaited(_updateOverlay());
      return;
    }
    if (!_mobileEnabled && _mobileCatalog != null) {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_mobileEnabledKey, true)) {
        if (mounted) {
          setState(() => _mobileMessage = '無法儲存設定，請再試一次。');
          _catalogRevision.value++;
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _mobileEnabled = true;
        _mobileMessage = '已啟用先前下載的資料。';
      });
      _catalogRevision.value++;
      return;
    }
    setState(() {
      _mobileLoading = true;
      _mobileMessage = null;
    });
    _catalogRevision.value++;
    try {
      final catalog = await _mobileRepository.refresh();
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_mobileEnabledKey, true)) {
        throw StateError('Unable to save setting');
      }
      if (!mounted) return;
      setState(() {
        _mobileCatalog = catalog;
        _mobileEnabled = true;
        _mobileMessage = '移動式測速資料已更新。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _mobileMessage = _mobileEnabled
            ? '下載失敗，繼續使用已下載的資料。'
            : '下載失敗，尚未啟用移動式測速資料。',
      );
    } finally {
      if (mounted) {
        setState(() => _mobileLoading = false);
        _catalogRevision.value++;
      }
    }
  }

  Future<void> _loadOsmPreference() async {
    final preferences = await SharedPreferences.getInstance();
    final enabled = preferences.getBool(_osmEnabledKey) ?? false;
    final cached = await _osmRepository.readCached();
    if (!mounted) return;
    setState(() {
      _osmReady = true;
      _osmEnabled = enabled && cached != null;
      _osmCatalog = cached;
      if (enabled && cached == null) _osmMessage = '尚無可用資料，請重新下載。';
    });
    _catalogRevision.value++;
  }

  Future<void> _setOsmEnabled(bool enabled) async {
    if (_osmLoading) return;
    if (!enabled) {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_osmEnabledKey, false)) {
        if (mounted) {
          setState(() => _osmMessage = '無法儲存設定，請再試一次。');
          _catalogRevision.value++;
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _osmEnabled = false;
        if (_nearest?.point.isOsm == true) _nearest = null;
        _osmMessage = '已停用，下載資料保留於裝置。';
      });
      _catalogRevision.value++;
      unawaited(_updateOverlay());
      return;
    }
    if (!_osmEnabled && _osmCatalog != null) {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_osmEnabledKey, true)) {
        if (mounted) {
          setState(() => _osmMessage = '無法儲存設定，請再試一次。');
          _catalogRevision.value++;
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _osmEnabled = true;
        _osmMessage = '已啟用先前下載的資料。';
      });
      _catalogRevision.value++;
      return;
    }
    setState(() {
      _osmLoading = true;
      _osmMessage = null;
    });
    _catalogRevision.value++;
    try {
      final catalog = await _osmRepository.refresh();
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(_osmEnabledKey, true)) {
        throw StateError('Unable to save setting');
      }
      if (!mounted) return;
      setState(() {
        _osmCatalog = catalog;
        _osmEnabled = true;
        _osmMessage = 'OSM 社群測速資料已更新。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _osmMessage = _osmEnabled
            ? '下載失敗，繼續使用已下載的資料。'
            : '下載失敗，尚未啟用 OSM 社群測速資料。',
      );
    } finally {
      if (mounted) {
        setState(() => _osmLoading = false);
        _catalogRevision.value++;
      }
    }
  }

  LocationSettings _locationSettings() {
    const accuracy = LocationAccuracy.bestForNavigation;
    const distanceFilter = 0;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        intervalDuration: const Duration(seconds: 2),
        accuracy: accuracy,
        distanceFilter: distanceFilter,
        foregroundNotificationConfig: _backgroundSession
            ? const ForegroundNotificationConfig(
                notificationTitle: '行車測速提醒',
                notificationText: '行車定位中，回到 App 可結束行車模式。',
              )
            : null,
      );
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(
        accuracy: accuracy,
        distanceFilter: distanceFilter,
        activityType: ActivityType.automotiveNavigation,
        allowBackgroundLocationUpdates: _continueInBackground,
        showBackgroundLocationIndicator: _continueInBackground,
      );
    }
    return const LocationSettings(
      accuracy: accuracy,
      distanceFilter: distanceFilter,
    );
  }

  Future<void> _startTracking() async {
    if (_tracking ||
        _starting ||
        _stopping ||
        !_drivingPreferencesReady ||
        !_isVisible ||
        !_hasEnabledCatalog) {
      return;
    }
    final session = ++_session;
    setState(() {
      _starting = true;
      _message = null;
    });
    try {
      if (_overlayEnabled &&
          await _overlay.invokeMethod<bool>('allowed') != true) {
        throw StateError('桌面浮窗權限已關閉，請到測速設定重新啟用。');
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('請先開啟手機定位服務。');
      }
      if (!mounted || session != _session) return;
      var permission = LocationPermission.whileInUse;
      if (!kIsWeb) {
        permission = await Geolocator.checkPermission();
        if (!mounted || session != _session) return;
        if (permission == LocationPermission.denied) {
          permission = await Geolocator.requestPermission();
        }
      }
      if (!mounted || session != _session) return;
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        throw StateError('請在系統設定允許使用 App 期間定位。');
      }
      if (!_isVisible) throw StateError('請回到行車畫面後重新開始。');

      _alerts = SpeedCameraAlerts(_voiceSettings);
      setState(() {
        _tracking = true;
        _starting = false;
      });
      unawaited(_updateOverlay());
      _positionSubscription =
          Geolocator.getPositionStream(
            locationSettings: _locationSettings(),
          ).listen(
            (position) => _handlePosition(position, session),
            onError: (Object error) => _locationEnded(session),
            onDone: () => _locationEnded(session),
          );
      if (_nativeMobile) {
        _serviceSubscription = Geolocator.getServiceStatusStream().listen((
          status,
        ) {
          if (status == ServiceStatus.disabled) _locationEnded(session);
        }, onError: (Object error) => _locationEnded(session));
      }
    } catch (error) {
      if (!mounted || session != _session) return;
      await _stopTracking(
        message: error is StateError ? error.message : '無法啟動定位，請確認定位服務與權限。',
      );
    }
  }

  void _locationEnded(int session) {
    if (!mounted || session != _session) return;
    unawaited(_stopTracking(message: '定位已中斷，請檢查定位服務及權限後重新開始。'));
  }

  void _handlePosition(Position position, int session) {
    final catalog = _catalog;
    if (!mounted || session != _session || !_tracking) {
      return;
    }
    final age = DateTime.now().difference(position.timestamp);
    if (age > const Duration(seconds: 20) ||
        age < const Duration(seconds: -5) ||
        (_position != null &&
            !position.timestamp.isAfter(_position!.timestamp))) {
      return;
    }
    final motionSpeed = _motion.measure(position);
    _fixTimeout?.cancel();
    _fixTimeout = Timer(const Duration(seconds: 12), () {
      if (!mounted || session != _session) return;
      _motion.reset();
      _alerts.invalidate();
      _pendingSpeech = null;
      setState(() {
        _position = null;
        _measuredSpeed = null;
        _nearest = null;
      });
      unawaited(_updateOverlay());
    });
    final reliableMotion =
        motionSpeed != null &&
        motionSpeed >= 2.5 &&
        position.headingAccuracy.isFinite &&
        position.headingAccuracy >= 0 &&
        position.headingAccuracy <= 45 &&
        position.accuracy.isFinite &&
        position.accuracy >= 0 &&
        position.accuracy <= 50;
    final candidates = reliableMotion
        ? suppressDuplicateOsm(
            SpeedCameraDetector.findAhead(
              [
                if (_officialEnabled && catalog != null) ...catalog.points,
                if (_mobileEnabled && _mobileCatalog != null)
                  ..._mobileCatalog!.points,
                if (_osmEnabled && _osmCatalog != null) ..._osmCatalog!.points,
              ],
              latitude: position.latitude,
              longitude: position.longitude,
              accuracyMeters: position.accuracy,
              headingDegrees: position.heading,
              radiusMeters: _voiceEnabled
                  ? _voiceSettings.radius(motionSpeed)
                  : 1000,
            ),
          )
        : const <SpeedCameraCandidate>[];
    final matcher = widget.roadMatcher;
    final roadId = candidates.isEmpty
        ? null
        : matcher?.match(
            latitude: position.latitude,
            longitude: position.longitude,
            accuracyMeters: position.accuracy,
            headingDegrees: position.heading,
          );
    final closest = candidates.where((candidate) {
      if (candidate.distanceMeters > 1000) return false;
      final cameraRoad = matcher?.cameraRoadId(candidate.point.id);
      return roadId == null || cameraRoad == null || roadId == cameraRoad;
    }).firstOrNull;
    final voiceCandidate = selectVoiceCandidate(
      candidates,
      allows: (candidate) =>
          matcher == null ||
          (roadId != null &&
              matcher.cameraRoadId(candidate.point.id) == roadId),
    );
    setState(() {
      _position = position;
      _measuredSpeed = motionSpeed;
      _nearest = closest;
    });
    unawaited(_updateOverlay());
    if (_nativeMobile && _voiceEnabled && reliableMotion) {
      final tracked = _alerts.trackedPoint;
      final trackedDistance = tracked == null
          ? null
          : SpeedCameraDetector.distanceMeters(
              position.latitude,
              position.longitude,
              tracked.latitude,
              tracked.longitude,
            );
      final event = _alerts.update(
        voiceCandidate,
        position.timestamp,
        trackedDistance: trackedDistance,
        speedMps: motionSpeed,
      );
      if (event != null) {
        if (_speaking) {
          _pendingSpeech = event.speechParts;
        } else {
          unawaited(_speak(session, speech: event.speechParts));
        }
      }
    }
  }

  Future<bool> _useTraditionalChinese() async {
    try {
      if (await _tts.setLanguage('zh-TW') == 1) return true;
    } catch (_) {
      // Android can have a restored default engine that is no longer installed.
    }
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    final engines = await _tts.getEngines;
    if (engines is! List) return false;

    for (final engine in engines.whereType<String>()) {
      try {
        await _tts.setEngine(engine);
        if (await _tts.setLanguage('zh-TW') == 1) return true;
      } catch (_) {
        // Try another installed engine before reporting speech is unavailable.
      }
    }
    return false;
  }

  static const _androidSpeech = MethodChannel('taiwan_speed_camera/speech');
  bool _androidSpeechUsed = false;

  Future<void> _speak(
    int session, {
    List<String> speech = const ['固定測速照相，限速60', '800公尺'],
  }) async {
    setState(() {
      _speaking = true;
      _voiceMessage = null;
    });
    try {
      final settings = _voiceSettings;
      final routed =
          defaultTargetPlatform == TargetPlatform.android &&
          settings.playback != VoicePlayback.media;
      if (!routed) {
        await _tts.awaitSpeakCompletion(true);
        if (!await _useTraditionalChinese()) {
          throw StateError('zh-TW voice unavailable');
        }
        await _tts.setSpeechRate(0.47);
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          final configured = await _tts.setIosAudioCategory(
            IosTextToSpeechAudioCategory.playback,
            [
              settings.duck
                  ? IosTextToSpeechAudioCategoryOptions.duckOthers
                  : IosTextToSpeechAudioCategoryOptions.mixWithOthers,
            ],
            settings.playback == VoicePlayback.navigation
                ? IosTextToSpeechAudioMode.voicePrompt
                : IosTextToSpeechAudioMode.defaultMode,
          );
          if (configured == 0) throw StateError('audio session unavailable');
        }
      }
      for (final part in speech) {
        if (!mounted || session != _session || (_tracking && !_voiceEnabled)) {
          return;
        }
        if (routed) _androidSpeechUsed = true;
        final result = routed
            ? await _androidSpeech.invokeMethod<int>('speak', {
                'mode': settings.playback.name,
                'duck': settings.duck,
                'text': part,
              })
            : await _tts.speak(part, focus: settings.duck);
        if (result != 1) throw StateError('speech failed');
      }
    } catch (_) {
      if (mounted && session == _session) {
        setState(() {
          _voiceMessage = '語音播放失敗，請檢查手機的文字轉語音引擎及繁中語音。';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _speaking = false);
        final pending = _pendingSpeech;
        _pendingSpeech = null;
        if (pending != null &&
            session == _session &&
            _tracking &&
            _voiceEnabled) {
          unawaited(_speak(session, speech: pending));
        }
      }
    }
  }

  Future<void> _stopTracking({String? message}) async {
    if ((!_tracking && !_starting) || _stopping) return;
    ++_session;
    _pendingSpeech = null;
    setState(() {
      _starting = false;
      _tracking = false;
      _stopping = true;
      _nearest = null;
      _position = null;
      _measuredSpeed = null;
      _message = message;
    });
    try {
      await _releaseTracking();
    } finally {
      if (mounted) {
        setState(() {
          _stopping = false;
        });
      }
    }
  }

  Future<void> _releaseTracking() async {
    _fixTimeout?.cancel();
    _fixTimeout = null;
    _motion.reset();
    final position = _positionSubscription;
    final service = _serviceSubscription;
    _positionSubscription = null;
    _serviceSubscription = null;
    await Future.wait([
      if (_overlayEnabled) _overlay.invokeMethod<void>('clear'),
      if (position != null) position.cancel().catchError((Object _) {}),
      if (service != null) service.cancel().catchError((Object _) {}),
      if (_androidSpeechUsed)
        _androidSpeech.invokeMethod<void>('stop').catchError((Object _) {}),
      if (_nativeMobile)
        _tts.stop().then<void>((_) {}).catchError((Object _) {}),
    ]);
  }

  @override
  void dispose() {
    ++_session;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_releaseTracking());
    _repository.dispose();
    _mobileRepository.dispose();
    _osmRepository.dispose();
    _catalogRevision.dispose();
    super.dispose();
  }

  Widget _statTile(String title, String value, {Color? color}) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(color: Color(0xFF98A9C2), fontSize: 13),
          ),
          const SizedBox(height: 7),
          Text(
            value,
            style: TextStyle(
              color: color ?? Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF64E2C4);
    final measuredSpeed = _measuredSpeed;
    final speed = measuredSpeed == null
        ? '--'
        : (measuredSpeed * 3.6).clamp(0, 250).round().toString();
    final nearest = _nearest;
    final catalog = _catalog;
    return Scaffold(
      backgroundColor: const Color(0xFF0D1422),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D1422),
        foregroundColor: Colors.white,
        title: const Text('行車測速提醒'),
        actions: [
          IconButton(
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
            tooltip: '測速設定',
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 36),
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF1A3440), Color(0xFF142338)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: const Color(0xFF345669)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _tracking ? 'GPS 行車模式執行中' : 'GPS 行車模式已停止',
                    style: const TextStyle(color: accent, fontSize: 14),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        speed,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 80,
                          height: 1,
                          fontWeight: FontWeight.w300,
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.only(left: 10, bottom: 8),
                        child: Text(
                          'km/h',
                          style: TextStyle(
                            color: Color(0xFFB7C7D8),
                            fontSize: 19,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  const Divider(color: Color(0xFF416071)),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      _statTile(
                        '附近候選測速點',
                        nearest == null
                            ? '無'
                            : '${nearest.distanceMeters.round()} m',
                        color: nearest == null ? null : accent,
                      ),
                      _statTile(
                        '公告速限',
                        nearest?.point.speedLimitKmh == null
                            ? '--'
                            : '${nearest!.point.speedLimitKmh} km/h',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            if (nearest != null)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF17263A),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      nearest.point.isMobile
                          ? (nearest.point.isApproximate
                                ? '移動式測速公告參考位置（非設備確切位置）'
                                : '移動式測速公告地點（不一定正在執法）')
                          : nearest.point.isOsm
                          ? 'OSM 社群測速點（尚未完成道路匹配）'
                          : '附近測速執法點（尚未完成道路匹配）',
                      style: const TextStyle(
                        color: accent,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      nearest.point.address,
                      style: const TextStyle(color: Colors.white, fontSize: 17),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '公告方向：${nearest.point.directionRaw.isEmpty ? "未提供" : nearest.point.directionRaw}',
                      style: const TextStyle(color: Color(0xFFBAC8DA)),
                    ),
                  ],
                ),
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  _message!,
                  style: const TextStyle(color: Color(0xFFFFC89A)),
                ),
              ),
            if (_nativeMobile) ...[
              OutlinedButton.icon(
                onPressed: _speaking || _starting || _stopping
                    ? null
                    : () => unawaited(_speak(_session)),
                icon: const Icon(Icons.volume_up_outlined),
                label: const Text('試播語音提醒'),
              ),
              if (_voiceMessage != null)
                Text(
                  _voiceMessage!,
                  style: const TextStyle(color: Color(0xFFFFC89A)),
                ),
            ],
            const SizedBox(height: 22),
            SizedBox(
              height: 56,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _tracking ? const Color(0xFFD97E77) : accent,
                  foregroundColor: const Color(0xFF102132),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed:
                    _starting ||
                        _stopping ||
                        !_drivingPreferencesReady ||
                        (_speaking && !_tracking) ||
                        (!_tracking && !_hasEnabledCatalog)
                    ? null
                    : _tracking
                    ? _stopTracking
                    : _startTracking,
                icon: Icon(
                  _tracking ? Icons.stop_rounded : Icons.navigation_rounded,
                ),
                label: Text(
                  _tracking ? '結束行車模式' : '開始行車模式',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              _loading
                  ? '正在取得官方資料…'
                  : catalog == null
                  ? '尚無可用測速資料'
                  : '警政署公開資料：${catalog.points.length} 處',
              style: const TextStyle(color: Color(0xFF8FA2BA), fontSize: 12),
            ),
            const SizedBox(height: 12),
            const Text(
              '本功能使用警政署公開資料，僅供行車安全輔助。GPS 有誤差，'
              '距離與方向篩選無法排除高架、對向或平行道路。'
              '手機可在行程開始前選擇鎖屏後繼續定位。結束行程、離開此頁或關閉 App 後，請勿依賴提醒。'
              '行車請勿操作手機，請以現場標誌及法定速限為準。',
              style: TextStyle(
                color: Color(0xFF8293A8),
                height: 1.55,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
