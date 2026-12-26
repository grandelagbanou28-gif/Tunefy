import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Résolveur InnerTube 100 % ON-DEVICE, calqué sur l'extraction de yt-dlp
/// (https://github.com/yt-dlp/yt-dlp) — le client par défaut de yt-dlp est
/// `visionos` (`_DEFAULT_JSLESS_CLIENTS = ('visionos',)`), parce que c'est le
/// seul client sans PO token qui renvoie des formats avec `url` DIRECTE
/// (ni `signatureCipher`, ni réponse SABR-only comme IOS/ANDROID en 2026).
///
/// Chaîne exacte (validée le 2026-12 sur 4/4 vidéos, Range 206 + octets audio) :
///   1. GET  `https://www.youtube.com/watch?v=<id>`  -> `visitorData` + API key
///   2. POST /youtubei/v1/player (client VISIONOS, header X-Goog-Visitor-Id)
///   3. choisir le meilleur format `audio/*` muni d'une `url` directe
///
/// Sans `visitorData`, YouTube répond `LOGIN_REQUIRED — Sign in to confirm
/// you're not a bot` : c'est le jeton de session que yt-dlp récupère sur la
/// page. Il est mis en cache (30 min) puis régénéré une fois si le player
/// refuse.
///
/// Tout part de l'IP du téléphone (résidentielle) : pas de relay PC, pas de
/// relay cloud (IP datacenter bot-checkée), pas de googlevideo 403 liée à une
/// autre IP.
class YtInnertubeResolver {
  YtInnertubeResolver._();

  static const String _pageUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';
  static const String _clientUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
  // Clé web YouTube lue sur la page quand elle est disponible (fallback).
  static const String _apiKeyFallback =
      'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';
  static const Duration _sessionTtl = Duration(minutes: 30);

  static String? _visitorData;
  static String? _apiKey;
  static String _gl = 'US';
  static String _hl = 'en';
  static DateTime? _visitorAt;
  static DateTime? _sessionBackoffUntil;

  static final RegExp _videoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// Résout l'URL audio directe de [videoId] depuis l'appareil.
  ///
  /// Retourne null quand YouTube refuse (bot-check persistant), quand la
  /// vidéo est morte/fermée, ou sur le web (CORS) — l'appelant enchaîne alors
  /// avec ses autres résolveurs.
  static Future<String?> resolve(
    String videoId, {
    bool preferLowBitrate = false,
  }) async {
    if (kIsWeb) return null;
    if (!_videoIdRe.hasMatch(videoId)) return null;

    try {
      // Passage 1 : session en cache. Passage 2 uniquement si YouTube a
      // répondu LOGIN_REQUIRED (session périmée) — on régénère le
      // visitorData sur la page puis on relance une fois.
      for (var attempt = 0; attempt < 2; attempt++) {
        final sessionOk = await _ensureSession(force: attempt > 0);
        if (!sessionOk) return null;
        final result = await _playerCall(videoId,
            preferLowBitrate: preferLowBitrate);
        if (result.url != null) {
          debugPrint('YtInnertube: $videoId -> ${result.url!}'
              ' (itag=${result.itag}, attempt=$attempt)');
          return result.url;
        }
        if (result.status != 'LOGIN_REQUIRED') return null;
        debugPrint(
            'YtInnertube: LOGIN_REQUIRED for $videoId — refreshing visitorData');
      }
    } catch (e) {
      debugPrint('YtInnertube: resolve($videoId) failed: $e');
    }
    return null;
  }

  /// Recherche YouTube on-device : renvoie les `(videoId, title)` des
  /// premiers `videoRenderer` de la page de résultats. Sert de secours à
  /// l'extended worker (Vercel) dans `_findYoutubeIdForTitle`, pour que la
  /// chasse par titre ne dépende d'aucun service cloud.
  static Future<List<MapEntry<String, String>>> search(
    String query, {
    int limit = 8,
  }) async {
    if (kIsWeb) return const [];
    final q = query.trim();
    if (q.isEmpty) return const [];
    // Deux passages : YouTube sert parfois une page de consentement ou un
    // rate-limit (429/redirect) sur une requête isolée — une recherche
    // ratée ne doit pas faire tomber la piste entière sur les sources
    // fuzzy (qui peuvent retourner un AUTRE morceau).
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await http
            .get(
              Uri.parse(
                  'https://www.youtube.com/results?search_query=${Uri.encodeComponent(q)}'),
              headers: {
                'User-Agent': _pageUa,
                'Accept-Language': 'fr-FR,fr;q=0.9,en;q=0.8',
              },
            )
            .timeout(const Duration(seconds: 12));
        if (resp.statusCode == 200) {
          final parsed = _parseSearchResults(resp.body, limit);
          if (parsed.isNotEmpty) return parsed;
        } else {
          debugPrint(
              'YtInnertube: search HTTP ${resp.statusCode} (attempt $attempt)');
        }
      } catch (e) {
        debugPrint('YtInnertube: search("$q") failed: $e');
      }
      // Pause courte entre les deux passages (sans timer long : le caller
      // est déjà timeouté par sa propre budget).
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return const [];
  }

  /// Extrait `videoRenderer` -> (videoId, titre) d'une page de résultats.
  static List<MapEntry<String, String>> _parseSearchResults(
      String html, int limit) {
    final re = RegExp(
        r'"videoRenderer":\{"videoId":"([A-Za-z0-9_-]{11})"[\s\S]*?"title":\{"runs":\[\{"text":"((?:[^"\\]|\\.)*)"');
    final out = <MapEntry<String, String>>[];
    for (final m in re.allMatches(html)) {
      if (out.length >= limit) break;
      out.add(MapEntry(m.group(1)!, _unescapeJson(m.group(2)!)));
    }
    return out;
  }

  static String _unescapeJson(String s) => s
      .replaceAllMapped(
          RegExp(r'\\u([0-9a-fA-F]{4})'),
          (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
      .replaceAll(r'\"', '"')
      .replaceAll(r'\\', r'\');

  // ── Session (visitorData) ────────────────────────────────────────────────

  static Future<bool> _ensureSession({bool force = false}) async {
    if (!force &&
        _visitorData != null &&
        _visitorAt != null &&
        DateTime.now().difference(_visitorAt!) < _sessionTtl) {
      return true;
    }
    // Après un rafraîchissement qui a échoué, on laisse un répit : relancer
    // la page à chaque piste ne ferait que ressembler à du scraping.
    final backoff = _sessionBackoffUntil;
    if (!force && backoff != null && DateTime.now().isBefore(backoff)) {
      return _visitorData != null;
    }
    try {
      // La page de n'importe quelle vidéo porte le visitorData ; une vidéo
      // « sûre » sert de point d'entrée stable pour ouvrir la session.
      final resp = await http
          .get(
            Uri.parse('https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
            headers: {'User-Agent': _pageUa},
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) throw Exception('page HTTP ${resp.statusCode}');
      final visitor = RegExp(r'"visitorData":"([^"]+)"').firstMatch(resp.body);
      final apiKey = RegExp(r'"INNERTUBE_API_KEY":"([^"]+)"').firstMatch(resp.body);
      if (visitor == null) throw Exception('visitorData absent de la page');
      _visitorData = visitor.group(1);
      _apiKey = apiKey?.group(1) ?? _apiKeyFallback;
      // Région/lue de la page : forcer gl=US ferait déclarer jouable une
      // vidéo fermée au pays du téléphone (et inversement), puisqu'on joue
      // depuis l'IP locale. yt-dlp lit aussi le ytcfg de la page.
      _gl = RegExp(r'"GL":"([A-Z]{2})"').firstMatch(resp.body)?.group(1) ?? 'US';
      _hl = RegExp(r'"HL":"([a-zA-Z-]+)"').firstMatch(resp.body)?.group(1) ?? 'en';
      _visitorAt = DateTime.now();
      _sessionBackoffUntil = null;
      debugPrint('YtInnertube: session ouverte (visitorData ${_visitorData!.length} chars, gl=$_gl)');
      return true;
    } catch (e) {
      debugPrint('YtInnertube: ouverture de session échouée: $e');
      _sessionBackoffUntil = DateTime.now().add(const Duration(seconds: 60));
      // Une session précédente reste utilisable tant que son TTL n'est pas
      // expiré : on ne la jette pas pour un raté ponctuel.
      return _visitorData != null && _visitorAt != null &&
          DateTime.now().difference(_visitorAt!) < _sessionTtl;
    }
  }

  // ── Appel player ─────────────────────────────────────────────────────────

  static Future<_PlayerResult> _playerCall(
    String videoId, {
    bool preferLowBitrate = false,
  }) async {
    final visitor = _visitorData!;
    final apiKey = _apiKey ?? _apiKeyFallback;
    final uri = Uri.parse('https://www.youtube.com/youtubei/v1/player?key=$apiKey');
    final body = jsonEncode({
      'context': {
        'client': {
          'clientName': 'VISIONOS',
          'clientVersion': '1.02',
          'deviceMake': 'Apple',
          'deviceModel': 'RealityDevice17,1',
          'userAgent': _clientUa,
          'osName': 'visionOS',
          'osVersion': '26.5.23O471',
          'hl': _hl,
          'gl': _gl,
          'visitorData': visitor,
        },
      },
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
    });
    final resp = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _clientUa,
            'X-Goog-Visitor-Id': visitor,
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/watch?v=$videoId',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) {
      return _PlayerResult.fail('HTTP ${resp.statusCode}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final status =
        (data['playabilityStatus'] as Map<String, dynamic>?)?['status'] as String?;
    if (status != 'OK') {
      final reason =
          (data['playabilityStatus'] as Map<String, dynamic>?)?['reason'] as String?;
      debugPrint('YtInnertube: $videoId status=$status reason=$reason');
      return _PlayerResult.fail(status ?? 'UNKNOWN');
    }
    final streaming = data['streamingData'] as Map<String, dynamic>?;
    if (streaming == null) return _PlayerResult.fail('NO_STREAMING');

    // Tous les formats audio munis d'une url directe (les formats SABR sans
    // url et les signatureCipher sont ignorés : impossible à déchiffrer ici,
    // et VISIONOS n'en renvoie pas de toute façon).
    final candidates = <Map<String, dynamic>>[];
    for (final key in ['adaptiveFormats', 'formats']) {
      final list = streaming[key] as List?;
      if (list == null) continue;
      for (final f in list) {
        if (f is! Map) continue;
        final map = Map<String, dynamic>.from(f);
        final mime = map['mimeType'] as String? ?? '';
        final url = map['url'] as String?;
        if (!mime.startsWith('audio/') || url == null || url.isEmpty) continue;
        if (map['type'] == 'FORMAT_STREAM_TYPE_OTF') continue;
        candidates.add(map);
      }
    }
    if (candidates.isEmpty) return _PlayerResult.fail('NO_DIRECT_AUDIO');
    candidates.sort((a, b) =>
        ((a['bitrate'] as num?) ?? 0).compareTo((b['bitrate'] as num?) ?? 0));
    final pick = preferLowBitrate ? candidates.first : candidates.last;
    return _PlayerResult(
      url: pick['url'] as String,
      itag: (pick['itag'] as num?)?.toInt(),
      status: 'OK',
    );
  }
}

class _PlayerResult {
  _PlayerResult({this.url, this.itag, required this.status});
  _PlayerResult.fail(this.status)
      : url = null,
        itag = null;

  final String? url;
  final int? itag;
  final String status;
}
