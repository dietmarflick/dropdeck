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

class HomeShell extends StatefulWidget {
  final DropDeckController controller;

  const HomeShell({super.key, required this.controller});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;
  bool _wasShowingCd = false;

  @override
  void initState() {
    super.initState();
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
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  void _handleControllerChanged() {
    final nowShowingCd = widget.controller.showCdTab;
    if (nowShowingCd == _wasShowingCd) return;

    setState(() {
      if (nowShowingCd && !_wasShowingCd) {
        if (_selectedIndex >= 2) {
          _selectedIndex += 1;
        }
      } else if (!nowShowingCd && _wasShowingCd) {
        if (_selectedIndex == 2) {
          _selectedIndex = 1;
        } else if (_selectedIndex > 2) {
          _selectedIndex -= 1;
        }
      }
      _wasShowingCd = nowShowingCd;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final showCd = widget.controller.showCdTab;
        final pages = [
          LocalLibraryScreen(controller: widget.controller),
          RemoteLibraryScreen(controller: widget.controller),
          if (showCd) CdScreen(controller: widget.controller),
          RadioScreen(controller: widget.controller),
          PlaylistsScreen(controller: widget.controller),
          SettingsScreen(controller: widget.controller),
        ];
        final destinations = [
          const NavigationDestination(icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Library'),
          const NavigationDestination(icon: Icon(Icons.cloud_outlined), selectedIcon: Icon(Icons.cloud), label: 'Remote'),
          if (showCd)
            const NavigationDestination(icon: Icon(Icons.album_outlined), selectedIcon: Icon(Icons.album), label: 'CD'),
          const NavigationDestination(icon: Icon(Icons.radio_outlined), selectedIcon: Icon(Icons.radio), label: 'Radio'),
          const NavigationDestination(icon: Icon(Icons.queue_music_outlined), selectedIcon: Icon(Icons.queue_music), label: 'Playlists'),
          const NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ];
        final safeIndex = _selectedIndex.clamp(0, pages.length - 1);

        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Expanded(child: pages[safeIndex]),
                MiniPlayerBar(controller: widget.controller),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: safeIndex,
            onDestinationSelected: (i) => setState(() => _selectedIndex = i),
            destinations: destinations,
          ),
        );
      },
    );
  }
}
