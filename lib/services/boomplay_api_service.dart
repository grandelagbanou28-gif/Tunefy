import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:muzo/models/muzo_item.dart';

/// A track from Boomplay (public web endpoints, best-effort).
class BoomplayTrack {
  final String id;
  final String title;
  final String artistName;
  final String? imageUrl;
  final int? durationSeconds;
  final String? streamUrl;
  final String? pageUrl;

  const BoomplayTrack({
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
      for (final k in ['url', 'cover', 'image', 'pic', 'default']) {
        final s = v[k]?.toString();
        if (s != null && s.startsWith('http')) return s;
      }
    }
    return null;
  }

  factory BoomplayTrack.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['songId'] ?? json['musicId'] ?? '').toString();
    final title = (json['name'] ?? json['title'] ?? json['songName'] ?? '').toString();
    final artist = (json['artistName'] ?? json['artist_name'] ?? json['artist'] ?? '').toString().trim();
    final img = _pickImage(json['cover']) ?? _pickImage(json['pic']) ?? _pickImage(json['image']) ?? _pickImage(json['artwork']);
    final stream = (json['streamUrl'] ?? json['playUrl'] ?? json['url'])?.toString();
    final share = json['shareUrl']?.toString() ?? json['link']?.toString();
    return BoomplayTrack(
      id: id,
      title: title,
      artistName: artist,
      imageUrl: img,
      durationSeconds: _dur(json['duration'] ?? json['durationInSeconds']),
      streamUrl: (stream != null && stream.startsWith('http')) ? stream : null,
      pageUrl: (share != null && share.startsWith('http')) ? share : (id.isNotEmpty ? 'https://www.boomplay.com/songs/$id' : null),
    );
  }

  MuzoItem toMuzoItem() {
    final hasStream = streamUrl != null && streamUrl!.startsWith('http');
    return MuzoItem(
      title: title,
      thumbnails: imageUrl != null && imageUrl!.isNotEmpty
          ? [MuzoThumbnail(url: imageUrl!, width: 500, height: 500)]
          : const [],
      resultType: hasStream ? 'user_track' : 'song',
      isExplicit: false,
      videoId: hasStream ? 'bp_$id' : 'bp_seed_$id',
      durationSeconds: durationSeconds,
      artists: artistName.isNotEmpty ? [MuzoArtist(name: artistName, id: null)] : null,
      channelName: artistName.isEmpty ? null : artistName,
      audioUrl: hasStream ? streamUrl : null,
      source: 'boomplay',
      sourceId: id,
      sourceUrl: pageUrl ?? streamUrl,
      fetchedAt: DateTime.now(),
    );
  }
}

/// Minimal Boomplay client. Returns [] on any failure.
class BoomplayApiService {
  static const Duration _timeout = Duration(seconds: 10);
  final http.Client _client = http.Client();

  static const Map<String, String> _headers = {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
    'Referer': 'https://www.boomplay.com/',
  };

  Future<List<BoomplayTrack>> searchTracks(String query, {int limit = 20}) async {
    // Try a couple of known web endpoints; first one that yields results wins.
    final attempts = <Uri>[
      Uri.parse('https://www.boomplay.com/webapi/search/searchMore').replace(queryParameters: {
        'query': query,
        'type': '1', // songs
        'pageNo': '1',
        'pageSize': '$limit',
      }),
      Uri.parse('https://api.boomplaymusic.com/webapi/search/searchMore').replace(queryParameters: {
        'query': query,
        'type': '1',
        'pageNo': '1',
        'pageSize': '$limit',
      }),
    ];

    for (final uri in attempts) {
      try {
        final res = await _client.get(uri, headers: _headers).timeout(_timeout);
        if (res.statusCode != 200) continue;
        final body = jsonDecode(res.body);
        final list = _extractList(body);
        final tracks = list
            .whereType<Map>()
            .map((e) => BoomplayTrack.fromJson(Map<String, dynamic>.from(e)))
            .where((t) => t.title.isNotEmpty)
            .toList();
        if (tracks.isNotEmpty) return tracks;
      } catch (e) {
        debugPrint('BOOMPLAY search fail ${uri.host} :: $e');
      }
    }
    return [];
  }

  List _extractList(dynamic body) {
    if (body is List) return body;
    if (body is! Map) return const [];
    // Common shapes: {data:{list:[]}} | {data:{songList:[]}} | {result:[]}
    final data = body['data'];
    if (data is List) return data;
    if (data is Map) {
      for (final k in ['list', 'songList', 'songs', 'tracks', 'result']) {
        final v = data[k];
        if (v is List) return v;
      }
    }
    for (final k in ['list', 'songs', 'result', 'items']) {
      final v = body[k];
      if (v is List) return v;
    }
    return const [];
  }
}

final boomplayApiServiceProvider = Provider<BoomplayApiService>((ref) {
  return BoomplayApiService();
});
