import 'dart:convert';
import 'package:http/http.dart' as http;
import 'models.dart';

/// Where the published library lives. Change this if the site moves.
const String kBaseUrl = 'https://anipix-stream.animeloverclipedits.workers.dev';

/// CDN mirror of the library file — refreshes within seconds of a publish.
const String kJsDelivr =
    'https://cdn.jsdelivr.net/gh/nobelfamily537-dev/anipix-stream@main/library.json';

/// Content lives in the GitHub repo — this is the source of truth.
const String kGitHubRaw =
    'https://raw.githubusercontent.com/nobelfamily537-dev/anipix-stream/main/library.json';
const String kSupportUrl = 'https://t.me/lovelyanime2025';

/// Shared when the user taps Share — the site plus the app download.
const String kAppUrl = 'https://anipix.itch.io/anipix-stream';
const String kTelegramUrl = 'https://t.me/Anipix_stream';

const String kShareText =
    '🎬 AniPix Stream — anime subbed & dubbed in HD\n\n'
    '📱 Download the app: $kAppUrl\n'
    '💬 Join our Telegram: https://t.me/Anipix_stream';

/// Shown in the app so you can tell which build is installed.
const String kAppVersion = '5.7.4';

class Api {
  /// Pulls a direct mp4/m3u8 out of an embed page (UFOLOAD etc.).
  /// Returns null when the host hides the file behind an encrypted player.
  static Future<String?> resolveDirect(String pageUrl) async {
    if (!pageUrl.startsWith('http')) return null;
    final low = pageUrl.toLowerCase();
    if (low.contains('.mp4') || low.contains('.m3u8')) return pageUrl;
    try {
      final res = await http.get(
        Uri.parse(pageUrl),
        headers: {
          'user-agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile Safari/537.36',
        },
      ).timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final html = res.body;

      final patterns = <RegExp>[
        RegExp(r'"file"\s*:\s*"([^"]+\.(?:mp4|m3u8)[^"]*)"'),
        RegExp(r"file\s*:\s*'([^']+\.(?:mp4|m3u8)[^']*)'"),
        RegExp(r'src\s*=\s*"([^"]+\.(?:mp4|m3u8)[^"]*)"'),
        RegExp(r'''(https?://[^"'\s]+\.(?:mp4|m3u8)[^"'\s]*)'''),
      ];
      for (final re in patterns) {
        final m = re.firstMatch(html);
        if (m != null) {
          var url = m.group(1)!.replaceAll('\\/', '/');
          if (url.startsWith('//')) url = 'https:$url';
          if (url.startsWith('/')) {
            final base = Uri.parse(pageUrl);
            url = '${base.scheme}://${base.host}$url';
          }
          if (url.startsWith('http')) return url;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Live (approved) direct-sold ads shown in the app.
  static Future<List<AdItem>> fetchAds() async {
    try {
      final res = await http.get(Uri.parse('$kBaseUrl/api/ads')).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return [];
      final j = jsonDecode(res.body);
      final list = (j is Map) ? j['ads'] : null;
      if (list is! List) return [];
      return list.whereType<Map>().map((e) => AdItem.fromJson(Map<String, dynamic>.from(e))).toList();
    } catch (_) {
      return [];
    }
  }

  /// Counts impressions for one or more ads in a single request.
  static Future<void> countAdViews(List<String> ids) async {
    if (ids.isEmpty) return;
    try {
      await http
          .post(Uri.parse('$kBaseUrl/api/adviews'),
              headers: {'content-type': 'application/json'}, body: jsonEncode({'ids': ids}))
          .timeout(const Duration(seconds: 12));
    } catch (_) {}
  }

  static Future<void> countAdView(String id) => countAdViews([id]);

  /// Tells the admin that an episode does not play.
  static Future<bool> sendReport({
    required String playlistId,
    required String episodeId,
    String note = '',
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/report'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'playlistId': playlistId,
              'episodeId': episodeId,
              'note': note,
            }),
          )
          .timeout(const Duration(seconds: 15));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Admin: the list of reports.
  static Future<List<Map<String, dynamic>>> fetchReports(String key) async {
    try {
      final res = await http
          .get(Uri.parse('$kBaseUrl/api/report?key=$key'))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return [];
      final j = jsonDecode(res.body);
      final list = (j is Map) ? j['reports'] : null;
      if (list is! List) return [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Fire-and-forget view counter (Cloudflare KV). Safe to ignore failures.
  static void countView(String episodeId) {
    try {
      http
          .post(
            Uri.parse('$kBaseUrl/api/view'),
            headers: {'content-type': 'application/json'},
            body: '{"id":"$episodeId"}',
          )
          .timeout(const Duration(seconds: 8))
          .catchError((_) => http.Response('', 0));
    } catch (_) {}
  }

  /// Returns episodeId -> views. Empty when the KV namespace is not set up.
  static Future<Map<String, int>> fetchViews() async {
    try {
      final res = await http.get(Uri.parse('$kBaseUrl/api/view')).timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return {};
      final j = jsonDecode(res.body);
      final v = (j is Map) ? j['views'] : null;
      if (v is! Map) return {};
      return v.map((k, val) => MapEntry(k.toString(), (val as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  /// The last library JSON as received — the admin screen publishes this back.
  static Map<String, dynamic>? lastRaw;

  /// Reads the live library. Tries the Netlify function first (instant updates
  /// from the admin panel) and falls back to the static file in the repo.
  static Future<Library> fetchLibrary() async {
    final sources = <String>[
      '$kBaseUrl/api/library',   // worker -> GitHub API, always fresh
      kJsDelivr,                 // CDN mirror (purged on every publish)
      kGitHubRaw,
      '$kBaseUrl/library.json',
    ];
    Object? lastError;

    for (final src in sources) {
      try {
        final uri = Uri.parse('$src?t=${DateTime.now().millisecondsSinceEpoch}');
        final res = await http.get(uri).timeout(const Duration(seconds: 25));
        if (res.statusCode != 200) {
          lastError = Exception('HTTP ${res.statusCode}');
          continue;
        }
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is! Map<String, dynamic>) {
          lastError = Exception('Unexpected library format');
          continue;
        }
        lastRaw = decoded;
        final lib = Library.fromJson(decoded);
        if (lib.version == 0 && lib.playlists.isEmpty) {
          lastError = Exception('Library is empty');
          continue;
        }
        return lib;
      } catch (e) {
        lastError = e;
      }
    }

    throw Exception(
      lastError?.toString().replaceFirst('Exception: ', '') ?? 'Could not load the library',
    );
  }
}
