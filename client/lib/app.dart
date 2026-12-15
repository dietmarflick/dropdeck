import 'dart:async';

import 'package:flutter/material.dart';

import 'core/controller.dart';
import 'features/cd/cd_screen.dart';
import 'features/library/local_library_screen.dart';
import 'features/player/mini_player.dart';
import 'features/playlists/playlists_screen.dart';
import 'features/radio/radio_screen.dart';
import 'features/remote/remote_library_screen.dart';
import 'features/settings/settings_screen.dart';

class DropDeckApp extends StatelessWidget {
  final DropDeckController controller;

  const DropDeckApp({super.key, required this.controller});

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
      home: HomeShell(controller: controller),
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

  const HomeShell({super.key, required this.controller});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  String _selectedTabKey = 'library';
  final Set<String> _visitedTabs = {'library'};
  bool _wasShowingCd = false;
  DateTime? _backgroundedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wasShowingCd = widget.controller.showCdTab;
    widget.controller.addListener(_handleControllerChanged);
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      _wasShowingCd = widget.controller.showCdTab;
      widget.controller.addListener(_handleControllerChanged);
    }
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

  void _handleControllerChanged() {
    final nowShowingCd = widget.controller.showCdTab;
    if (nowShowingCd == _wasShowingCd) return;

    setState(() {
      if (!nowShowingCd && _wasShowingCd) {
        _visitedTabs.remove('cd');
        if (_selectedTabKey == 'cd') {
          _selectedTabKey = 'remote';
          _visitedTabs.add('remote');
        }
      }
      _wasShowingCd = nowShowingCd;
    });
  }

  Widget _buildTabPage(String key) {
    switch (key) {
      case 'library':
        return LocalLibraryScreen(controller: widget.controller);
      case 'remote':
        return RemoteLibraryScreen(controller: widget.controller);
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
        final showCd = widget.controller.showCdTab;
        final tabs = [
          const _ShellTab(
            key: 'library',
            destination: NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              selectedIcon: Icon(Icons.library_music),
              label: 'Library',
            ),
          ),
          const _ShellTab(
            key: 'remote',
            destination: NavigationDestination(
              icon: Icon(Icons.cloud_outlined),
              selectedIcon: Icon(Icons.cloud),
              label: 'Remote',
            ),
          ),
          if (showCd)
            const _ShellTab(
              key: 'cd',
              destination: NavigationDestination(
                icon: Icon(Icons.album_outlined),
                selectedIcon: Icon(Icons.album),
                label: 'CD',
              ),
            ),
          const _ShellTab(
            key: 'radio',
            destination: NavigationDestination(
              icon: Icon(Icons.radio_outlined),
              selectedIcon: Icon(Icons.radio),
              label: 'Radio',
            ),
          ),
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

        return Scaffold(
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
      },
    );
  }
}
