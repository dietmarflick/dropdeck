import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/controller.dart';
import '../../core/models.dart';
import '../../widgets/cover_art.dart';

class RadioScreen extends StatefulWidget {
  final DropDeckController controller;

  const RadioScreen({super.key, required this.controller});

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  List<RadioStation> _stations = const [];
  bool _loading = false;
  String? _error;
  String? _playingUuid;
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    _wasConnected = widget.controller.connected;
    widget.controller.addListener(_onControllerChanged);
    if (_wasConnected) {
      _search();
    }
  }

  @override
  void didUpdateWidget(covariant RadioScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _onControllerChanged();
  }

  void _onControllerChanged() {
    final nowConnected = widget.controller.connected;
    if (nowConnected && !_wasConnected && _stations.isEmpty) {
      _search();
    }
    _wasConnected = nowConnected;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (!widget.controller.connected) return;
    final scope = widget.controller.radioSearchScope;
    final cc = widget.controller.effectiveRadioCountryCode;
    if (scope == 'country' && cc.isEmpty) {
      setState(() {
        _stations = const [];
        _loading = false;
        _error = 'Select your country or switch to International to browse stations.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.controller.searchRadioStations(
        query: _searchCtrl.text.trim(),
        scope: scope,
        countryCode: cc,
      );
      if (!mounted) return;
      setState(() => _stations = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Radio search failed: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onQueryChanged(String _) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _search);
  }

  Future<void> _setScope(String nextScope) async {
    await widget.controller.setRadioSearchScope(nextScope);
    await _search();
  }

  Future<void> _pickCountry() async {
    List<RadioCountry> countries;
    try {
      countries = await widget.controller.listRadioCountries();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to load countries: $e')),
      );
      return;
    }
    if (!mounted) return;

    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _CountryPickerSheet(
        countries: countries,
        selectedCode: widget.controller.effectiveRadioCountryCode,
      ),
    );
    if (selected == null) return;
    await widget.controller.setRadioCountryCode(selected);
    if (widget.controller.radioSearchScope != 'country') {
      await widget.controller.setRadioSearchScope('country');
    }
    await _search();
  }

  Future<void> _playStation(RadioStation st) async {
    setState(() => _playingUuid = st.stationUuid);
    try {
      await widget.controller.playRadioStation(st);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to play "${st.name}": $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _playingUuid = null);
    }
  }

  Future<void> _toggleFavorite(RadioStation st) async {
    try {
      await widget.controller.toggleRadioFavorite(st);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update favourite: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (!c.hasRemoteConnection && _stations.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('Connect to a DropDeck server in Settings to search and play internet radio.'),
            ),
          );
        }

        final scope = c.radioSearchScope;
        final countryCode = c.effectiveRadioCountryCode;
        final countryLabel = countryCode.isNotEmpty ? 'My Country ($countryCode)' : 'My Country';
        final currentTrack = c.playerState.currentTrack;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: SearchBar(
                controller: _searchCtrl,
                hintText: 'Search radio stations or genres...',
                leading: const Icon(Icons.search),
                trailing: [
                  if (_searchCtrl.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        _search();
                      },
                    ),
                ],
                onChanged: _onQueryChanged,
                onSubmitted: (_) => _search(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<String>(
                      segments: [
                        ButtonSegment<String>(
                          value: 'country',
                          label: Text(countryLabel, overflow: TextOverflow.ellipsis),
                          icon: const Icon(Icons.flag_outlined, size: 18),
                        ),
                        const ButtonSegment<String>(
                          value: 'international',
                          label: Text('International', overflow: TextOverflow.ellipsis),
                          icon: Icon(Icons.public, size: 18),
                        ),
                      ],
                      selected: {scope},
                      onSelectionChanged: (selection) {
                        if (selection.isNotEmpty) {
                          _setScope(selection.first);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  ActionChip(
                    avatar: const Icon(Icons.edit_location_alt_outlined, size: 18),
                    label: Text(countryCode.isNotEmpty ? countryCode : 'Country'),
                    tooltip: 'Choose country',
                    onPressed: _pickCountry,
                  ),
                ],
              ),
            ),
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _search,
                child: _buildBody(context, c, currentTrack),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBody(BuildContext context, DropDeckController c, Track? currentTrack) {
    if (_error != null && _stations.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _search,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (!_loading && _stations.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: Text('No matching radio stations found. Try another keyword or International.'),
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: _stations.length,
      itemBuilder: (context, index) {
        final st = _stations[index];
        final isFav = c.isRadioStationFavorite(st.stationUuid);
        final isCurrent = !c.isLocalActive &&
            currentTrack != null &&
            currentTrack.sha256 == 'radio:${st.stationUuid}';
        final isStarting = _playingUuid == st.stationUuid;

        return ListTile(
          leading: CoverArtWidget.remote(
            api: c.api,
            sha256: st.favicon.isNotEmpty ? 'radio:${st.stationUuid}' : '',
            size: 48,
            borderRadius: 8,
            fallbackIcon: Icons.radio,
          ),
          title: Text(
            st.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isCurrent
                ? TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  )
                : null,
          ),
          subtitle: Text(
            st.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isStarting)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (isCurrent)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.equalizer,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              IconButton(
                tooltip: isFav ? 'Remove from favourite radio' : 'Add to favourite radio',
                icon: Icon(
                  isFav ? Icons.favorite : Icons.favorite_border,
                  color: isFav ? Colors.pinkAccent : Colors.white70,
                ),
                onPressed: () => _toggleFavorite(st),
              ),
            ],
          ),
          onTap: isStarting ? null : () => _playStation(st),
        );
      },
    );
  }
}

class _CountryPickerSheet extends StatefulWidget {
  final List<RadioCountry> countries;
  final String selectedCode;

  const _CountryPickerSheet({
    required this.countries,
    required this.selectedCode,
  });

  @override
  State<_CountryPickerSheet> createState() => _CountryPickerSheetState();
}

class _CountryPickerSheetState extends State<_CountryPickerSheet> {
  final TextEditingController _filterCtrl = TextEditingController();

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _filterCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.countries
        : widget.countries
            .where((c) => c.name.toLowerCase().contains(q) || c.code.toLowerCase().contains(q))
            .toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      builder: (ctx, scrollCtrl) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  Text('Select Country', style: Theme.of(ctx).textTheme.titleMedium),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, ''),
                    child: const Text('Auto'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _filterCtrl,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Filter countries...',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: scrollCtrl,
                itemCount: filtered.length,
                itemBuilder: (_, idx) {
                  final country = filtered[idx];
                  final selected = country.code == widget.selectedCode;
                  return ListTile(
                    leading: Text(
                      country.code,
                      style: Theme.of(ctx).textTheme.labelLarge,
                    ),
                    title: Text(country.name),
                    trailing: selected
                        ? Icon(Icons.check, color: Theme.of(ctx).colorScheme.primary)
                        : Text('${country.stationCount}', style: Theme.of(ctx).textTheme.bodySmall),
                    onTap: () => Navigator.pop(ctx, country.code),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
