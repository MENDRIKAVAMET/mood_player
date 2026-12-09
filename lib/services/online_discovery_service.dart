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

  /// Morceaux les plus écoutés / aimés des ambiances évoquées par la demande.
  List<Track> _taste(String query, List<Track> library, Map<int, int> plays) {
    final moods = MoodQueryParser.parse(query).weights.keys;
    int score(Track t) => (plays[t.id] ?? 0) + (t.isLiked ? 3 : 0);
    var pool = library.where((t) => moods.any(t.hasMood)).toList();
    if (pool.isEmpty) pool = [...library];
    pool.sort((a, b) => score(b).compareTo(score(a)));
    return pool.take(20).toList();
  }

  Stream<OnlineSuggestion> discover(
      String query, List<Track> library, Map<int, int> plays) async* {
    final clean = query.length > 160 ? query.substring(0, 160) : query;
    final taste = _taste(clean, library, plays)
        .map((t) => '${t.artist} - ${t.title}')
        .join('\n');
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
