import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import '../../providers/audio_provider.dart';
import '../../providers/track_provider.dart';
import '../../providers/profile_provider.dart';
import '../../services/jamendo_service.dart';
import '../../services/online_discovery_service.dart';
import '../../theme/app_theme.dart';

class JamendoScreen extends ConsumerStatefulWidget {
  const JamendoScreen({super.key});
  @override
  ConsumerState<JamendoScreen> createState() => _State();
}

class _State extends ConsumerState<JamendoScreen> {
  static const _moods = {
    'Amour': 'love',
    'Triste': 'sad',
    'Calme': 'relax',
    'Énergie': 'energetic',
  };
  final _service = JamendoService();
  final _player = AudioPlayer();
  List<JamendoTrack> _items = [];
  String _message = 'Cherche un titre, un artiste ou un style';
  String? _playing;
  JamendoTrack? _downloading;
  double _progress = 0;
  String _query = '';
  bool _tag = false;
  bool _hasMore = false;
  bool _notice = false;
  bool _loading = false;
  int _request = 0;

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  void _say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _search(String query,
      {bool tag = false, bool more = false}) async {
    if (query.trim().isEmpty) return;
    if (!_service.configured) {
      setState(() => _message = 'JAMENDO_CLIENT_ID manquant dans le build.');
      return;
    }
    _query = query.trim();
    _tag = tag;
    final request = ++_request;
    setState(() => _loading = true);
    var items = <JamendoTrack>[];
    var message = 'Aucun résultat. Jamendo ne contient que des artistes indépendants.';
    try {
      items = await _service.search(_query,
          tag: _tag, offset: more ? _items.length : 0);
    } catch (_) {
      message = 'Recherche impossible. Vérifie la connexion.';
    }
    if (!mounted || request != _request) return;
    setState(() {
      _items = more ? [..._items, ...items] : items;
      _hasMore = items.length == 25;
      if (!more) _notice = !tag && _noArtistMatch(items);
      _message = message;
      _loading = false;
    });
  }

  /// Ambiance : tags de style choisis d'après les morceaux aimés et les
  /// artistes préférés (jamais les plus écoutés).
  Future<void> _moodSearch(String label, String moodTag) async {
    setState(() => _loading = true);
    final tags = await OnlineDiscoveryService(ref.read(groqServiceProvider))
        .styleTags(label, moodTag, ref.read(trackProvider).tracks,
            ref.read(profileProvider).favoriteArtists);
    await _search(tags.join('+'), tag: true);
  }

  /// Vrai si aucun résultat n'est de l'artiste cherché (Jamendo ne contient
  /// pas les artistes connus) : on prévient pour éviter la confusion.
  bool _noArtistMatch(List<JamendoTrack> items) {
    final words = _query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 3);
    return items.isNotEmpty &&
        !items.any((t) =>
            words.any((w) => t.artist.toLowerCase().contains(w)));
  }

  Future<void> _toggle(String url) async {
    final stop = _playing == url;
    setState(() => _playing = stop ? null : url);
    try {
      if (stop) return await _player.stop();
      (await ref.read(audioHandlerProvider.future)).pause();
      await _player.setUrl(url);
      _player.play();
    } catch (_) {
      if (mounted) setState(() => _playing = null);
    }
  }

  Future<void> _download(JamendoTrack t) async {
    final library = ref.read(trackProvider.notifier);
    setState(() {
      _downloading = t;
      _progress = 0;
    });
    var ok = true;
    try {
      await _service.save(t, (p) {
        if (mounted) setState(() => _progress = p);
      });
      await library.scanAndLoadTracks();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _downloading = null);
    _say(ok ? 'Enregistré dans Music/Aura' : 'Téléchargement impossible');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.backgroundPrimary,
      appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: const Text('Musique libre')),
      body: Container(
        decoration: BoxDecoration(gradient: AppTheme.screenGradient),
        child: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(AppTheme.spacingL),
              child: TextField(
                textInputAction: TextInputAction.search,
                onSubmitted: _search,
                decoration: const InputDecoration(
                    hintText: 'Titre, artiste, style…',
                    prefixIcon: Icon(Icons.search_rounded)),
              ),
            ),
            Wrap(spacing: AppTheme.spacingS, children: [
              for (final m in _moods.entries)
                ActionChip(
                    label: Text(m.key),
                    onPressed: () => _moodSearch(m.key, m.value)),
            ]),
            if (_loading) const LinearProgressIndicator(),
            if (_notice && _items.isNotEmpty)
              const Padding(
                padding: EdgeInsets.all(AppTheme.spacingM),
                child: Text(
                  'Jamendo est un catalogue d’artistes indépendants : les '
                  'artistes connus n’y sont pas. Ces titres viennent d’autres '
                  'artistes dont le titre ou les tags correspondent.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textTertiary, fontSize: 12),
                ),
              ),
            Expanded(
              child: _items.isEmpty
                  ? Center(child: Text(_message))
                  : ListView.builder(
                      itemCount: _items.length + (_hasMore ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i == _items.length) {
                          return Padding(
                            padding: const EdgeInsets.all(AppTheme.spacingL),
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.expand_more_rounded),
                              label: const Text('Voir plus'),
                              onPressed: _loading
                                  ? null
                                  : () => _search(_query, tag: _tag, more: true),
                            ),
                          );
                        }
                        final t = _items[i];
                        return ListTile(
                          leading: Image.network(t.image,
                              width: 48,
                              height: 48,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.music_note_rounded)),
                          title: Text(t.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${t.artist}\nCC ${t.license}'),
                          isThreeLine: true,
                          selected: _playing == t.stream,
                          onTap: () => _toggle(t.stream),
                          trailing: _downloading == t
                              ? CircularProgressIndicator(value: _progress)
                              : t.download.isEmpty
                                  ? null
                                  : IconButton(
                                      icon: const Icon(Icons.download_rounded),
                                      onPressed: _downloading == null
                                          ? () => _download(t)
                                          : null),
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}
