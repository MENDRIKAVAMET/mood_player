import 'dart:convert';
import 'package:dio/dio.dart';
import '../models/track.dart';
import 'groq_service.dart';
import 'mood_query_parser.dart';

class OnlineSuggestion {
  final String title, artist, reason, previewUrl, storeUrl, artworkUrl;
  const OnlineSuggestion(this.title, this.artist, this.reason, this.previewUrl,
      this.storeUrl, this.artworkUrl);
}

/// Groq propose, iTunes vérifie : un titre introuvable est ignoré.
class OnlineDiscoveryService {
  OnlineDiscoveryService(this._groq);
  final GroqService _groq;
  /// Déjà proposées depuis le dernier reset (clé normalisée -> « Artiste - Titre »).
  final Map<String, String> proposed = {};
  void reset() => proposed.clear();

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
  ));

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static bool _close(String a, String b) =>
      a.isNotEmpty && b.isNotEmpty && (a.contains(b) || b.contains(a));

  /// Goûts pour une ambiance : morceaux aimés et morceaux de ses artistes
  /// préférés (jamais le nombre d'écoutes).
  static List<String> _taste(
      String query, List<Track> library, List<String> artists) {
    final moods = MoodQueryParser.parse(query).weights.keys;
    final fav = artists.map(_norm).where((a) => a.isNotEmpty).toList();
    bool favArtist(Track t) {
      final n = _norm(t.artist);
      return fav.any((a) => n.contains(a));
    }

    final liked = library.where((t) => t.isLiked || favArtist(t)).toList();
    final inMood = liked.where((t) => moods.any(t.hasMood)).toList();
    final pool = inMood.isNotEmpty ? inMood : liked;
    pool.sort((a, b) => (b.isLiked ? 1 : 0).compareTo(a.isLiked ? 1 : 0));
    return [
      if (artists.isNotEmpty)
        'Artistes préférés : ${artists.take(10).join(', ')}',
      ...pool.take(20).map((t) => '${t.artist} - ${t.title}'),
    ];
  }

  /// Tags de style Jamendo (en anglais) proches des goûts, pour une ambiance.
  Future<List<String>> styleTags(String label, String moodTag,
      List<Track> library, List<String> artists) async {
    final taste = _taste(label, library, artists);
    if (taste.isEmpty) return [moodTag];
    try {
      final raw = await _groq.chatCompletion([
        {
          'role': 'system',
          'content': 'Tu choisis des tags de style pour chercher de la musique '
              'libre sur Jamendo. Réponds en JSON : {"tags":["",""]}. 2 ou 3 '
              'tags anglais d\'un seul mot (genre ou instrument : pop, '
              'acoustic, piano, rnb, rock, electronic, chillout...) proches '
              'des goûts donnés.'
        },
        {
          'role': 'user',
          'content': 'Ambiance : $moodTag\nGoûts :\n${taste.join('\n')}'
        },
      ], maxTokens: 1000);
      final tags = [
        for (final t in (jsonDecode(raw) as Map)['tags'] as List)
          t.toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '')
      ].where((t) => t.isNotEmpty).take(3);
      return [moodTag, ...tags];
    } catch (_) {
      return [moodTag];
    }
  }

  Stream<OnlineSuggestion> discover(
      String query, List<Track> library, List<String> artists) async* {
    final clean = query.length > 160 ? query.substring(0, 160) : query;
    final lines = _taste(clean, library, artists);
    final taste = lines.isEmpty ? '(inconnus)' : lines.join('\n');
    final raw = await _groq.chatCompletion([
      {
        'role': 'system',
        'content': 'Tu recommandes de la musique. Réponds en JSON : '
            '{"songs":[{"title":"","artist":"","reason":""}]}. Donne 15 chansons '
            'réelles qui collent à la demande (ambiance, moment, situation). '
            'Inspire-toi des langues et styles des goûts sans les reproposer. '
            'reason : en français, 12 mots maximum.${proposed.isEmpty ? '' : ' N\'en repropose AUCUNE de cette liste :\n${proposed.values.join('\n')}'}'
      },
      {'role': 'user', 'content': 'Demande : $clean\nGoûts :\n$taste'},
    ], maxTokens: 2000);

    final songs = (jsonDecode(raw) as Map)['songs'] as List? ?? const [];
    final owned =
        library.map((t) => _norm('${t.artist} ${t.title}')).toList();

    for (final s in songs.whereType<Map>()) {
      final title = _norm('${s['title'] ?? ''}');
      final artist = _norm('${s['artist'] ?? ''}');
      if (title.isEmpty || artist.isEmpty || proposed.containsKey('$artist|$title')) {
        continue;
      }
      proposed['$artist|$title'] = '${s['artist']} - ${s['title']}';
      if (owned.any((o) => o.contains(title) && o.contains(artist))) continue;

      final Response<String> res;
      try {
        res = await _dio.get<String>(
        'https://itunes.apple.com/search',
        queryParameters: {
          'term': '$artist $title',
          'media': 'music',
          'entity': 'song',
          'limit': 5,
        },
        options: Options(responseType: ResponseType.plain),
      );
      } on DioException {
        return; // iTunes limite le débit : on garde ce qu'on a déjà.
      }
      final results = (jsonDecode(res.data!) as Map)['results'] as List;
      for (final r in results.whereType<Map>()) {
        if (r['previewUrl'] == null ||
            !_close(_norm('${r['trackName']}'), title) ||
            !_close(_norm('${r['artistName']}'), artist)) {
          continue;
        }
        yield OnlineSuggestion(
          '${r['trackName']}',
          '${r['artistName']}',
          '${s['reason'] ?? ''}',
          '${r['previewUrl']}',
          '${r['trackViewUrl'] ?? ''}',
          '${r['artworkUrl100'] ?? ''}',
        );
        break;
      }
    }
  }
}
