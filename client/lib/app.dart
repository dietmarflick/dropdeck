import 'dart:async';

import 'package:flutter/material.dart';

import 'core/controller.dart';
import 'core/update_service.dart';
import 'features/cd/cd_screen.dart';
import 'features/library/library_screen.dart';
import 'features/player/mini_player.dart';
import 'features/playlists/playlists_screen.dart';
import 'features/radio/radio_screen.dart';
import 'features/settings/settings_screen.dart';
import 'widgets/update_available_dialog.dart';
import 'widgets/web_login_dialog.dart';

class DropDeckApp extends StatelessWidget {
  final DropDeckController controller;
  final UpdateService? updateService;

  const DropDeckApp({
    super.key,
    required this.controller,
    this.updateService,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DropDeck',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF6C63FF),
        scaffoldBackgroundColor: const Color(0xFF0E0F14),
        cardTheme: const CardThemeData(
          color: Color(0xFF171923),
          elevation: 0,
        ),
      ),
      home: HomeShell(
        controller: controller,
        updateService: updateService,
      ),
    );
  }
}

class _ShellTab {
  final String key;
  final NavigationDestination destination;

  const _ShellTab({required this.key, required this.destination});
}

class HomeShell extends StatefulWidget {
  final DropDeckController controller;
  final UpdateService? updateService;

  const HomeShell({
    super.key,
    required this.controller,
    this.updateService,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  String _selectedTabKey = 'library';
  final Set<String> _visitedTabs = {'library'};
  Set<String> _lastVisibleTabKeys = const {'library', 'settings'};
  bool _wasConnected = false;
  DateTime? _backgroundedAt;
  late UpdateService _updateService;
  bool _updateCheckStarted = false;
  bool _updateDialogShown = false;
  ReleaseInfo? _pendingUpdate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updateService = widget.updateService ?? UpdateService();
    _wasConnected = widget.controller.connected;
    _lastVisibleTabKeys = _visibleTabKeys(widget.controller);
    widget.controller.addListener(_handleControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_maybeCheckForUpdate());
    });
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updateService != widget.updateService) {
      _updateService = widget.updateService ?? UpdateService();
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      _wasConnected = widget.controller.connected;
      _lastVisibleTabKeys = _visibleTabKeys(widget.controller);
      widget.controller.addListener(_handleControllerChanged);
    }
  }

  Future<void> _maybeCheckForUpdate() async {
    if (_updateCheckStarted || _updateDialogShown) return;
    _updateCheckStarted = true;
    final info = await _updateService.checkForUpdate();
    if (!mounted || info == null || _updateDialogShown) return;
    _pendingUpdate = info;
    _maybeShowPendingUpdate();
  }

  void _maybeShowPendingUpdate() {
    final info = _pendingUpdate;
    if (info == null || _updateDialogShown || !mounted) return;
    final c = widget.controller;
    if (c.isWeb && (c.initializing || !c.hasRemoteConnection)) return;
    _updateDialogShown = true;
    _pendingUpdate = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        showUpdateAvailableDialog(
          context,
          currentVersion: _updateService.currentVersion,
          release: info,
        ),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
        _backgroundedAt ??= DateTime.now();
      case AppLifecycleState.resumed:
        final bgAt = _backgroundedAt;
        _backgroundedAt = null;
        final away = bgAt != null ? DateTime.now().difference(bgAt) : null;
        unawaited(widget.controller.handleAppResumed(awayDuration: away));
      case AppLifecycleState.detached:
        break;
    }
  }

  Set<String> _visibleTabKeys(DropDeckController c) {
    return {
      'library',
      if (c.showCdTab) 'cd',
      if (c.connected) 'radio',
      if (c.connected) 'playlists',
      'settings',
    };
  }

  void _handleControllerChanged() {
    _maybeShowPendingUpdate();

    final isConnected = widget.controller.connected;
    final loggedOutOnWeb = widget.controller.isWeb &&
        _wasConnected &&
        !widget.controller.hasRemoteConnection;
    _wasConnected = isConnected;

    final visible = _visibleTabKeys(widget.controller);
    final tabsChanged = visible.length != _lastVisibleTabKeys.length ||
        !visible.containsAll(_lastVisibleTabKeys);
    if (!loggedOutOnWeb && !tabsChanged) {
      return;
    }

    setState(() {
      if (loggedOutOnWeb) {
        _selectedTabKey = 'library';
        _visitedTabs
          ..clear()
          ..add('library');
      } else {
        final removed = _lastVisibleTabKeys.difference(visible);
        _visitedTabs.removeAll(removed);
        if (!visible.contains(_selectedTabKey)) {
          _selectedTabKey = 'library';
          _visitedTabs.add('library');
        }
      }
      _lastVisibleTabKeys = visible;
    });
  }

  Widget _buildTabPage(String key) {
    switch (key) {
      case 'library':
        return LibraryScreen(controller: widget.controller);
      case 'cd':
        return CdScreen(controller: widget.controller);
      case 'radio':
        return RadioScreen(controller: widget.controller);
      case 'playlists':
        return PlaylistsScreen(controller: widget.controller);
      case 'settings':
        return SettingsScreen(controller: widget.controller);
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (c.isWeb && c.initializing) {
          return const Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Connecting to DropDeck...'),
                ],
              ),
            ),
          );
        }
        final showWebLogin = c.isWeb && !c.hasRemoteConnection;
        final tabs = [
          const _ShellTab(
            key: 'library',
            destination: NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              selectedIcon: Icon(Icons.library_music),
              label: 'Library',
            ),
          ),
          if (c.showCdTab)
            const _ShellTab(
              key: 'cd',
              destination: NavigationDestination(
                icon: Icon(Icons.album_outlined),
                selectedIcon: Icon(Icons.album),
                label: 'CD',
              ),
            ),
          if (c.connected)
            const _ShellTab(
              key: 'radio',
              destination: NavigationDestination(
                icon: Icon(Icons.radio_outlined),
                selectedIcon: Icon(Icons.radio),
                label: 'Radio',
              ),
            ),
          if (c.connected)
            const _ShellTab(
              key: 'playlists',
              destination: NavigationDestination(
                icon: Icon(Icons.queue_music_outlined),
                selectedIcon: Icon(Icons.queue_music),
                label: 'Playlists',
              ),
            ),
          const _ShellTab(
            key: 'settings',
            destination: NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Settings',
            ),
          ),
        ];

        var safeIndex = tabs.indexWhere((t) => t.key == _selectedTabKey);
        if (safeIndex < 0) safeIndex = 0;

        final scaffold = Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: IndexedStack(
                    index: safeIndex,
                    children: [
                      for (final tab in tabs)
                        _visitedTabs.contains(tab.key)
                            ? KeyedSubtree(
                                key: ValueKey('tab:${tab.key}'),
                                child: _buildTabPage(tab.key),
                              )
                            : const SizedBox.shrink(),
                    ],
                  ),
                ),
                MiniPlayerBar(controller: widget.controller),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: safeIndex,
            onDestinationSelected: (i) {
              setState(() {
                _selectedTabKey = tabs[i].key;
                _visitedTabs.add(_selectedTabKey);
              });
            },
            destinations: [for (final tab in tabs) tab.destination],
          ),
        );

        if (!showWebLogin) {
          return scaffold;
        }
        return Stack(
          children: [
            ExcludeFocus(
              child: AbsorbPointer(child: scaffold),
            ),
            const ModalBarrier(
              dismissible: false,
              color: Colors.black54,
            ),
            Center(child: WebLoginDialog(controller: c)),
          ],
        );
      },
    );
  }
}
