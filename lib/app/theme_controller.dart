import '../core/theme/life_options.dart';
import 'dart:convert';
import '../core/theme/theme_pack.dart';
import '../core/theme/theme_bundle.dart';

import 'package:flutter/material.dart';
import 'package:trace_stone/data/repositories/sync_preferences.dart';

import '../core/theme/app_theme.dart';
import '../core/theme/theme_engine.dart';

class ThemeController extends ChangeNotifier {
  static const _paletteKey = 'theme.palette';
  static const _themeModeKey = 'theme.mode';

  static const _libraryKey = 'theme.library.v1';
  static const _deskKey = 'theme.desk.v1';
  Map<String, ThemeManifest> _installed = {};
  Map<String, ThemeManifest> _previous = {};
  Map<String, DeskLayout> _desks = {};
  Iterable<ThemeManifest> get installed => _installed.values;
  ThemeManifest? installedById(String id) => _installed[id];
  bool canRollback(String id) => _previous.containsKey(id);
  ThemeManifest? _undo;
  final _tones = <String, ThemeScene>{};
  final _mediaHashes = <String, String>{};
  bool mediaMissing(ThemeManifest m) =>
      m.layout.style.assets.isEmpty && _mediaHashes.containsKey(_assetKey(m));
  bool canRepair(ThemeManifest m) {
    final old = _installed[m.id];
    return old != null &&
        mediaMissing(old) &&
        _assetKey(old) == _assetKey(m) &&
        m.layout.style.assets.isNotEmpty &&
        ThemeBundle.digest(ThemeBundle.encode(m)) ==
            _mediaHashes[_assetKey(old)];
  }

  String _classicId = 'journal';
  ThemeManifest get classic => ThemeRegistry.lookup(_classicId);
  ThemeManifest preferred(ThemeManifest m) =>
      m.id.startsWith('user-') ? m : m.withTone(_tones[m.id]);
  String? get _undoId => _undo?.id;
  bool get canUndo => _undoId != null;
  DeskLayout get desk => _desks[_current.id] ?? _current.layout.desk;
  DeskLayout deskFor(ThemeManifest item) => _desks[item.id] ?? item.layout.desk;
  ThemeManifest _current = ThemeRegistry.baseline;
  ThemeMode _themeMode = ThemeMode.system;
  bool _loaded = false;
  final _life = <String, LifeOptions>{};
  LifeOptions get globalLife => _life['*'] ?? const LifeOptions();
  String _family(ThemeManifest m) => m.classic ? 'classic' : m.id;
  LifeOptions lifeFor(ThemeManifest m) => _life[_family(m)] ?? globalLife;
  Future<void> saveLife(ThemeManifest? item, LifeOptions? options) async {
    final prefs = await SharedPreferences.getInstance();
    final key = item == null ? '*' : _family(item);
    if (options == null) {
      _life.remove(key);
    } else {
      _life[key] = options;
    }
    await prefs.setString('theme.life', jsonEncode(_life));
    notifyListeners();
  }

  String? _lastArrival;
  bool startDay(DateTime now) {
    final day = now.toIso8601String().substring(0, 10);
    if (_lastArrival == day || !_loaded) return false;
    _lastArrival = day;
    _rememberDay(day);
    return true;
  }

  Future<void> _rememberDay(String day) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('theme.life.day', day);
    } catch (_) {
      // A cosmetic preference must never block opening a journal.
    }
  }

  bool _ambient = true;
  bool get ambient => _ambient;
  Future<void> setAmbient(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('theme.ambient', value);
    _ambient = value;
    notifyListeners();
  }

  ThemeManifest get current => _current;
  ThemePalette get palette => _current.effectivePalette;
  ThemeMode get themeMode => _themeMode;
  bool get isLoaded => _loaded;

  // Bootstrap only the selected theme. Inactive media and rollback copies
  // are not needed to draw the first frame.
  Future<void>? _initializing;
  Future<void> initialize() => _initializing ??= _loadAtStartup();
  Future<void> _loadAtStartup() async {
    try {
      await _read(startup: true);
    } catch (error, stack) {
      FlutterError.reportError(FlutterErrorDetails(
          exception: error, stack: stack, library: 'theme preferences'));
    }
  }

  bool _deferredMedia = false;
  Future<void>? _hydrating;
  Future<void> ensureLibrary() async {
    if (!_deferredMedia) return;
    await (_hydrating ??=
        _loadDeferred().whenComplete(() => _hydrating = null));
  }

  Future<ThemeManifest> _restoreMedia(
      ThemeManifest meta, String key, Object? payload) async {
    if (payload is! String || payload.length > ThemeBundle.limit * 2)
      return meta;
    try {
      final bytes = base64Decode(payload);
      final stamp = _mediaHashes[key];
      if (stamp != null && ThemeBundle.digest(bytes) != stamp) return meta;
      final full = await ThemeBundle.parse(bytes);
      if (_assetKey(full) == key) return full;
    } on FormatException {
      // A damaged cache should not prevent using the built-in template.
    }
    return meta;
  }

  Future<void> _loadDeferred() async {
    final prefs = await SharedPreferences.getInstance();
    final installed = _installed, previous = _previous;
    for (final items in [installed, previous]) {
      for (final meta in items.values.toList()) {
        if (meta.layout.style.assets.isNotEmpty) continue;
        final key = _assetKey(meta);
        if (!prefs.containsKey(key)) continue;
        final full = await _restoreMedia(meta, key, prefs.get(key));
        if (!identical(installed, _installed) ||
            !identical(previous, _previous)) return;
        items[meta.id] = full;
      }
    }
    _deferredMedia = false;
    notifyListeners();
  }

  ThemeManifest? _resolved;
  DeskLayout? _resolvedDesk;
  ThemeData? _light, _dark;
  ThemeData _theme(bool dark) {
    final layout = _desks[_current.id];
    if (!identical(_resolved, _current) || !identical(_resolvedDesk, layout)) {
      _resolved = _current;
      _resolvedDesk = layout;
      _light = null;
      _dark = null;
    }
    if (dark) return _dark ??= _current.resolve(dark: true, desk: layout);
    return _light ??= _current.resolve(dark: false, desk: layout);
  }

  ThemeData get lightTheme => _theme(false);
  ThemeData get darkTheme => _theme(true);

  Future<void> reload() => _read();
  Future<void> _read({bool startup = false}) async {
    var deferred = false;
    final prefs = await SharedPreferences.getInstance();
    String? read(String key) =>
        switch (prefs.get(key)) { String v => v, _ => null };
    final paletteName = read(_paletteKey);
    final mode = _modeByName(read(_themeModeKey)) ?? ThemeMode.system;
    _mediaHashes.clear();
    _installed = {};
    _previous = {};
    _desks = {};
    _undo = null;
    final list = prefs.get(_libraryKey);
    if (list is List) {
      for (final raw in list.take(64)) {
        if (raw is! String ||
            raw.length > ThemePack.maxBytes + 68 ||
            raw.startsWith('v2:') && raw.length < 69) continue;
        try {
          final encoded = raw.startsWith('v2:') ? raw.substring(68) : raw;
          final meta = ThemePack.parse(utf8.encode(encoded));
          if (raw.startsWith('v2:')) {
            final stamp = raw.substring(3, 67);
            if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(stamp) || raw[67] != ':')
              continue;
            _mediaHashes[_assetKey(meta)] = stamp;
          }
          final key = _assetKey(meta);
          final inactive = startup &&
              (meta.id != paletteName || _installed.containsKey(meta.id));
          if (inactive && prefs.containsKey(key)) deferred = true;
          final m = inactive ? meta : await _restoreMedia(meta, key, read(key));
          if (_installed.containsKey(m.id)) {
            _previous[m.id] = m;
          } else {
            _installed[m.id] = m;
          }
        } on FormatException {
          continue;
        }
      }
    }
    final layouts = prefs.get(_deskKey);
    if (layouts is List) {
      for (final raw in layouts.take(64)) {
        if (raw is! String || raw.length > 2048) continue;
        try {
          final record = jsonDecode(raw);
          if (record is! Map<String, dynamic> || record['id'] is! String)
            continue;
          final validated = ThemePack.decode({
            ...ThemePack.encode(ThemeRegistry.dashboard),
            'id': 'user-desk',
            'license': '个人使用',
            'order': record['order'],
            'full': record['full']
          });
          final id = record['id'] as String;
          if (_installed.containsKey(id) ||
              ThemeRegistry.all.any((m) => m.id == id)) {
            _desks[id] = validated.layout.desk;
          }
        } on FormatException {
          continue;
        }
      }
    }
    _tones.clear();
    for (final m in ThemeRegistry.all) {
      final saved = read('theme.tint.${m.id}');
      final tone = m.variants.where((v) => v.$2?.name == saved).firstOrNull?.$2;
      if (tone != null && !m.classic) _tones[m.id] = tone;
    }
    _current =
        _installed[paletteName] ?? preferred(ThemeRegistry.lookup(paletteName));
    final last = ThemeRegistry.lookup(read('theme.classic'));
    _classicId = _current.classic
        ? _current.id
        : last.classic
            ? last.id
            : 'journal';
    if (_current.layout.style.family != null) {
      try {
        await ThemeBundle.activate(_current);
      } catch (_) {
        _current = ThemePack.decode(ThemePack.encode(_current));
      }
    }
    _themeMode = mode;
    _ambient = prefs.get('theme.ambient') != false;
    _lastArrival = read('theme.life.day');
    _life.clear();
    final rawLife = prefs.get('theme.life');
    if (rawLife is String) {
      try {
        final stored = jsonDecode(rawLife);
        if (stored is Map<String, dynamic>) {
          for (final e in stored.entries) {
            if (e.value is Map) _life[e.key] = LifeOptions.from(e.value as Map);
          }
        }
      } on FormatException {/* Preserve other preferences on a bad value. */}
    }
    _deferredMedia = deferred;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setPalette(ThemePalette palette) =>
      select(ThemeRegistry.lookup(palette.name));

  Future<void> select(ThemeManifest theme) async {
    if (theme.layout.style.family != null) await ThemeBundle.activate(theme);
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_paletteKey, theme.id))
      throw StateError('无法保存主题');
    if (theme.classic) {
      _classicId = theme.id;
      await prefs.setString('theme.classic', theme.id);
    } else if (!theme.id.startsWith('user-')) {
      if (theme.tone == null) {
        _tones.remove(theme.id);
      } else {
        _tones[theme.id] = theme.tone!;
      }
      await prefs.setString('theme.tint.${theme.id}', theme.tone?.name ?? '');
    }
    if (theme.id != _current.id || theme.tone != _current.tone)
      _undo = _current;
    _current = theme;
    notifyListeners();
  }

  Future<void> undo() async {
    final id = _undoId;
    if (id != null) await select(_installed[id] ?? _undo!);
  }

  Future<void> saveDesk(DeskLayout layout) async {
    final id = _current.id;
    await _saveDesks({..._desks, id: layout});
  }

  Future<void> _saveDesks(Map<String, DeskLayout> next) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setStringList(_deskKey, [
      for (final e in next.entries)
        jsonEncode({
          'id': e.key,
          'order': e.value.order.map((i) => i.name).toList(),
          'full': e.value.full.map((i) => i.name).toList()
        })
    ]);
    if (!ok) throw StateError('无法保存布局');
    _desks = next;
    notifyListeners();
  }

  String _assetKey(ThemeManifest m) =>
      'localShinenMedia.${ThemeBundle.digest(utf8.encode(jsonEncode(ThemePack.encode(m))))}';

  Future<void> _saveLibrary(Map<String, ThemeManifest> items,
      Map<String, ThemeManifest> backups) async {
    if (items.length > 32) throw const FormatException('最多保存 32 套个人主题');
    final prefs = await SharedPreferences.getInstance();
    final staged = <String, String>{};
    final hashes = <String, String>{};
    final metadata = <String>[];
    int total = 0;
    for (final entry in [...items.values, ...backups.values]) {
      final raw = jsonEncode(ThemePack.encode(entry));
      final key = _assetKey(entry);
      if (entry.layout.style.assets.isNotEmpty) {
        final data = ThemeBundle.encode(entry);
        total += data.length;
        if (total > 16 * 1024 * 1024)
          throw const FormatException('本地素材与备份超过 16 MiB');
        hashes[key] = ThemeBundle.digest(data);
        final old = prefs.get(key);
        final value = base64Encode(data);
        if (old != value) staged[key] = value;
      } else if (_mediaHashes[key] case final hash?) {
        hashes[key] = hash;
      }
      metadata.add(hashes[key] == null ? raw : 'v2:${hashes[key]}:$raw');
    }
    final written = <String, Object?>{};
    try {
      for (final e in staged.entries) {
        written[e.key] = prefs.get(e.key);
        if (!await prefs.setString(e.key, e.value)) throw StateError('保存素材失败');
      }
      if (!await prefs.setStringList(_libraryKey, metadata))
        throw StateError('无法保存主题库');
    } catch (_) {
      for (final e in written.entries) {
        if (e.value case final String previous) {
          await prefs.setString(e.key, previous);
        } else {
          await prefs.remove(e.key);
        }
      }
      rethrow;
    }
    _mediaHashes
      ..clear()
      ..addAll(hashes);
    final keep = hashes.keys;
    _installed = items;
    _previous = backups;
    _current = items[_current.id] ?? _current;
    notifyListeners();
    for (final k in prefs
        .getKeys()
        .where((k) => k.startsWith('localShinenMedia.') && !keep.contains(k))
        .toList()) {
      await prefs.remove(k);
    }
  }

  Future<void> install(ThemeManifest incoming) async {
    await ensureLibrary();
    final theme = await ThemeBundle.compose(
        ThemePack.encode(incoming), incoming.layout.style.assets);
    final old = _installed[theme.id];
    if (canRepair(theme)) {
      await ThemeBundle.activate(theme);
      await _saveLibrary({..._installed, theme.id: theme}, _previous);
      return;
    }
    if (old != null &&
        (theme.version <= old.version || theme.author != old.author)) {
      throw const FormatException('更新须来自同名作者且版本更高，请另存为新主题');
    }
    await ThemeBundle.activate(theme);
    await _saveLibrary({..._installed, theme.id: theme},
        {..._previous, if (old != null) theme.id: old});
  }

  Future<void> rollback(String id) async {
    await ensureLibrary();
    final previous = _previous[id];
    if (previous == null) return;
    await ThemeBundle.activate(previous);
    await _saveLibrary(
        {..._installed, id: previous}, {..._previous}..remove(id));
  }

  Future<void> uninstall(String id) async {
    await ensureLibrary();
    if (!_installed.containsKey(id)) return;
    if (_current.id == id) await select(ThemeRegistry.baseline);
    if (_undoId == id) _undo = null;
    await _saveLibrary({..._installed}..remove(id), {..._previous}..remove(id));
    if (_desks.containsKey(id)) await _saveDesks({..._desks}..remove(id));
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('theme.rating.$id');
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
    notifyListeners();
  }

  ThemeMode? _modeByName(String? name) {
    return switch (name) {
      'system' => ThemeMode.system,
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => null,
    };
  }
}

final themeController = ThemeController();
