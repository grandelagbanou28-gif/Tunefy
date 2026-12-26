import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:muzo/models/muzo_item.dart';

/// A track from Audiomack (public web API, no key).
class AudiomackTrack {
  final String id;
  final String title;
  final String artistName;
  final String? imageUrl;
  final int? durationSeconds;
  final String? streamUrl;
  final String? pageUrl;

  const AudiomackTrack({
    required this.id,
    required this.title,
    required this.artistName,
    this.imageUrl,
    this.durationSeconds,
    this.streamUrl,
    this.pageUrl,
  });

  static int? _dur(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) {
      final s = v.trim();
      if (s.contains(':')) {
        final p = s.split(':').map((e) => int.tryParse(e) ?? 0).toList();
        if (p.length == 2) return p[0] * 60 + p[1];
        if (p.length == 3) return p[0] * 3600 + p[1] * 60 + p[2];
      }
      return int.tryParse(s);
    }
    return null;
  }

  static String? _pickImage(dynamic v) {
    if (v is String && v.startsWith('http')) return v;
    if (v is Map) {
      for (final k in ['large', 'medium', 'small', 'original', 'default']) {
        final s = v[k]?.toString();
        if (s != null && s.startsWith('http')) return s;
      }
    }
    return null;
  }

  factory AudiomackTrack.fromJson(Map<String, dynamic> json) {
    final artist = (json['artist']?.toString() ??
            (json['uploader'] is Map ? json['uploader']['name']?.toString() : null) ??
            json['artist_name']?.toString() ??
            '')
        .trim();
    final id = (json['id'] ?? json['music_id'] ?? json['url_slug'] ?? '').toString();
    final slug = (json['url_slug'] ?? '').toString();
    final uploaderSlug = (json['uploader_url_slug'] ??
            (json['uploader'] is Map ? json['uploader']['url_slug'] : null) ??
            '')
        .toString();
    final page = (json['url']?.toString().startsWith('http') == true)
        ? json['url'].toString()
        : (uploaderSlug.isNotEmpty && slug.isNotEmpty
            ? 'https://audiomack.com/$uploaderSlug/song/$slug'
            : null);
    return AudiomackTrack(
      id: id,
      title: (json['title'] ?? json['name'] ?? '').toString(),
      artistName: artist,
      imageUrl: _pickImage(json['image']) ?? _pickImage(json['artwork']) ?? _pickImage(json['image_base']),
      durationSeconds: _dur(json['duration']),
      streamUrl: json['streaming_url']?.toString(),
      pageUrl: page,
    );
  }

  MuzoItem toMuzoItem() {
    final hasStream = streamUrl != null && streamUrl!.startsWith('http');
    return MuzoItem(
      title: title,
      thumbnails: imageUrl != null && imageUrl!.isNotEmpty
          ? [MuzoThumbnail(url: imageUrl!, width: 500, height: 500)]
          : const [],
      // If we have a direct stream use user_track (plays immediately); otherwise
      // emit a resolvable seed so the normal title/artist cascade finds audio.
      resultType: hasStream ? 'user_track' : 'song',
      isExplicit: false,
      videoId: hasStream ? 'am_$id' : 'am_seed_$id',
      durationSeconds: durationSeconds,
      artists: artistName.isNotEmpty ? [MuzoArtist(name: artistName, id: null)] : null,
      channelName: artistName.isEmpty ? null : artistName,
      audioUrl: hasStream ? streamUrl : null,
      source: 'audiomack',
      sourceId: id,
      sourceUrl: pageUrl ?? streamUrl,
      fetchedAt: DateTime.now(),
    );
  }
}

/// Minimal Audiomack client. Returns [] on any failure.
class AudiomackApiService {
  static const String _base = 'https://api.audiomack.com/v1';
  static const Duration _timeout = Duration(seconds: 10);
  final http.Client _client = http.Client();

  Future<List<AudiomackTrack>> searchTracks(String query, {int limit = 20}) async {
    // Audiomack's public API requires a consumer key; try known endpoint shapes.
    // If all fail (401/1003/blocked), return [] so other sources still work.
    final attempts = <Uri>[
      Uri.parse('$_base/search').replace(queryParameters: {
        'q': query,
        'show': 'songs',
        'sort': 'popular',
        'limit': '$limit',
        'page': '1',
      }),
      Uri.parse('$_base/search/music').replace(queryParameters: {
        'q': query,
        'limit': '$limit',
        'page': '1',
      }),
      Uri.parse('$_base/search').replace(queryParameters: {
        'q': query,
        'show': 'music',
        'type': 'songs',
        'limit': '$limit',
      }),
    ];
    const headers = {
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13; SM-G970U) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
      'Accept': 'application/json',
      'Origin': 'https://audiomack.com',
      'Referer': 'https://audiomack.com/',
    };
    for (final uri in attempts) {
      try {
        final res = await _client.get(uri, headers: headers).timeout(_timeout);
        if (res.statusCode != 200) continue;
        final body = jsonDecode(res.body);
        // Reject explicit API error payloads (e.g. errorcode 1003 invalid consumer key)
        if (body is Map && (body['errorcode'] != null || body['error'] != null)) {
          debugPrint('AUDIOMACK api error ${uri.path} :: ${body['errorcode'] ?? body['error']}');
          continue;
        }
        final results = (body is Map ? body['results'] : null);
        List list = const [];
        if (results is List) {
          list = results;
        } else if (results is Map) {
          final songs = results['songs'] ?? results['tracks'] ?? results['music'];
          if (songs is List) list = songs;
          // sometimes nested as {results: {most_relevant: [...]}}
          if (list.isEmpty) {
            for (final v in results.values) {
              if (v is List && v.isNotEmpty) {
                list = v;
                break;
              }
            }
          }
        } else if (body is Map && body['data'] is List) {
          list = body['data'] as List;
        }
        final tracks = list
            .whereType<Map>()
            .map((e) => AudiomackTrack.fromJson(Map<String, dynamic>.from(e)))
            .where((t) => t.title.isNotEmpty)
            .toList();
        if (tracks.isNotEmpty) return tracks;
      } catch (e) {
        debugPrint('AUDIOMACK search fail ${uri.path} :: $e');
      }
    }
    return [];
  }

  Future<List<AudiomackTrack>> trending({int limit = 20}) async {
    try {
      final uri = Uri.parse('$_base/music/chart').replace(queryParameters: {
        'type': 'songs',
        'period': 'daily',
        'limit': '$limit',
      });
      final res = await _client
          .get(uri, headers: const {
            'User-Agent': 'Tunefy/3.9.0 (Android)',
            'Accept': 'application/json',
          })
          .timeout(_timeout);
      if (res.statusCode != 200) return [];
      final body = jsonDecode(res.body);
      final list = (body is Map ? (body['results'] ?? body['data']) : body);
      if (list is! List) return [];
      return list
          .whereType<Map>()
          .map((e) => AudiomackTrack.fromJson(Map<String, dynamic>.from(e)))
          .where((t) => t.title.isNotEmpty)
          .toList();
    } catch (e) {
      debugPrint('AUDIOMACK trending fail :: $e');
      return [];
    }
  }
}

final audiomackApiServiceProvider = Provider<AudiomackApiService>((ref) {
  return AudiomackApiService();
});
