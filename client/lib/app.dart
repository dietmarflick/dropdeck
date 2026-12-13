import 'package:flutter/material.dart';

import 'core/controller.dart';
import 'features/library/local_library_screen.dart';
import 'features/player/mini_player.dart';
import 'features/playlists/playlists_screen.dart';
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final pages = [
          LocalLibraryScreen(controller: widget.controller),
          RemoteLibraryScreen(controller: widget.controller),
          PlaylistsScreen(controller: widget.controller),
          SettingsScreen(controller: widget.controller),
        ];

        return Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Expanded(child: pages[_selectedIndex]),
                MiniPlayerBar(controller: widget.controller),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _selectedIndex,
            onDestinationSelected: (i) => setState(() => _selectedIndex = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music), label: 'Library'),
              NavigationDestination(icon: Icon(Icons.cloud_outlined), selectedIcon: Icon(Icons.cloud), label: 'Remote'),
              NavigationDestination(icon: Icon(Icons.queue_music_outlined), selectedIcon: Icon(Icons.queue_music), label: 'Playlists'),
              NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
            ],
          ),
        );
      },
    );
  }
}
