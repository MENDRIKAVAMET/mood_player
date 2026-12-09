import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import '../../providers/audio_provider.dart';
import '../../providers/profile_provider.dart';
import '../../providers/track_provider.dart';
import '../../services/online_discovery_service.dart';
import '../../theme/app_theme.dart';
import 'jamendo_screen.dart';

class OnlineDiscoveryScreen extends ConsumerStatefulWidget {
  const OnlineDiscoveryScreen({super.key, this.initialQuery});

  /// Recherche lancée à l'ouverture (depuis le chat).
  final String? initialQuery;
  @override
  ConsumerState<OnlineDiscoveryScreen> createState() => _State();
}

class _State extends ConsumerState<OnlineDiscoveryScreen> {
  final _input = TextEditingController();
  final _player = AudioPlayer();
  final _items = <OnlineSuggestion>[];
  late final OnlineDiscoveryService _service;
  String _query = '';
  StreamSubscription<OnlineSuggestion>? _search;
  String? _playing;
  String _message = 'Décris ton envie : « solitude un soir de pluie »';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _service = OnlineDiscoveryService(ref.read(groqServiceProvider));
    _player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed && mounted) {
        setState(() => _playing = null);
      }
    });
    final query = widget.initialQuery;
    if (query != null) {
      _input.text = query;
      WidgetsBinding.instance.addPostFrameCallback((_) => _run(query));
    }
  }

  @override
  void dispose() {
    _search?.cancel();
    _player.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _run(String query, {bool more = false}) async {
    if (query.trim().isEmpty) return;
    await _search?.cancel();
    if (!more) await _player.stop();
    if (!mounted) return;
    if (!more) _service.reset();
    _query = query.trim();
    setState(() {
      if (!more) {
        _items.clear();
        _playing = null;
      }
      _loading = true;
    });
    void end(String message) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = message;
      });
    }

    _search = _service
        .discover(query.trim(), ref.read(trackProvider).tracks,
            ref.read(profileProvider).favoriteArtists)
        .listen(
          (item) => setState(() => _items.add(item)),
          onError: (_) => end('Recherche interrompue. Vérifie la connexion '
              'et réessaie dans une minute.'),
          onDone: () => end('Rien de trouvé. Reformule, ou réessaie dans une minute.'),
          cancelOnError: true,
        );
  }

  Future<void> _toggle(String url) async {
    if (_playing == url) {
      await _player.stop();
      if (mounted) setState(() => _playing = null);
      return;
    }
    setState(() => _playing = url);
    try {
      (await ref.read(audioHandlerProvider.future)).pause();
      await _player.setUrl(url);
      _player.play();
    } catch (_) {
      if (mounted) setState(() => _playing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.backgroundPrimary,
      appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: const Text('Découvrir en ligne'),
          actions: [
            IconButton(
              tooltip: 'Musique libre à télécharger',
              icon: const Icon(Icons.download_rounded),
              onPressed: () {
                _player.stop();
                setState(() => _playing = null);
                Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const JamendoScreen()));
              },
            ),
          ]),
      body: Container(
        decoration: BoxDecoration(gradient: AppTheme.screenGradient),
        child: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(AppTheme.spacingL),
              child: TextField(
                controller: _input,
                maxLength: 160,
                textInputAction: TextInputAction.search,
                onSubmitted: _run,
                decoration: InputDecoration(
                  hintText: 'Qu’as-tu envie d’écouter ?',
                  counterText: '',
                  suffixIcon: IconButton(
                      icon: const Icon(Icons.search_rounded),
                      onPressed: () => _run(_input.text)),
                ),
              ),
            ),
            if (_loading) const LinearProgressIndicator(),
            Expanded(
              child: _items.isEmpty
                  ? Center(
                      child: Text(_loading ? 'Recherche…' : _message,
                          textAlign: TextAlign.center))
                  : ListView.builder(
                      itemCount: _items.length + 1,
                      itemBuilder: (context, i) {
                        if (i == _items.length) {
                          return Padding(
                            padding: const EdgeInsets.all(AppTheme.spacingL),
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.expand_more_rounded),
                              label: const Text('Voir plus'),
                              onPressed: _loading
                                  ? null
                                  : () => _run(_query, more: true),
                            ),
                          );
                        }
                        final s = _items[i];
                        return ListTile(
                          leading: Image.network(s.artworkUrl,
                              width: 48,
                              height: 48,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.music_note_rounded)),
                          title: Text(s.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${s.artist}\n${s.reason}'),
                          isThreeLine: true,
                          onTap: () => _toggle(s.previewUrl),
                          onLongPress: () {
                            Clipboard.setData(ClipboardData(text: s.storeUrl));
                            ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text('Lien Apple Music copié')));
                          },
                          trailing: Icon(_playing == s.previewUrl
                              ? Icons.stop_circle_rounded
                              : Icons.play_circle_rounded),
                        );
                      },
                    ),
            ),
            const Text('Extraits : iTunes. Appui long : copier le lien.',
                style: TextStyle(color: AppTheme.textTertiary, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}
