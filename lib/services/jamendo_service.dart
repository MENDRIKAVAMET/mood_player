import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

class JamendoTrack {
  JamendoTrack(Map j)
      : title = '${j['name']}',
        artist = '${j['artist_name']}',
        image = '${j['image'] ?? ''}',
        stream = '${j['audio'] ?? ''}',
        download = j['audiodownload_allowed'] == true
            ? '${j['audiodownload'] ?? ''}'
            : '',
        license = RegExp(r'licenses/([a-z-]+)/')
                .firstMatch('${j['license_ccurl']}')
                ?.group(1) ??
            '';
  final String title, artist, image, stream, download, license;
}

class JamendoService {
  static const _clientId =
      String.fromEnvironment('JAMENDO_CLIENT_ID', defaultValue: '329f97d9');
  static const _files = MethodChannel('com.example.mood_player/files');
  final _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60)));

  bool get configured => _clientId.isNotEmpty;

  /// [tag] : recherche par ambiance (tags Jamendo en anglais).
  Future<List<JamendoTrack>> search(String query, {bool tag = false, int offset = 0}) async {
    final res = await _dio.get('https://api.jamendo.com/v3.0/tracks/',
        queryParameters: {
          'client_id': _clientId,
          'format': 'json',
          'limit': 25,
          'offset': offset,
          'include': 'licenses',
          tag ? 'fuzzytags' : 'search': query,
          if (tag) 'order': 'popularity_total',
        });
    if (res.data['headers']['status'] != 'success') {
      throw Exception(res.data['headers']['error_message']);
    }
    return [for (final j in res.data['results'] as List) JamendoTrack(j as Map)];
  }

  /// Enregistre dans Music/Aura puis demande à Android d'indexer le fichier.
  Future<void> save(JamendoTrack t, void Function(double) onProgress) async {
    var name = '${t.artist} - ${t.title}'.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ');
    if (name.length > 60) name = name.substring(0, 60);
    final path = '/storage/emulated/0/Music/Aura/${name.trim()}.mp3';
    if (await File(path).exists()) return;

    // Téléchargé d'abord en cache : jamais de fichier à moitié dans Music.
    final tmp = File('${(await getTemporaryDirectory()).path}/jamendo.part');
    await _dio.download(t.download, tmp.path, onReceiveProgress: (got, total) {
      if (total > 0) onProgress(got / total);
    });
    Future<void> copy() async {
      await File(path).parent.create(recursive: true);
      await tmp.copy(path);
    }

    try {
      await copy();
    } on FileSystemException {
      // Android 10 et moins : permission d'écriture nécessaire.
      if (!await Permission.storage.request().isGranted) rethrow;
      await copy();
    }
    await tmp.delete();
    await _files.invokeMethod('scanFile', {'path': path});
  }
}
