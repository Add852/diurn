import 'dart:async';

import 'package:flutter/material.dart';
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'connect_form.dart';
import 'form.dart';
import 'journal.dart';
import 'local/local_store.dart';
import 'media_screen.dart';
import 'settings.dart';

const _kPrefUrl = 'server_url';
const _kPrefUser = 'server_user';
const _kPrefPass = 'server_pass';
const _kPrefNotesDir = 'notes_dir_uri';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Default is 1000 entries / 100 MiB — a 400px thumb decodes to ~640KB, so
  // only ~160 tiles fit and scrolling back refetches them. Raised so a
  // scrolled-through library stays cached (the lightbox's full-res decodes
  // still churn this — they're capped in viewer.dart).
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 2000;
  cache.maximumSizeBytes = 256 << 20;
  runApp(const DiurnApp());
}

/// Appearance (theme mode + accent) lives in the server profile and is
/// applied on connect and after each settings save.
class DiurnApp extends StatefulWidget {
  const DiurnApp({super.key});

  @override
  State<DiurnApp> createState() => _DiurnAppState();
}

class _DiurnAppState extends State<DiurnApp> {
  ThemeMode _themeMode = ThemeMode.system;
  Color _accent = const Color(0xff22c55e); // green default

  /// profile = the "profile" object from GET/PUT /api/settings.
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
      title: 'diurn',
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: _themeMode,
      home: HomeScreen(onAppearance: applyAppearance),
    );
  }
}

/// Bootstraps: load saved server URL -> /api/config -> tabs.
/// No saved URL, unreachable server, or gear tap -> connect form.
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
  String _savedUrl = kDefaultUrl;
  String? _savedUser;
  String? _savedPass;
  String? _authMode; // 'setup' | 'password' | null
  String? _hintUser; // username hint from /api/auth/status
  bool _booting = true;
  bool _remoteLogin = false;
  String? _storageError;

  /// Bumped when profile settings may have changed (folders, etc.) so tabs
  /// refetch — TabBarView keeps tab state alive across navigations.
  final ValueNotifier<int> _refreshTick = ValueNotifier(0);

  /// Bumped when the FAB asks the Settings tab to save itself.
  final ValueNotifier<int> _saveTrigger = ValueNotifier(0);

  /// Grid density percent (50-200): media tiles, journal cards.
  final ValueNotifier<int> _gridScale = ValueNotifier(100);
  final ValueNotifier<int> _journalGridScale = ValueNotifier(100);

  /// Today tab: the FAB becomes Write — triggers the form save.
  final ValueNotifier<int> _writeTrigger = ValueNotifier(0);

  /// Settings form has unsaved changes — ask before navigating away.
  final ValueNotifier<bool> _settingsDirty = ValueNotifier(false);

  /// Tab widgets are created once per connection. Rebuilding the IndexedStack
  /// with fresh child widgets rebuilt every offstage tab on every tap —
  /// including all journal parsing, media grouping, and the settings form.
  Api? _pagesApi;
  List<Widget>? _pages;

  @override
  void dispose() {
    _refreshTick.dispose();
    _saveTrigger.dispose();
    _writeTrigger.dispose();
    _settingsDirty.dispose();
    _gridScale.dispose();
    _journalGridScale.dispose();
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

  /// Single navigation entry point: entering OR leaving Settings bumps the
  /// refresh signal — the tab always loads the last saved settings. Leaving
  /// with unsaved changes asks first (Save / Discard / Cancel).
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
    final leavingSettings = _index == 3 && i != 3;
    setState(() => _index = i);
    if (leavingSettings) {
      // Refresh only AFTER leaving Settings. Checking `_index == 3` after the
      // setState made this condition impossible, so the expensive form
      // rebuild used to happen on ENTERING Settings instead — the spike.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshTick.value++;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    setState(() => _booting = true);
    final prefs = await SharedPreferences.getInstance();
    _savedUrl = prefs.getString(_kPrefUrl) ?? kDefaultUrl;
    _savedUser = prefs.getString(_kPrefUser);
    _savedPass = prefs.getString(_kPrefPass);
    final notesUri = prefs.getString(_kPrefNotesDir);
    if (notesUri != null) {
      await _openLocal(notesUri);
      return;
    }
    if (!mounted) return;
    setState(() => _booting = false);
    // Existing remote installs keep working; fresh installs choose local
    // storage first instead of being forced through server setup.
    if (prefs.containsKey(_kPrefUrl)) {
      setState(() => _remoteLogin = true);
      await _connect(_savedUrl, _savedUser, _savedPass);
    }
  }

  Future<void> _openLocal(String uri) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final api = Api(
        '',
        local: LocalStore(uri),
        remoteMedia: prefs.containsKey(_kPrefUrl)
            ? Api(_savedUrl, username: _savedUser, password: _savedPass)
            : null,
      );
      // Validates the persisted grant and initializes app-local defaults.
      await api.settings();
      if (!mounted) return;
      setState(() {
        _api = api;
        _booting = false;
        _storageError = null;
        _remoteLogin = false;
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
      if (mounted) setState(() => _storageError = '$e');
    }
  }

  void _changeStorage() {
    setState(() {
      _api = null;
      _pages = null;
      _pagesApi = null;
      _remoteLogin = false;
      _storageError = null;
    });
  }

  Future<void> _connect(String base, String? user, String? pass) async {
    try {
      // config doubles as the auth check (401 -> credential fallback below)
      await Api(base, username: user, password: pass).config();
      if (!mounted) return;
      // Fresh install: config is open pre-setup, but there is no profile yet —
      // route to the setup screen instead of the (broken) tabs.
      final st = await Api(base).authStatus();
      if (!mounted) return;
      if (st['needs_setup'] == true) {
        setState(() {
          _authMode = 'setup';
          _hintUser = null;
        });
        return;
      }
      setState(() {
        _api = Api(base, username: user, password: pass);
        _authMode = null;
      });
      _loadAppearance();
    } catch (e) {
      // 401 -> ask the server which credentials it wants (and whose name to show)
      if ('$e'.contains('Unauthorized') || '$e'.contains('401')) {
        try {
          final st = await Api(base).authStatus();
          if (!mounted) return;
          setState(() {
            _authMode = st['mode'] as String? ?? 'password';
            _hintUser = st['username'] as String?;
          });
        } catch (_) {}
      }
    }
  }

  Future<void> _onConnected(
      String base, String? user, String? pass, List<String> roots) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPrefUrl, base);
    if (user == null || pass == null) {
      await prefs.remove(_kPrefUser);
      await prefs.remove(_kPrefPass);
    } else {
      await prefs.setString(_kPrefUser, user);
      await prefs.setString(_kPrefPass, pass);
    }
    if (!mounted) return;
    final notesUri = prefs.getString(_kPrefNotesDir);
    final remote = Api(base, username: user, password: pass);
    setState(() {
      _savedUrl = base;
      _savedUser = user;
      _savedPass = pass;
      // With a local notes folder, the remote server supplements media only;
      // notes and configuration remain local. Otherwise keep remote-only mode.
      _api = notesUri == null
          ? remote
          : Api('', local: LocalStore(notesUri), remoteMedia: remote);
    });
    _loadAppearance();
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

  /// Called by Settings after account update/reset.
  Future<void> _setCredentials(String? user, String? pass) async {
    final prefs = await SharedPreferences.getInstance();
    final newUser = user ?? _savedUser;
    final newPass = pass ?? _savedPass;
    if (newUser != null) await prefs.setString(_kPrefUser, newUser);
    if (newPass != null) await prefs.setString(_kPrefPass, newPass);
    if (!mounted) return;
    setState(() {
      _savedUser = newUser;
      _savedPass = newPass;
      _api = Api(_savedUrl, username: newUser, password: newPass);
    });
  }

  List<Widget> _pagesFor(Api api) {
    if (_pagesApi == api && _pages != null) return _pages!;
    _pagesApi = api;
    _pages = [
      FormScreen(
        api: api,
        refreshSignal: _refreshTick,
        saveTrigger: _writeTrigger,
        onOpenSettings: () => setState(() => _index = 3),
      ),
      JournalScreen(
        api: api,
        refreshSignal: _refreshTick,
        gridScale: _journalGridScale,
      ),
      MediaScreen(
        api: api,
        refreshSignal: _refreshTick,
        gridScale: _gridScale,
        onOpenSettings: () => setState(() => _index = 3),
      ),
      SettingsScreen(
        api: api,
        onChangeServer: _changeStorage,
        onSaved: () => _refreshTick.value++,
        saveTrigger: _saveTrigger,
        refreshSignal: _refreshTick,
        onCredentialsChanged: _setCredentials,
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
          child: _remoteLogin
              ? ConnectForm(
                  initial: _savedUrl,
                  initialUser: _hintUser ?? _savedUser,
                  initialPass: _savedPass,
                  mode: _authMode,
                  onConnected: _onConnected,
                )
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.book_outlined, size: 56),
                        const SizedBox(height: 16),
                        Text('Diurn',
                            style: Theme.of(context).textTheme.headlineMedium),
                        const SizedBox(height: 8),
                        const Text(
                          'Your journal, local by default. Choose a folder for '
                          'notes. Settings stay on this device and can be '
                          'imported or exported whenever you need them.',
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
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _remoteLogin = true),
                          icon: const Icon(Icons.dns_outlined),
                          label: const Text('Connect to a remote server'),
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
              AnimatedOpacity(
                opacity: i == _index ? 1 : 0,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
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
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 10, color: color)),
          ],
        ),
      ),
    );
  }
}
