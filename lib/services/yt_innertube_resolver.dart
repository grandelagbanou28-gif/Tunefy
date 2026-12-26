import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;

/// Résolveur InnerTube 100 % ON-DEVICE, calqué sur l'extraction de yt-dlp
/// (https://github.com/yt-dlp/yt-dlp) — le client par défaut de yt-dlp est
/// `visionos` (`_DEFAULT_JSLESS_CLIENTS = ('visionos',)`), parce que c'est le
/// seul client sans PO token qui renvoie des formats avec `url` DIRECTE
/// (ni `signatureCipher`, ni réponse SABR-only comme IOS/ANDROID en 2026).
///
/// Chaîne exacte (validée le 2026-12 sur 4/4 vidéos, Range 206 + octets audio) :
///   1. GET  `https://www.youtube.com/watch?v=<id>`  -> `visitorData` + API key
///   2. POST /youtubei/v1/player (client du preset, header X-Goog-Visitor-Id)
///   3. choisir le meilleur format `audio/*` muni d'une `url` directe
///
/// ## Auto-adaptation aux changements de YouTube
/// yt-dlp s'adaptant en livrant une nouvelle version, nous livrons un
/// **playbook JSON** (`playbook.json` à la racine du dépôt) servi par
/// jsDelivr/raw GitHub : modifier le fichier + `git push` met à jour tous les
/// APK **sans rebuild** (fetch CDN -> raw -> cache local -> défauts intégrés,
/// TTL 6 h). Le playbook remplace :
///   - l'ordre et les paramètres des presets clients (`player.presets`),
///   - la clé API (`player.apiKey`),
///   - les patterns d'extraction de la page (`page.*`) si YouTube renomme un
///     champ,
///   - le pattern de recherche (`search.videoRendererPattern`).
/// Si un preset échoue (LOGIN_REQUIRED, NO_DIRECT_AUDIO, « reload »), le
/// résolveur **tourne automatiquement** sur le preset suivant — même logique
/// de rotation que `_DEFAULT_CLIENTS = ('tv_samsung', 'visionos')` chez
/// yt-dlp. Une vidéo réellement morte (ERROR/UNPLAYABLE) arrête la rotation
/// pour ne pas brûler de requêtes.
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
  // Clé web YouTube de secours (la page en fournit une, le playbook une autre).
  static const String _apiKeyFallback =
      'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';
  static const Duration _sessionTtl = Duration(minutes: 30);

  // ── Playbook distant ──────────────────────────────────────────────────────
  // CDN d'abord (rapide, ~12 h de cache), raw ensuite (toujours à jour) :
  // la première source rapide gagne, la seconde rattrape les mises à jour.
  static const List<String> _playbookUrls = [
    'https://cdn.jsdelivr.net/gh/grandelagbanou28-gif/Tunefy@main/playbook.json',
    'https://raw.githubusercontent.com/grandelagbanou28-gif/Tunefy/main/playbook.json',
  ];
  static const String _playbookBoxName = 'yt_playbook_cache_v1';
  static const Duration _playbookTtl = Duration(hours: 6);
  static DateTime? _playbookAt;
  static String _playbookSource = 'défaut intégré';
  static int _playbookVersion = 0;
  static Future<void>? _playbookInFlight;

  // ── Presets clients (rotation) ────────────────────────────────────────────
  // Défaut intégré = le preset validé 4/4. Le playbook peut en ajouter,
  // réordonner ou remplacer sans rebuild.
  static List<_Preset> _presets = [
    const _Preset(
      name: 'visionos',
      clientName: 'VISIONOS',
      clientVersion: '1.02',
      userAgent:
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15',
      deviceMake: 'Apple',
      deviceModel: 'RealityDevice17,1',
      osName: 'visionOS',
      osVersion: '26.5.23O471',
    ),
  ];

  // ── Patterns de page (remplaçables par le playbook) ──────────────────────
  static List<RegExp> _visitorPatterns = [
    RegExp(r'"visitorData":"([^"]+)"'),
  ];
  static List<RegExp> _apiKeyPatterns = [
    RegExp(r'"INNERTUBE_API_KEY":"([^"]+)"'),
  ];
  static List<RegExp> _glPatterns = [RegExp(r'"GL":"([A-Z]{2})"')];
  static List<RegExp> _hlPatterns = [RegExp(r'"HL":"([a-zA-Z-]+)"')];
  static RegExp _searchRe = RegExp(
      r'"videoRenderer":\{"videoId":"([A-Za-z0-9_-]{11})"[\s\S]*?"title":\{"runs":\[\{"text":"((?:[^"\\]|\\.)*)"');

  static String? _visitorData;
  static String? _apiKey;
  static String? _apiKeyPlaybook;
  static String _gl = 'US';
  static String _hl = 'en';
  static DateTime? _visitorAt;
  static DateTime? _sessionBackoffUntil;

  static final RegExp _videoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// Diagnostics : quelle version du playbook sert (écran Réglages).
  static int get playbookVersion => _playbookVersion;
  static String get playbookSource => _playbookSource;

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
      // Le playbook ne doit JAMAIS retarder la lecture : budget 4,5 s sur le
      // tout premier appel, puis il charge en arrière-plan et les défauts
      // intégrés servent entre-temps.
      try {
        await ensurePlaybook().timeout(const Duration(milliseconds: 4500));
      } catch (_) {}

      // Passage 1 : session en cache. Passage 2 uniquement si YouTube a
      // répondu LOGIN_REQUIRED (session périmée) — on régénère le
      // visitorData sur la page puis on relance une fois.
      for (var attempt = 0; attempt < 2; attempt++) {
        final sessionOk = await _ensureSession(force: attempt > 0);
        if (!sessionOk) return null;
        var needSessionRefresh = false;
        // Rotation de presets : si le preset courant ne donne pas d'URL
        // directe (mais la vidéo existe), on essaie le suivant — c'est la
        // réponse « à chaque changement de YouTube, l'app s'adapte ».
        for (final preset in _presets.take(2)) {
          final result = await _playerCall(videoId, preset,
              preferLowBitrate: preferLowBitrate);
          if (result.url != null) {
            debugPrint('YtInnertube: $videoId -> ${result.url!}'
                ' (preset=${preset.name}, itag=${result.itag}, '
                'attempt=$attempt)');
            return result.url;
          }
          if (_isVideoDead(result)) {
            debugPrint('YtInnertube: $videoId mort: ${result.status}'
                '${result.reason != null ? ' (${result.reason})' : ''}');
            return null;
          }
          if (result.status == 'LOGIN_REQUIRED') {
            needSessionRefresh = true;
          }
          debugPrint('YtInnertube: preset ${preset.name} sans effet '
              '(${result.status}) — rotation');
        }
        if (!needSessionRefresh) return null;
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
    final out = <MapEntry<String, String>>[];
    for (final m in _searchRe.allMatches(html)) {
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

  // ── Playbook (auto-adaptation sans rebuild) ───────────────────────────────

  /// Charge/rafraîchit le playbook distant (TTL 6 h). Idempotent : les
  /// appels concurrents partagent le même fetch.
  static Future<void> ensurePlaybook() async {
    if (_playbookAt != null &&
        DateTime.now().difference(_playbookAt!) < _playbookTtl) {
      return;
    }
    final inFlight = _playbookInFlight;
    if (inFlight != null) return inFlight;
    final task = _refreshPlaybook();
    _playbookInFlight = task;
    try {
      await task;
    } finally {
      _playbookInFlight = null;
    }
  }

  static Future<void> _refreshPlaybook() async {
    // 1) Premier chargement : le cache local (last-good) s'applique
    //    instantanément, avant tout réseau — jamais de blocage sur un CDN.
    if (_playbookAt == null) {
      final cached = await _readPlaybookCache();
      if (cached != null && _applyPlaybook(cached)) {
        _playbookSource = 'cache local';
        debugPrint(
            'YtInnertube: playbook v$_playbookVersion ($_playbookSource)');
      }
    }
    // 2) Réseau : CDN puis raw.raw.githubusercontent toujours à jour).
    for (final url in _playbookUrls) {
      try {
        final resp =
            await http.get(Uri.parse(url)).timeout(const Duration(seconds: 6));
        if (resp.statusCode != 200) continue;
        final data = jsonDecode(resp.body);
        if (data is! Map<String, dynamic>) continue;
        if (!_applyPlaybook(data)) continue;
        await _writePlaybookCache(resp.body);
        _playbookAt = DateTime.now();
        debugPrint('YtInnertube: playbook v$_playbookVersion chargé '
            '(${_playbookUrls.indexOf(url) == 0 ? 'CDN' : 'raw GitHub'})');
        return;
      } catch (e) {
        debugPrint('YtInnertube: playbook $url: $e');
      }
    }
    // Réseau indisponible : on garde l'état connu et on retente dans 15 min
    // (plutôt que d'attendre le TTL complet de 6 h).
    _playbookAt = DateTime.now()
        .subtract(_playbookTtl - const Duration(minutes: 15));
  }

  /// Applique le playbook. Renvoie false si rien d'utilisable dedans (on
  /// conserve alors l'état actuel).
  static bool _applyPlaybook(Map<String, dynamic> data) {
    var applied = false;
    try {
      final player = data['player'];
      if (player is Map) {
        final rawPresets = player['presets'];
        if (rawPresets is List && rawPresets.isNotEmpty) {
          final parsed = <_Preset>[];
          for (final p in rawPresets) {
            if (p is Map && p['clientName'] != null) {
              try {
                parsed.add(
                    _Preset.fromJson(Map<String, dynamic>.from(p)));
              } catch (_) {}
            }
          }
          if (parsed.isNotEmpty) {
            _presets = parsed;
            applied = true;
          }
        }
        final key = player['apiKey'];
        if (key is String && key.isNotEmpty) _apiKeyPlaybook = key;
      }

      final page = data['page'];
      if (page is Map) {
        applied = _setPatterns(page, 'visitorDataPatterns',
                (v) => _visitorPatterns = v) ||
            applied;
        applied = _setPatterns(
                page, 'apiKeyPatterns', (v) => _apiKeyPatterns = v) ||
            applied;
        applied =
            _setPatterns(page, 'glPatterns', (v) => _glPatterns = v) || applied;
        applied =
            _setPatterns(page, 'hlPatterns', (v) => _hlPatterns = v) || applied;
      }

      final search = data['search'];
      if (search is Map && search['videoRendererPattern'] is String) {
        try {
          _searchRe = RegExp(search['videoRendererPattern'] as String);
          applied = true;
        } catch (_) {}
      }

      final v = data['version'];
      if (v is num) _playbookVersion = v.toInt();
    } catch (e) {
      debugPrint('YtInnertube: playbook illisible: $e');
      return false;
    }
    return applied;
  }

  static bool _setPatterns(
      Map page, String key, void Function(List<RegExp>) assign) {
    final raw = page[key];
    if (raw is! List || raw.isEmpty) return false;
    final out = <RegExp>[];
    for (final p in raw) {
      if (p is! String || p.isEmpty) continue;
      try {
        out.add(RegExp(p));
      } catch (_) {}
    }
    if (out.isEmpty) return false;
    assign(out);
    return true;
  }

  static Future<Map<String, dynamic>?> _readPlaybookCache() async {
    try {
      final box = await Hive.openBox(_playbookBoxName);
      final raw = box.get('last');
      if (raw is! String) return null;
      final data = jsonDecode(raw);
      return data is Map<String, dynamic> ? data : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writePlaybookCache(String raw) async {
    try {
      final box = await Hive.openBox(_playbookBoxName);
      await box.put('last', raw);
    } catch (_) {}
  }

  static RegExpMatch? _firstMatch(List<RegExp> patterns, String html) {
    for (final re in patterns) {
      final m = re.firstMatch(html);
      if (m != null) return m;
    }
    return null;
  }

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
      final visitor = _firstMatch(_visitorPatterns, resp.body);
      final apiKey = _firstMatch(_apiKeyPatterns, resp.body);
      if (visitor == null) throw Exception('visitorData absent de la page');
      _visitorData = visitor.group(1);
      _apiKey = apiKey?.group(1) ?? _apiKeyPlaybook ?? _apiKeyFallback;
      // Région lue sur la page : forcer gl=US ferait déclarer jouable une
      // vidéo fermée au pays du téléphone (et inversement), puisqu'on joue
      // depuis l'IP locale. yt-dlp lit aussi le ytcfg de la page.
      _gl = _firstMatch(_glPatterns, resp.body)?.group(1) ?? 'US';
      _hl = _firstMatch(_hlPatterns, resp.body)?.group(1) ?? 'en';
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

  /// true quand la vidéo elle-même est morte (la rotation de presets ne peut
  /// rien y changer) — faux pour les problèmes de preset (« reload »,
  /// SABR-only, HTTP) où le preset suivant peut encore répondre.
  static bool _isVideoDead(_PlayerResult r) {
    if (r.status == 'ERROR' || r.status == 'VIDEO_UNAVAILABLE') return true;
    if (r.status == 'UNPLAYABLE') {
      final reason = (r.reason ?? '').toLowerCase();
      if (reason.contains('reload')) return false;
      return true;
    }
    return false;
  }

  // ── Appel player ─────────────────────────────────────────────────────────

  static Future<_PlayerResult> _playerCall(
    String videoId,
    _Preset preset, {
    bool preferLowBitrate = false,
  }) async {
    final visitor = _visitorData!;
    final apiKey = _apiKey ?? _apiKeyPlaybook ?? _apiKeyFallback;
    final uri = Uri.parse('https://www.youtube.com/youtubei/v1/player?key=$apiKey');
    final body = jsonEncode({
      'context': {
        'client': preset.toContext(hl: _hl, gl: _gl, visitorData: visitor),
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
            'User-Agent': preset.userAgent,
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
      debugPrint('YtInnertube: $videoId status=$status reason=$reason '
          '(preset=${preset.name})');
      return _PlayerResult.fail(status ?? 'UNKNOWN', reason: reason);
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

/// Un preset client InnerTube (équivalent des entrées `INNERTUBE_CLIENTS`
/// de yt-dlp), tel que décrit par le playbook ou par le défaut intégré.
class _Preset {
  const _Preset({
    required this.name,
    required this.clientName,
    required this.clientVersion,
    required this.userAgent,
    this.deviceMake,
    this.deviceModel,
    this.osName,
    this.osVersion,
  });

  factory _Preset.fromJson(Map<String, dynamic> json) {
    final clientName = json['clientName'];
    if (clientName is! String || clientName.isEmpty) {
      throw FormatException('preset sans clientName');
    }
    return _Preset(
      name: (json['name'] ?? clientName).toString(),
      clientName: clientName,
      clientVersion: (json['clientVersion'] ?? '').toString(),
      userAgent: (json['userAgent'] ?? '').toString(),
      deviceMake: json['deviceMake']?.toString(),
      deviceModel: json['deviceModel']?.toString(),
      osName: json['osName']?.toString(),
      osVersion: json['osVersion']?.toString(),
    );
  }

  final String name;
  final String clientName;
  final String clientVersion;
  final String userAgent;
  final String? deviceMake;
  final String? deviceModel;
  final String? osName;
  final String? osVersion;

  Map<String, dynamic> toContext({
    required String hl,
    required String gl,
    required String visitorData,
  }) =>
      {
        'clientName': clientName,
        'clientVersion': clientVersion,
        if (deviceMake != null && deviceMake!.isNotEmpty) 'deviceMake': deviceMake,
        if (deviceModel != null && deviceModel!.isNotEmpty)
          'deviceModel': deviceModel,
        if (osName != null && osName!.isNotEmpty) 'osName': osName,
        if (osVersion != null && osVersion!.isNotEmpty) 'osVersion': osVersion,
        if (userAgent.isNotEmpty) 'userAgent': userAgent,
        'hl': hl,
        'gl': gl,
        'visitorData': visitorData,
      };
}

class _PlayerResult {
  _PlayerResult({this.url, this.itag, required this.status, this.reason});
  factory _PlayerResult.fail(String status, {String? reason}) =>
      _PlayerResult(status: status, reason: reason);

  final String? url;
  final int? itag;
  final String status;
  final String? reason;
}
