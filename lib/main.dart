import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'api.dart';
import 'form.dart';
import 'immich/immich_store.dart';
import 'journal.dart';
import 'local/local_store.dart';
import 'media_screen.dart';
import 'settings.dart';

const _kPrefNotesDir = 'notes_dir_uri';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  // Default is 1000 entries / 100 MiB — a 320px thumb decodes to ~410KB,
  // so only ~250 tiles fit and scrolling back refetches them. Raised so a
  // scrolled-through library stays cached (the lightbox's full-res decodes
  // still churn this — they're capped in viewer.dart).
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 2000;
  cache.maximumSizeBytes = 256 << 20;
  runApp(const DiurnApp());
}

/// Appearance lives in app-local configuration and is applied at startup and
/// after each settings save.
class DiurnApp extends StatefulWidget {
  const DiurnApp({super.key});

  @override
  State<DiurnApp> createState() => _DiurnAppState();
}

class _DiurnAppState extends State<DiurnApp> {
  ThemeMode _themeMode = ThemeMode.system;
  Color _accent = const Color(0xff22c55e); // green default

  /// profile = the app-local settings profile.
  void applyAppearance(Map<String, dynamic>? profile) {
    if (profile == null) return;
    setState(() {
      switch (profile['theme_mode'] as String?) {
        case 'dark':
          _themeMode = ThemeMode.dark;
        case 'light':
          _themeMode = ThemeMode.light;
        default:
          _themeMode = ThemeMode.system;
      }
      final hex = profile['accent_color'] as String?;
      if (hex != null && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) {
        _accent = Color(int.parse(hex.substring(1), radix: 16) | 0xff000000);
      }
    });
  }

  ThemeData _theme(Brightness brightness) => ThemeData(
        useMaterial3: true,
        colorScheme:
            ColorScheme.fromSeed(seedColor: _accent, brightness: brightness),
        scaffoldBackgroundColor:
            brightness == Brightness.dark ? const Color(0xff09090b) : null,
        appBarTheme: AppBarTheme(
          backgroundColor:
              brightness == Brightness.dark ? const Color(0xff18181b) : null,
        ),
      );

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Diurn',
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: _themeMode,
      home: HomeScreen(onAppearance: applyAppearance),
    );
  }
}

/// Bootstraps the persisted SAF notes folder, then creates the four tabs.
class HomeScreen extends StatefulWidget {
  /// Applies the profile's theme mode + accent (called after connect and
  /// whenever settings are saved).
  final void Function(Map<String, dynamic>? profile)? onAppearance;
  const HomeScreen({super.key, this.onAppearance});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 1; // Journal is the landing page
  Api? _api;
  bool _booting = true;
  String? _storageError;

  /// Bumped when profile settings may have changed (folders, etc.) so tabs
  /// refetch — TabBarView keeps tab state alive across navigations.
  final ValueNotifier<int> _refreshTick = ValueNotifier(0);
  final ValueNotifier<int> _mediaRefreshTick = ValueNotifier(0);
  final ValueNotifier<int> _formRefreshTick = ValueNotifier(0);

  /// Bumped when the FAB asks the Settings tab to save itself.
  final ValueNotifier<int> _saveTrigger = ValueNotifier(0);

  /// Grid density percent (50-200): media tiles, journal cards.
  final ValueNotifier<int> _gridScale = ValueNotifier(100);
  final ValueNotifier<int> _journalGridScale = ValueNotifier(100);

  /// Today tab: the FAB becomes Write — triggers the form save.
  final ValueNotifier<int> _writeTrigger = ValueNotifier(0);

  /// Settings form has unsaved changes — ask before navigating away.
  final ValueNotifier<bool> _settingsDirty = ValueNotifier(false);

  /// Tab widgets are created once per connection. Offstage preserves their
  /// state without laying out or painting hidden media grids.
  Api? _pagesApi;
  List<Widget>? _pages;

  @override
  void dispose() {
    _refreshTick.dispose();
    _mediaRefreshTick.dispose();
    _formRefreshTick.dispose();
    _saveTrigger.dispose();
    _writeTrigger.dispose();
    _settingsDirty.dispose();
    _gridScale.dispose();
    _journalGridScale.dispose();
    PhotoManager.removeChangeCallback(_onDeviceMediaChanged);
    unawaited(PhotoManager.stopChangeNotify().catchError((_) {}));
    super.dispose();
  }

  /// Keeps the grid-scale notifiers in sync with a saved/fetched profile.
  void _applyGridScale(Map<String, dynamic>? profile) {
    final v = (profile?['grid_scale'] as num?)?.toInt() ?? 100;
    _gridScale.value = v.clamp(50, 200);
    final j =
        (profile?['journal_grid_scale'] as num?)?.toInt() ?? 100;
    _journalGridScale.value = j.clamp(50, 200);
  }

  /// Single navigation entry point. Leaving Settings with unsaved changes
  /// asks first; actual saves publish refreshes through [onSaved].
  Future<void> _select(int i) async {
    if (_index == 3 && i != 3 && _settingsDirty.value && mounted) {
      final action = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Unsaved changes'),
          content: const Text(
              'Your settings have changes that were not saved yet. Save them '
              'before leaving?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'cancel'),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'discard'),
              child: const Text('Discard changes'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (!mounted || action == null) return; // cancel — stay on settings
      if (action == 'save') _saveTrigger.value++;
      if (action == 'discard') _settingsDirty.value = false;
    }
    if (i == _index) return;
    final enteringToday = i == 0;
    setState(() => _index = i);
    if (enteringToday) {
      // Only Today refreshes on entry, so deleted notes disappear from
      // calendar markers. Do not rescan every tab merely for leaving Settings;
      // an actual settings save publishes its own targeted refresh.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _formRefreshTick.value++;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _boot();
    PhotoManager.addChangeCallback(_onDeviceMediaChanged);
    unawaited(PhotoManager.startChangeNotify().catchError((_) {}));
  }

  void _onDeviceMediaChanged(MethodCall _) {
    _api?.invalidateDeviceMedia();
    if (!mounted) return;
    _mediaRefreshTick.value++;
    _formRefreshTick.value++;
  }

  Future<void> _boot() async {
    setState(() => _booting = true);
    final prefs = await SharedPreferences.getInstance();
    // Remove credentials used by the deprecated Diurn-server integration.
    for (final key in ['server_url', 'server_user', 'server_pass']) {
      await prefs.remove(key);
    }
    final notesUri = prefs.getString(_kPrefNotesDir);
    if (notesUri != null) {
      await _openLocal(notesUri);
      return;
    }
    if (mounted) setState(() => _booting = false);
  }

  Future<void> _openLocal(String uri) async {
    try {
      final api = Api(
        LocalStore(uri),
        immich: await ImmichStore.load(),
      );
      // Initializes app-local defaults before any tab reads them.
      await api.settings();
      if (!mounted) return;
      setState(() {
        _api = api;
        _booting = false;
        _storageError = null;
      });
      _loadAppearance();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _booting = false;
        _storageError = '$e';
      });
    }
  }

  Future<void> _chooseNotesFolder() async {
    try {
      final picked = await Saf().pickDirectory();
      if (picked == null || !mounted) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPrefNotesDir, picked.uri);
      await _openLocal(picked.uri);
    } catch (e) {
      if (!mounted) return;
      if (_api != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not change notes folder: $e')),
        );
      } else {
        setState(() => _storageError = '$e');
      }
    }
  }

  /// Theme mode + accent from the profile — applied at the app level.
  Future<void> _loadAppearance() async {
    try {
      final s = await _api!.settings();
      if (!mounted) return;
      final profile = s['profile'] as Map<String, dynamic>?;
      widget.onAppearance?.call(profile);
      _applyGridScale(profile);
    } catch (_) {
      // appearance is cosmetic — never block the connect flow
    }
  }

  List<Widget> _pagesFor(Api api) {
    if (_pagesApi == api && _pages != null) return _pages!;
    _pagesApi = api;
    _pages = [
      FormScreen(
        api: api,
        refreshSignal: _formRefreshTick,
        saveTrigger: _writeTrigger,
        onOpenSettings: () => setState(() => _index = 3),
        onSaved: () => _mediaRefreshTick.value++,
      ),
      JournalScreen(
        api: api,
        refreshSignal: _mediaRefreshTick,
        gridScale: _journalGridScale,
      ),
      MediaScreen(
        api: api,
        refreshSignal: _mediaRefreshTick,
        gridScale: _gridScale,
        onOpenSettings: () => setState(() => _index = 3),
      ),
      SettingsScreen(
        api: api,
        onChangeNotesFolder: _chooseNotesFolder,
        onSaved: () {
          _refreshTick.value++;
          _mediaRefreshTick.value++;
          _formRefreshTick.value++;
        },
        saveTrigger: _saveTrigger,
        refreshSignal: _refreshTick,
        onAppearanceChanged: (p) {
          widget.onAppearance?.call(p);
          _applyGridScale(p);
        },
        dirtyNotifier: _settingsDirty,
      ),
    ];
    return _pages!;
  }

  @override
  Widget build(BuildContext context) {
    if (_booting) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final api = _api;
    if (api == null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      'assets/diurn_logo.jpeg',
                      width: 96,
                      height: 96,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('Diurn',
                      style: Theme.of(context).textTheme.headlineMedium),
                  const SizedBox(height: 8),
                  const Text(
                    'Your journal stays on this device. Choose a folder for '
                    'notes. Settings can be imported or exported whenever '
                    'you need them.',
                    textAlign: TextAlign.center,
                  ),
                  if (_storageError != null) ...[
                    const SizedBox(height: 12),
                    Text(_storageError!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.redAccent)),
                  ],
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _chooseNotesFolder,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('Choose notes folder'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            for (final (i, page) in _pagesFor(api).indexed)
              Offstage(
                offstage: i != _index,
                child: IgnorePointer(
                  ignoring: i != _index,
                  child: ExcludeSemantics(
                    excluding: i != _index,
                    child: TickerMode(
                      enabled: i == _index,
                      child: page,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      floatingActionButton: _index == 3
          ? FloatingActionButton(
              shape: const CircleBorder(),
              onPressed: () => _saveTrigger.value++,
              tooltip: 'Save settings',
              child: const Icon(Icons.save_outlined),
            )
          : _index == 0
              ? FloatingActionButton(
                  shape: const CircleBorder(),
                  onPressed: () => _writeTrigger.value++,
                  tooltip: 'Write note',
                  child: const Icon(Icons.edit_note_outlined),
                )
              : FloatingActionButton(
                  shape: const CircleBorder(),
                  onPressed: () => _select(0),
                  tooltip: 'Add entry',
                  child: const Icon(Icons.add),
                ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 6,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _NavItem(
              icon: Icons.edit_note_outlined,
              label: 'Today',
              selected: _index == 0,
              onTap: () => _select(0),
            ),
            _NavItem(
              icon: Icons.book_outlined,
              label: 'Journal',
              selected: _index == 1,
              onTap: () => _select(1),
            ),
            const SizedBox(width: 48), // notch gap for the FAB
            _NavItem(
              icon: Icons.photo_library_outlined,
              label: 'Media',
              selected: _index == 2,
              onTap: () => _select(2),
            ),
            _NavItem(
              icon: Icons.settings_outlined,
              label: 'Settings',
              selected: _index == 3,
              onTap: () => _select(3),
            ),
          ],
        ),
      ),
    );
  }
}

/// One destination in the bottom bar.
class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = selected ? cs.primary : cs.onSurface.withValues(alpha: 0.45);
    return InkResponse(
      onTap: onTap,
      radius: 40,
      highlightShape: BoxShape.circle,
      splashColor: cs.primary.withValues(alpha: 0.16),
      highlightColor: cs.primary.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: selected ? 1.08 : 1,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 10, color: color)),
          ],
        ),
      ),
    );
  }
}
