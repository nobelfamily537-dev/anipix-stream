import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'models.dart';
import 'scope.dart';
import 'ui.dart';

/// Publishes the library straight to the site.
class AdminService {
  static const String _keyPref = 'anipix_publish_key';

  /// Latest key typed in the admin screen (used by the reports list).
  static String currentKey = '';

  static Future<String?> savedKey() async {
    final p = await SharedPreferences.getInstance();
    final k = p.getString(_keyPref);
    return (k == null || k.isEmpty) ? null : k;
  }

  static Future<void> saveKey(String key) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_keyPref, key.trim());
  }

  /* ---------------- advertisers ---------------- */

  static Future<Map<String, dynamic>> fetchAdsAdmin() async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return {'advertisers': [], 'settings': {}};
    try {
      final res = await http
          .get(Uri.parse('$kBaseUrl/api/ads?key=$key'))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return {'advertisers': [], 'settings': {}};
      final j = jsonDecode(res.body);
      if (j is Map) {
        return {
          'advertisers': (j['advertisers'] as List? ?? const []),
          'settings': (j['settings'] as Map? ?? const {}),
        };
      }
    } catch (_) {}
    return {'advertisers': [], 'settings': {}};
  }

  static Future<String> adsAction(Map<String, dynamic> body) async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return 'Publish key required.';
    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/ads'),
            headers: {'content-type': 'application/json', 'x-publish-key': key},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 25));
      final j = jsonDecode(res.body);
      if (res.statusCode == 200 && j is Map && j['ok'] == true) return '';
      return (j is Map ? (j['error'] ?? 'Failed') : 'Failed').toString();
    } catch (e) {
      return 'Network error: $e';
    }
  }

  /// Sends a Telegram post (playlist or custom) through the worker.
  static Future<String> sendTelegramPost(Map<String, dynamic> body) async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return 'Publish key required.';
    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/post'),
            headers: {'content-type': 'application/json', 'x-publish-key': key},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 40));
      final j = jsonDecode(res.body);
      if (res.statusCode == 200 && j is Map && j['ok'] == true) return '';
      return (j is Map ? (j['error'] ?? 'Send failed') : 'Send failed').toString();
    } catch (e) {
      return 'Network error: $e';
    }
  }

  static Future<List<Map<String, dynamic>>> fetchPosts() async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return [];
    try {
      final res = await http
          .get(Uri.parse('$kBaseUrl/api/post?key=$key'))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return [];
      final j = jsonDecode(res.body);
      final list = (j is Map) ? j['posts'] : null;
      if (list is! List) return [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<bool> deletePost(String id) async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return false;
    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/post/delete'),
            headers: {'content-type': 'application/json', 'x-publish-key': key},
            body: jsonEncode({'id': id}),
          )
          .timeout(const Duration(seconds: 20));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Uploads an image to the repo through the worker and returns its URL.
  static Future<String> uploadImage(String path) async {
    final key = await savedKey() ?? '';
    if (key.isEmpty) return '';
    final bytes = await File(path).readAsBytes();
    final name = path.split('/').last;
    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/media'),
            headers: {'content-type': 'application/json', 'x-publish-key': key},
            body: jsonEncode({'name': name, 'data': base64Encode(bytes)}),
          )
          .timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) return '';
      final j = jsonDecode(res.body);
      return (j is Map && j['ok'] == true) ? (j['url'] ?? '').toString() : '';
    } catch (_) {
      return '';
    }
  }

  /// Applies [mutate] to the raw library JSON and publishes it.
  static Future<String> publish(String key, void Function(Map<String, dynamic> raw) mutate) async {
    final raw = Api.lastRaw;
    if (raw == null) return 'Library not loaded. Pull to refresh and try again.';

    final next = jsonDecode(jsonEncode(raw)) as Map<String, dynamic>;
    mutate(next);
    next['version'] = DateTime.now().millisecondsSinceEpoch;

    try {
      final res = await http
          .post(
            Uri.parse('$kBaseUrl/api/library'),
            headers: {'content-type': 'application/json', 'x-publish-key': key},
            body: jsonEncode(next),
          )
          .timeout(const Duration(seconds: 30));

      if (res.statusCode != 200) return 'Server said HTTP ${res.statusCode}.';
      final j = jsonDecode(res.body);
      if (j is Map && j['ok'] == true) {
        Api.lastRaw = next;
        return '';
      }
      return (j is Map ? (j['error'] ?? 'Publish failed') : 'Publish failed').toString();
    } catch (e) {
      return 'Network error: $e';
    }
  }
}

/// One upload, tracked app-wide so it keeps showing while you navigate.
class UploadJob {
  final String id = DateTime.now().microsecondsSinceEpoch.toString();
  final String name;
  int total;
  int sent;
  double bps;      // bytes per second
  String status;   // uploading | done | failed | cancelled
  String? url;
  UploadJob({required this.name, this.total = 0, this.sent = 0, this.bps = 0, this.status = 'uploading', this.url});

  String get speed {
    if (bps <= 0) return '';
    if (bps >= 1048576) return '${(bps / 1048576).toStringAsFixed(1)} MB/s';
    return '${(bps / 1024).toStringAsFixed(0)} KB/s';
  }

  int get percent => total <= 0 ? 0 : ((sent * 100) / total).clamp(0, 100).round();
  String get mb => '${(sent / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB';
}

class UploadTracker extends ChangeNotifier {
  UploadTracker._();
  static final UploadTracker i = UploadTracker._();

  final List<UploadJob> jobs = [];
  bool get busy => jobs.any((j) => j.status == 'uploading');

  void add(UploadJob job) {
    jobs.insert(0, job);
    notifyListeners();
  }

  UploadJob? current() {
    for (final j in jobs) {
      if (j.status == 'uploading') return j;
    }
    return null;
  }

  void startSize(int total) {
    final job = current();
    if (job == null) return;
    job.total = total;
    notifyListeners();
  }

  void progress(int percent, int sent, int total, {double bps = 0}) {
    final job = current();
    if (job == null) return;
    job.sent = sent;
    job.total = total;
    if (bps > 0) job.bps = bps;
    notifyListeners();
  }

  void cancel() {
    final job = current();
    if (job == null) return;
    job.status = 'cancelled';
    notifyListeners();
  }

  void done(String url) {
    final job = current();
    if (job == null) return;
    job.status = 'done';
    job.url = url;
    job.sent = job.total;
    notifyListeners();
  }

  void fail(String message) {
    final job = current();
    if (job == null) return;
    job.status = 'failed';
    notifyListeners();
  }

  void clearFinished() {
    jobs.removeWhere((j) => j.status != 'uploading');
    notifyListeners();
  }
}

/// Native foreground-service uploader: progress + notification + survives backgrounding.
class VideoUploader {
  static const MethodChannel _ch = MethodChannel('anipix/upload');
  static void Function(int percent)? onProgress;
  static void Function(String embedUrl)? onDone;
  static void Function(String message)? onError;

  static bool _listening = false;

  static void listen() {
    if (_listening) return;
    _listening = true;
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'uploadStarted':
          final m = call.arguments;
          if (m is Map) {
            final total = (m['total'] as num?)?.toInt() ?? 0;
            UploadTracker.i.startSize(total);
          }
          break;
        case 'uploadProgress':
          final m = call.arguments;
          if (m is Map) {
            final p = (m['percent'] as num?)?.toInt() ?? 0;
            final sent = (m['sent'] as num?)?.toInt() ?? 0;
            final total = (m['total'] as num?)?.toInt() ?? 0;
            final bps = (m['bps'] as num?)?.toDouble() ?? 0;
            UploadTracker.i.progress(p, sent, total, bps: bps);
            onProgress?.call(p);
          }
          break;
        case 'uploadDone':
          final m = call.arguments;
          final url = m is Map ? (m['url'] ?? '').toString() : m.toString();
          UploadTracker.i.done(url);
          onDone?.call(url);
          break;
        case 'uploadError':
          UploadTracker.i.fail(call.arguments.toString());
          onError?.call(call.arguments.toString());
          break;
      }
      return null;
    });
  }

  static Future<void> cancel() async {
    try {
      await _ch.invokeMethod('cancel');
    } catch (_) {}
  }

  static Future<bool> start({required String path, required String key, required String name}) async {
    listen();
    try {
      final ok = await _ch.invokeMethod<bool>('start', {'path': path, 'key': key, 'name': name});
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}

class UfoAccount {
  final String name;
  final String key;
  const UfoAccount({required this.name, required this.key});

  Map<String, dynamic> toJson() => {'name': name, 'key': key};

  factory UfoAccount.fromJson(Map<String, dynamic> j) =>
      UfoAccount(name: (j['name'] ?? '').toString(), key: (j['key'] ?? '').toString());

  String get masked {
    if (key.length <= 8) return '••••';
    return '${key.substring(0, 4)}••••${key.substring(key.length - 4)}';
  }
}

/// Uploads a video to UFOLOAD and returns the embed link.
class UfoloadService {
  static const String _keyPref = 'ufoload_api_key';       // legacy single key
  static const String _accountsPref = 'ufoload_accounts'; // list of accounts

  static Future<List<UfoAccount>> accounts() async {
    final p = await SharedPreferences.getInstance();
    final out = <UfoAccount>[];
    final raw = p.getString(_accountsPref);
    if (raw != null && raw.isNotEmpty) {
      try {
        for (final e in jsonDecode(raw) as List) {
          if (e is Map) out.add(UfoAccount.fromJson(Map<String, dynamic>.from(e)));
        }
      } catch (_) {}
    }
    if (out.isEmpty) {
      final old = p.getString(_keyPref);
      if (old != null && old.trim().isNotEmpty) {
        out.add(UfoAccount(name: 'Account 1', key: old.trim()));
        await saveAccounts(out);
      }
    }
    return out;
  }

  static Future<void> saveAccounts(List<UfoAccount> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_accountsPref, jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  static Future<void> addAccount(String name, String key) async {
    final list = await accounts();
    list.add(UfoAccount(
      name: name.trim().isEmpty ? 'Account ${list.length + 1}' : name.trim(),
      key: key.trim(),
    ));
    await saveAccounts(list);
  }

  static Future<void> removeAccount(int index) async {
    final list = await accounts();
    if (index < 0 || index >= list.length) return;
    list.removeAt(index);
    await saveAccounts(list);
  }

  static Future<String?> savedKey() async {
    final p = await SharedPreferences.getInstance();
    final k = p.getString(_keyPref);
    return (k == null || k.isEmpty) ? null : k;
  }

  static Future<void> saveKey(String key) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_keyPref, key.trim());
  }

  static Future<String> upload(String path, String key) async {
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('https://ufoload.com/api/v1/files?folder_id=root'),
    );
    req.headers['Authorization'] = 'Bearer ${key.trim()}';
    req.files.add(await http.MultipartFile.fromPath('file', path));

    final streamed = await req.send();
    final body = await streamed.stream.bytesToString();

    if (streamed.statusCode == 401) throw 'API key is wrong (401).';
    if (streamed.statusCode == 413) throw 'File is bigger than your plan allows (413).';
    if (streamed.statusCode == 409) throw 'Storage full (409).';
    if (streamed.statusCode != 200 && streamed.statusCode != 201) {
      throw 'Upload failed (${streamed.statusCode}).';
    }

    final j = jsonDecode(body);
    final file = (j is Map) ? j['file'] : null;
    final pid = (file is Map) ? (file['public_id'] ?? '') : '';
    if (pid.toString().isEmpty) throw 'Uploaded, but no public_id came back.';
    return 'https://iframe.andromedans.live/e/$pid';
  }
}

/* ================================================================== admin */

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 6, vsync: this);
  final _key = TextEditingController();
  bool _busy = false;
  String? _message;
  bool _ok = false;

  Timer? _keyTimer;

  @override
  void initState() {
    super.initState();
    AdminService.savedKey().then((k) {
      if (k != null && mounted && _key.text.isEmpty) {
        setState(() => _key.text = k);
        AdminService.currentKey = k;
      }
    });
    _key.addListener(_scheduleSave);
  }

  void _scheduleSave() {
    _keyTimer?.cancel();
    _keyTimer = Timer(const Duration(milliseconds: 500), () {
      final v = _key.text.trim();
      AdminService.currentKey = v;
      if (v.isNotEmpty) AdminService.saveKey(v);
    });
  }

  @override
  void dispose() {
    _keyTimer?.cancel();
    _tabs.dispose();
    _key.dispose();
    super.dispose();
  }

  void _say(String msg, {bool ok = false}) {
    setState(() {
      _message = msg;
      _ok = ok;
    });
  }

  Future<void> _publish(void Function(Map<String, dynamic> raw) mutate, String doneMsg) async {
    if (_key.text.trim().isEmpty) {
      _say('Enter the publish key first.');
      return;
    }
    setState(() => _busy = true);
    final err = await AdminService.publish(_key.text.trim(), mutate);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err.isEmpty) {
      await AdminService.saveKey(_key.text.trim());
      _say(doneMsg, ok: true);
      final raw = Api.lastRaw;
      if (raw != null) LibScope.of(context).applyRaw(raw);
      await LibScope.of(context).reload();
    } else {
      _say(err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lib = LibScope.of(context).library;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin console'),
        bottom: TabBar(
          controller: _tabs,
          labelColor: kBrand,
          unselectedLabelColor: kMuted,
          indicatorColor: kBrand,
          isScrollable: true,
          tabs: const [
            Tab(text: 'Playlists'),
            Tab(text: 'Episodes'),
            Tab(text: 'Uploader'),
            Tab(text: 'Posts'),
            Tab(text: 'Ads'),
            Tab(text: 'Settings'),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: TextField(
              controller: _key,
              obscureText: true,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                labelText: 'Publish key',
                hintText: 'anipix-pub-…',
                isDense: true,
              ),
            ),
          ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(_message!,
                    style: TextStyle(fontSize: 12, color: _ok ? kBrand : const Color(0xFFFF9D9D))),
              ),
            ),
          if (_busy) const LinearProgressIndicator(color: kBrand, minHeight: 2),
          Expanded(
            child: lib == null
                ? const Center(child: CircularProgressIndicator(color: kBrand))
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _PlaylistsTab(lib: lib, onPublish: _publish),
                      _EpisodesTab(lib: lib, onPublish: _publish),
                      const _UploaderTab(),
                      _PostsTab(lib: lib, onPublish: _publish),
                      const _AdsTab(),
                      _SettingsTab(lib: lib, onPublish: _publish),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------- playlists */

class _PlaylistsTab extends StatefulWidget {
  final Library lib;
  final Future<void> Function(void Function(Map<String, dynamic>), String) onPublish;
  const _PlaylistsTab({required this.lib, required this.onPublish});

  @override
  State<_PlaylistsTab> createState() => _PlaylistsTabState();
}

class _PlaylistsTabState extends State<_PlaylistsTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late List<Playlist> _list = List<Playlist>.from(widget.lib.playlists);

  Library get lib => widget.lib;
  Future<void> Function(void Function(Map<String, dynamic>), String) get onPublish => widget.onPublish;

  @override
  void didUpdateWidget(covariant _PlaylistsTab old) {
    super.didUpdateWidget(old);
    _syncFromLib();
  }

  void _syncFromLib() {
    final ids = widget.lib.playlists.map((e) => e.id).toList();
    final mine = _list.map((e) => e.id).toList();
    if (ids.length != mine.length || !_sameList(ids, mine)) {
      _list = List<Playlist>.from(widget.lib.playlists);
    }
  }

  bool _sameList(List<String> a, List<String> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    _syncFromLib();

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.small(
            heroTag: 'plref',
            backgroundColor: kSurface2,
            foregroundColor: kText,
            onPressed: () async {
              await LibScope.of(context).reload();
              if (mounted) {
                setState(() => _list = List<Playlist>.from(widget.lib.playlists));
              }
            },
            child: const Icon(Icons.refresh, size: 18),
          ),
          const SizedBox(width: 10),
          FloatingActionButton.extended(
            heroTag: 'plnew',
            backgroundColor: kBrand,
            foregroundColor: Colors.black,
            onPressed: () => _edit(context, null),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('New playlist', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
      body: ReorderableListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
        itemCount: _list.length,
        onReorder: (oldIndex, newIndex) {
          if (newIndex > oldIndex) newIndex -= 1;
          final moved = _list.removeAt(oldIndex);
          _list.insert(newIndex, moved);
          setState(() {});
          onPublish((raw) {
            final ps = List<dynamic>.from(raw['playlists'] ?? const []);
            final byId = {for (final p in ps) if (p is Map) p['id']: p};
            final out = <dynamic>[];
            for (var i = 0; i < _list.length; i++) {
              final src = byId[_list[i].id];
              if (src is Map) {
                final m = Map<String, dynamic>.from(src);
                m['order'] = i;
                out.add(m);
              }
            }
            raw['playlists'] = out;
          }, 'Order saved.');
        },
        itemBuilder: (context, i) {
          final p = _list[i];
          return ListTile(
            key: ValueKey(p.id),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.drag_handle, size: 16, color: kMuted),
                const SizedBox(width: 4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 42,
                    height: 56,
                    child: AppImage(src: p.thumb, cacheWidth: 160, fallback: Container(color: kSurface2)),
                  ),
                ),
              ],
            ),
            title: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
            subtitle: Text('${p.year} · ${p.genres.take(2).join(', ')}',
                style: const TextStyle(fontSize: 11, color: kMuted)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit_outlined, size: 18, color: kMuted),
                  onPressed: () => _edit(context, p),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFFFF8A8A)),
                  onPressed: () async {
                    final sure = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        backgroundColor: kSurface,
                        title: const Text('Delete playlist?'),
                        content: Text('“${p.title}” and its episodes will be removed.',
                            style: const TextStyle(fontSize: 13, color: kMuted)),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
                        ],
                      ),
                    );
                    if (sure != true) return;
                    await onPublish((raw) {
                      final ps = List<dynamic>.from(raw['playlists'] ?? const []);
                      ps.removeWhere((e) => e is Map && e['id'] == p.id);
                      raw['playlists'] = ps;
                      final es = List<dynamic>.from(raw['episodes'] ?? const []);
                      es.removeWhere((e) => e is Map && e['playlistId'] == p.id);
                      raw['episodes'] = es;
                    }, 'Playlist deleted.');
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  int createdAtOf(String? id) {
    if (id != null) {
      final ps = (Api.lastRaw?['playlists'] as List?) ?? const [];
      for (final e in ps) {
        if (e is Map && e['id'] == id) {
          return (e['createdAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
        }
      }
    }
    return DateTime.now().millisecondsSinceEpoch;
  }

  void _edit(BuildContext context, Playlist? existing) {
    final title = TextEditingController(text: existing?.title ?? '');
    final year = TextEditingController(text: (existing?.year ?? DateTime.now().year).toString());
    final rating = TextEditingController(text: (existing?.rating ?? 0).toString());
    final genres = TextEditingController(text: existing?.genres.join(', ') ?? '');
    final thumb = TextEditingController(text: existing?.thumb ?? '');
    final banner = TextEditingController(text: existing?.banner ?? '');
    final audio = TextEditingController(text: existing?.audio.join(', ') ?? 'Hindi');
    final studioCtrl = TextEditingController(text: existing?.studio ?? '');
    String statusSel = existing?.status ?? '';
    String dub = existing?.dub ?? 'official';
    bool featured = existing?.featured ?? false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(existing == null ? 'New playlist' : 'Edit playlist',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              _field('Title', title, hint: 'Release that witch'),
              _field('Year', year, number: true),
              _field('Rating', rating, number: true),
              _field('Genres (comma separated)', genres, hint: 'Fantasy, Action'),
              _field('Audio (comma separated)', audio, hint: 'Hindi, Japanese'),
              _fieldWithUpload('Thumbnail', thumb),
              _fieldWithUpload('Banner', banner),
              Row(
                children: [
                  const Text('Dub:', style: TextStyle(fontSize: 12.5, color: kMuted)),
                  const SizedBox(width: 10),
                  DropdownButton<String>(
                    value: dub,
                    dropdownColor: kSurface,
                    items: const [
                      DropdownMenuItem(value: 'official', child: Text('Official', style: TextStyle(fontSize: 13))),
                      DropdownMenuItem(value: 'sub', child: Text('Sub', style: TextStyle(fontSize: 13))),
                      DropdownMenuItem(value: 'fan', child: Text('Fan', style: TextStyle(fontSize: 13))),
                    ],
                    onChanged: (v) => dub = v ?? 'official',
                  ),
                  const Spacer(),
                  const Text('Featured', style: TextStyle(fontSize: 12.5, color: kMuted)),
                  Switch(
                    value: featured,
                    activeColor: kBrand,
                    onChanged: (v) => featured = v,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 44,
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kBrand,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () {
                    if (title.text.trim().isEmpty) return;
                    final id = existing?.id ?? 'p${DateTime.now().millisecondsSinceEpoch}';
                    final item = {
                      'id': id,
                      'title': title.text.trim(),
                      'year': int.tryParse(year.text) ?? 0,
                      'rating': double.tryParse(rating.text) ?? 0,
                      'type': existing?.type ?? 'TV',
                      'studio': studioCtrl.text.trim(),
                      'status': statusSel,
                      'genres': genres.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
                      'audio': audio.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
                      'dub': dub,
                      'thumb': thumb.text.trim(),
                      'banner': banner.text.trim(),
                      'featured': featured,
                      'createdAt': createdAtOf(existing?.id),
                      'desc': existing?.desc ?? '',
                      'hue': 21,
                    };
                    Navigator.pop(ctx);
                    onPublish((raw) {
                      final ps = List<dynamic>.from(raw['playlists'] ?? const []);
                      ps.removeWhere((e) => e is Map && e['id'] == id);
                      ps.add(item);
                      raw['playlists'] = ps;
                    }, existing == null ? 'Playlist created.' : 'Playlist saved.');
                  },
                  child: Text(existing == null ? 'Create playlist' : 'Save playlist',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fieldWithUpload(String label, TextEditingController c) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: c,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                labelText: label,
                hintText: 'https://… or upload',
                isDense: true,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Upload from phone',
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 20, color: kBrand),
            onPressed: () async {
              final picked = await FilePicker.platform.pickFiles(type: FileType.image);
              final path = picked?.files.single.path;
              if (path == null) return;
              final url = await AdminService.uploadImage(path);
              if (url.isNotEmpty) {
                c.text = url;
                if (mounted) setState(() {});
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _field(String label, TextEditingController c, {String? hint, bool number = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: c,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(labelText: label, hintText: hint, isDense: true),
      ),
    );
  }
}

/* -------------------------------------------------------------- episodes */

class _UploadTask {
  final UploadJob job;
  final TextEditingController target;
  final String playlistId;
  final int season;
  final int number;
  final String quality;
  _UploadTask({
    required this.job,
    required this.target,
    required this.playlistId,
    required this.season,
    required this.number,
    required this.quality,
  });
}

class _EpisodesTab extends StatefulWidget {
  final Library lib;
  final Future<void> Function(void Function(Map<String, dynamic>), String) onPublish;
  const _EpisodesTab({required this.lib, required this.onPublish});

  @override
  State<_EpisodesTab> createState() => _EpisodesTabState();
}

class _EpisodesTabState extends State<_EpisodesTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  String? _pid;
  int _season = 1;
  final _epNo = TextEditingController(text: '1');
  final _title = TextEditingController();
  final _w480 = TextEditingController();
  final _w720 = TextEditingController();
  final _d480 = TextEditingController();
  final _d720 = TextEditingController();
  final _extraText = TextEditingController();
  final _extraLink = TextEditingController();

  List<UfoAccount> _accounts = [];
  int _accIdx = 0;
  String? _info;
  bool _uploading = false;
  String? _editingId;
  Map<String, int> _views = {};

  @override
  void initState() {
    super.initState();
    UfoloadService.accounts().then((list) {
      if (mounted) setState(() => _accounts = list);
    });
    Api.fetchViews().then((v) {
      if (mounted) setState(() => _views = v);
    });
    VideoUploader.listen();
    UploadTracker.i.addListener(_onTracker);
  }

  void _onTracker() {
    if (!mounted) return;
    final job = UploadTracker.i.current();
    if (job == null && _uploading) {
      setState(() => _uploading = false);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    UploadTracker.i.removeListener(_onTracker);
    _epNo.dispose();
    _title.dispose();
    _w480.dispose();
    _w720.dispose();
    _d480.dispose();
    _d720.dispose();
    _extraText.dispose();
    _extraLink.dispose();
    super.dispose();
  }

  String _seasonMetaLabel(int sn) {
    final info = widget.lib.seasonInfo(_pid ?? '', sn);
    final parts = <String>[
      if ((info?.year ?? 0) > 0) '${info!.year}',
      if ((info?.rating ?? 0) > 0) '★${info!.rating.toStringAsFixed(1)}',
    ];
    return parts.isEmpty ? 'set year/rating' : parts.join(' · ');
  }

  Future<void> _editSeason(int sn) async {
    final pid = _pid;
    if (pid == null) return;
    final info = widget.lib.seasonInfo(pid, sn);
    final y = TextEditingController(text: (info?.year ?? 0) > 0 ? '${info!.year}' : '');
    final r = TextEditingController(
        text: (info?.rating ?? 0) > 0 ? info!.rating.toStringAsFixed(1) : '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: Text('Season ${sn.toString().padLeft(2, '0')}',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: y,
              keyboardType: TextInputType.number,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Year', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: r,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Rating (0-10)', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (saved != true) return;

    final yr = int.tryParse(y.text.trim()) ?? 0;
    final rt = double.tryParse(r.text.trim()) ?? 0;

    widget.onPublish((raw) {
      final ss = List<dynamic>.from(raw['seasons'] ?? const []);
      final idx = ss.indexWhere(
          (x) => x is Map && x['playlistId'] == pid && x['number'] == sn);
      if (idx >= 0) {
        final m = Map<String, dynamic>.from(ss[idx] as Map);
        m['year'] = yr;
        m['rating'] = rt;
        ss[idx] = m;
      } else {
        ss.add({
          'id': 's${DateTime.now().millisecondsSinceEpoch}',
          'playlistId': pid,
          'number': sn,
          'name': '',
          'year': yr,
          'rating': rt,
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        });
      }
      raw['seasons'] = ss;
    }, 'Season ${sn.toString().padLeft(2, '0')} saved.');
  }

  void _syncFromExisting() {
    final pid = _pid;
    final n = int.tryParse(_epNo.text.trim()) ?? 0;
    if (pid == null || n <= 0) return;
    Episode? found;
    for (final e in widget.lib.episodesOf(pid)) {
      if (e.n == n && e.season == _season) {
        found = e;
        break;
      }
    }
    if (found == null) {
      if (_editingId != null) {
        _editingId = null;
        _w480.clear();
        _w720.clear();
        _d480.clear();
        _d720.clear();
        _title.clear();
        setState(() {});
      }
      return;
    }

    _editingId = found.id;
    _title.text = found.title;
    _w480.text = '';
    _w720.text = '';
    _d480.text = '';
    _d720.text = '';
    _extraText.text = '';
    _extraLink.text = '';
    for (final src in found.sources) {
      if (src.q.startsWith('480')) _w480.text = src.url;
      if (src.q.startsWith('720')) _w720.text = src.url;
    }
    for (final d in found.downloads) {
      if (d.q.startsWith('480')) _d480.text = d.url;
      if (d.q.startsWith('720')) _d720.text = d.url;
    }
    setState(() {});
  }

  TextEditingController? _uploadTarget;
  UploadJob? _pendingJob;

  /* every running upload keeps the episode + quality it belongs to, so a link
     can never land in a different episode */
  final List<_UploadTask> _tasks = [];
  final List<String> _readyLinks = [];

  Future<void> _uploadTo(TextEditingController target) async {
    if (_accounts.isEmpty) {
      setState(() => _info = 'Add a UFOLOAD account first (Settings tab).');
      return;
    }
    if (_accIdx >= _accounts.length) _accIdx = 0;
    final acc = _accounts[_accIdx];
    try {
      final picked = await FilePicker.platform.pickFiles(type: FileType.video);
      final path = picked?.files.single.path;
      if (path == null) return;

      _uploadTarget = target;
      final job = UploadJob(name: path.split('/').last);
      _pendingJob = job;
      _tasks.add(_UploadTask(
        job: job,
        target: target,
        playlistId: _pid ?? '',
        season: _season,
        number: int.tryParse(_epNo.text.trim()) ?? 0,
        quality: identical(target, _w480) ? '480p' : (identical(target, _w720) ? '720p' : 'link'),
      ));
      UploadTracker.i.add(job);
      setState(() {
        _uploading = true;
        _info = 'Uploading — Uploader tab par live progress dekho';
      });

      final started = await VideoUploader.start(
        path: path,
        key: acc.key,
        name: path.split('/').last,
      );
      if (!started) {
        UploadTracker.i.fail('Could not start');
        setState(() {
          _uploading = false;
          _info = 'Upload could not start.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _info = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _resetForm() {
    _editingId = null;
    _title.clear();
    _w480.clear();
    _w720.clear();
    _d480.clear();
    _d720.clear();
    _epNo.text = '1';
    setState(() {});
  }

  Future<void> _upload() async {
    if (_accounts.isEmpty) {
      setState(() => _info = 'Add a UFOLOAD account first (Settings tab).');
      return;
    }
    if (_accIdx >= _accounts.length) _accIdx = 0;
    final acc = _accounts[_accIdx];

    try {
      final picked = await FilePicker.platform.pickFiles(type: FileType.video);
      final path = picked?.files.single.path;
      if (path == null) return;

      UploadTracker.i.add(UploadJob(name: path.split('/').last));
      setState(() {
        _uploading = true;
        _info = 'Uploading — Uploader tab par live progress dekho';
      });

      final started = await VideoUploader.start(
        path: path,
        key: acc.key,
        name: path.split('/').last,
      );
      if (!started) {
        UploadTracker.i.fail('Could not start');
        setState(() {
          _uploading = false;
          _info = 'Upload could not start.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _info = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _save() {
    final pid = _pid;
    final n = int.tryParse(_epNo.text.trim()) ?? 0;
    if (pid == null) return setState(() => _info = 'Pick a playlist.');
    if (n <= 0) return setState(() => _info = 'Episode number must be 1 or more.');

    final sources = <Map<String, String>>[];
    final downloads = <Map<String, String>>[];
    if (_w480.text.trim().startsWith('http')) {
      sources.add({'q': '480p', 'url': _w480.text.trim(), 'kind': 'embed'});
    }
    if (_w720.text.trim().startsWith('http')) {
      sources.add({'q': '720p', 'url': _w720.text.trim(), 'kind': 'embed'});
    }
    if (_d480.text.trim().startsWith('http')) {
      downloads.add({'q': '480p', 'url': _d480.text.trim()});
    }
    if (_d720.text.trim().startsWith('http')) {
      downloads.add({'q': '720p', 'url': _d720.text.trim()});
    }
    if (sources.isEmpty) {
      return setState(() => _info = 'Kam se kam ek watch link daalo (480p ya 720p).');
    }

    final id = _editingId ?? 'e${DateTime.now().millisecondsSinceEpoch}';
    final ep = {
      'id': id,
      'playlistId': pid,
      'season': _season,
      'n': n,
      'title': _title.text.trim(),
      'at': DateTime.now().millisecondsSinceEpoch,
      'sources': sources,
      'downloads': downloads,
      'extraText': _extraText.text.trim(),
      'extraLink': _extraLink.text.trim(),
    };

    widget.onPublish((raw) {
      final es = List<dynamic>.from(raw['episodes'] ?? const []);
      /* replace by id AND by playlist+season+number, so the same episode
         can never appear twice */
      es.removeWhere((x) =>
          x is Map &&
          (x['id'] == id ||
              (x['playlistId'] == pid && x['season'] == _season && x['n'] == n)));
      es.add(ep);
      raw['episodes'] = es;

    }, _editingId == null ? 'Episode published.' : 'Episode updated.');

    setState(() => _info = null);
    _resetForm();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final playlists = widget.lib.playlists;
    if (playlists.isNotEmpty &&
        (_pid == null || !playlists.any((p) => p.id == _pid))) {
      _pid = playlists.first.id;
    }
    final episodes = _pid == null ? <Episode>[] : widget.lib.episodesOf(_pid!);
    /* the season you just typed must stay in the list, even before any
       episode exists in it */
    final seasons = <int>{1, _season, for (final e in episodes) e.season};

    /* finish any upload whose episode is the one on screen right now */
    if (_tasks.isNotEmpty) {
      final curN = int.tryParse(_epNo.text.trim()) ?? 0;
      for (final t in List<_UploadTask>.from(_tasks)) {
        if (t.job.status == 'done' && t.job.url != null) {
          final same = t.playlistId == (_pid ?? '') && t.season == _season && t.number == curN;
          if (same) {
            t.target.text = t.job.url!;
          } else {
            _readyLinks.add('S${t.season}E${t.number} · ${t.quality} — ${t.job.url}');
          }
          _tasks.remove(t);
          if (identical(_pendingJob, t.job)) {
            _pendingJob = null;
            _uploadTarget = null;
          }
        } else if (t.job.status == 'failed' || t.job.status == 'cancelled') {
          _tasks.remove(t);
          if (identical(_pendingJob, t.job)) {
            _pendingJob = null;
            _uploadTarget = null;
          }
        }
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
      children: [
        Row(
          children: [
            const Text('Playlist',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kMuted)),
            const Spacer(),
            Text('${episodes.length} episodes loaded',
                style: const TextStyle(fontSize: 10.5, color: kMuted)),
          ],
        ),
        const SizedBox(height: 6),
        _dropdown<String>(
          value: _pid,
          items: [for (final p in playlists) MapEntry(p.id, p.title)],
          onChanged: (v) {
            setState(() {
              _pid = v;
              _editingId = null;
            });
            _syncFromExisting();
          },
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Season',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kMuted)),
                  const SizedBox(height: 6),
                  _dropdown<int>(
                    value: _season,
                    items: [
                      for (final s in seasons.toList()..sort()) MapEntry(s, 'Season $s'),
                      const MapEntry<int, String>(-1, '＋ New season…'),
                    ],
                    onChanged: (v) async {
                      if (v == -1) {
                        final c = TextEditingController(text: '${seasons.length + 1}');
                        final n = await showDialog<int>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            backgroundColor: kSurface,
                            title: const Text('New season',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                            content: TextField(
                              controller: c,
                              keyboardType: TextInputType.number,
                              style: const TextStyle(fontSize: 13),
                              decoration: const InputDecoration(labelText: 'Season number', isDense: true),
                            ),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                              TextButton(
                                  onPressed: () => Navigator.pop(ctx, int.tryParse(c.text.trim()) ?? 1),
                                  child: const Text('OK')),
                            ],
                          ),
                        );
                        if (n != null) {
                          setState(() => _season = n);
                          _syncFromExisting();
                          _editSeason(n);
                        }
                        return;
                      }
                      setState(() => _season = v ?? 1);
                      _syncFromExisting();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Episode no.',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kMuted)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _epNo,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    onChanged: (_) => _syncFromExisting(),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _title,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(labelText: 'Episode title (optional)', isDense: true),
        ),

        if (_editingId != null)
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: kBrand.withOpacity(0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: kBrand.withOpacity(0.45)),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline, size: 15, color: kBrand),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Yeh episode pehle se hai — iske links neeche bhar diye hain. Save karne par update ho jayega.',
                    style: const TextStyle(fontSize: 11.5, color: kText, height: 1.35),
                  ),
                ),
              ],
            ),
          ),

        const SizedBox(height: 18),
        Row(
          children: [
            const Text('Upload account',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kMuted)),
            const Spacer(),
            if (_uploading)
              TextButton(
                onPressed: () {
                  VideoUploader.cancel();
                  UploadTracker.i.cancel();
                },
                child: const Text('Cancel upload',
                    style: TextStyle(fontSize: 12, color: Color(0xFFFF8A8A))),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (_accounts.isEmpty)
          const Text('No UFOLOAD account yet — add one in the Settings tab.',
              style: TextStyle(fontSize: 11.5, color: kMuted))
        else
          _dropdown<int>(
            value: _accIdx < _accounts.length ? _accIdx : 0,
            items: [
              for (var i = 0; i < _accounts.length; i++)
                MapEntry(i, '${_accounts[i].name}  (${_accounts[i].masked})'),
            ],
            onChanged: (v) => setState(() => _accIdx = v ?? 0),
          ),
        if (_info != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_info!, style: const TextStyle(fontSize: 11.5, color: kMuted, height: 1.4)),
          ),

        if (_readyLinks.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: kBrand.withOpacity(0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: kBrand.withOpacity(0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Uploaded links (doosre episode ke liye)',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: kBrand)),
                const SizedBox(height: 4),
                for (final l in _readyLinks)
                  GestureDetector(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: l.split('—').last.trim()));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Link copied'), duration: Duration(seconds: 2)),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(l,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10.5, color: kText)),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Text('Seasons — year aur rating edit karne ke liye tap karo',
            style: TextStyle(fontSize: 10.5, color: kMuted)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final sn in (seasons.toList()..sort()))
              GestureDetector(
                onTap: () => _editSeason(sn),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: sn == _season ? kBrand.withOpacity(0.14) : kSurface2,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: sn == _season ? kBrand : kLine),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Season ${sn.toString().padLeft(2, '0')}',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: sn == _season ? kBrand : kText)),
                      const SizedBox(width: 6),
                      Text(_seasonMetaLabel(sn),
                          style: const TextStyle(fontSize: 9.5, color: kMuted)),
                      const SizedBox(width: 6),
                      const Icon(Icons.edit, size: 11, color: kMuted),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 18),
        const Text('Watch links', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Embed link paste karo, ya neeche se video upload karo.',
            style: TextStyle(fontSize: 11, color: kMuted)),
        const SizedBox(height: 10),
        _linkField('480p link', _w480, 'https://…480p'),
        _uploadChip(_w480, 'Upload 480p video'),
        const SizedBox(height: 12),
        _linkField('720p link', _w720, 'https://…720p'),
        _uploadChip(_w720, 'Upload 720p video'),

        const SizedBox(height: 20),
        const Text('Download links (optional)',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Sirf yahan jo daaloge wahi quality Download menu mein aayegi.',
            style: TextStyle(fontSize: 11, color: kMuted)),
        const SizedBox(height: 10),
        _linkField('480p download link', _d480, 'https://…480p.mp4'),
        const SizedBox(height: 10),
        _linkField('720p download link', _d720, 'https://…720p.mp4'),

        const SizedBox(height: 16),
        const Text('Extra info (optional)',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Episode page par ek button banega — jaise "Manga padho" ya "Review dekho".',
            style: TextStyle(fontSize: 10.5, color: kMuted, height: 1.4)),
        const SizedBox(height: 8),
        _linkField('Button text', _extraText, 'Manga padho →'),
        _linkField('Link', _extraLink, 'https://…'),

        const SizedBox(height: 18),
        SizedBox(
          height: 46,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: _save,
            child: Text(_editingId == null ? 'Save episode' : 'Update episode',
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ),
        if (_editingId != null)
          Center(
            child: TextButton(
              onPressed: _resetForm,
              child: const Text('Cancel editing', style: TextStyle(fontSize: 12, color: kMuted)),
            ),
          ),

        const SizedBox(height: 24),
        const Text('Existing episodes', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        if (episodes.isEmpty)
          const Text('No episodes yet.', style: TextStyle(fontSize: 12, color: kMuted))
        else
          for (final e in episodes) _episodeTile(e),
      ],
    );
  }

  Widget _uploadChip(TextEditingController target, String label) {
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        height: 34,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: kBrand.withOpacity(0.5)),
            foregroundColor: kBrand,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
          onPressed: _uploading ? null : () => _uploadTo(target),
          icon: const Icon(Icons.cloud_upload_outlined, size: 14),
          label: Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }

  Widget _linkField(String label, TextEditingController c, String hint) {
    return TextField(
      controller: c,
      keyboardType: TextInputType.url,
      style: const TextStyle(fontSize: 12.5),
      decoration: InputDecoration(labelText: label, hintText: hint, isDense: true),
    );
  }

  Widget _episodeTile(Episode e) {
    final watch = e.sources.map((s) => s.q).toList();
    final dls = e.downloads.map((d) => d.q).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: kSurface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: kLine),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: kBrand.withOpacity(0.15),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text('S${e.season} E${e.n}',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: kBrand)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (e.title.isNotEmpty)
                  Text(e.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final q in watch) _badge('$q · WATCH', kBrand),
                    for (final q in dls) _badge('$q · DL', const Color(0xFF7FB2FF)),
                  ],
                ),
                const SizedBox(height: 3),
                Text('👁 ${_views[e.id] ?? 0} views',
                    style: const TextStyle(fontSize: 10.5, color: kMuted)),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 17, color: kMuted),
            onPressed: () {
              setState(() {
                _season = e.season;
                _epNo.text = e.n.toString();
              });
              _syncFromExisting();
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 17, color: Color(0xFFFF8A8A)),
            onPressed: () => widget.onPublish((raw) {
              final es = List<dynamic>.from(raw['episodes'] ?? const []);
              es.removeWhere((x) => x is Map && x['id'] == e.id);
              raw['episodes'] = es;
            }, 'Episode deleted.'),
          ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Text(text,
          style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: color)),
    );
  }

  Widget _dropdown<T>({
    required T? value,
    required List<MapEntry<T, String>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: kSurface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: kLine),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          dropdownColor: kSurface,
          items: [
            for (final e in items)
              DropdownMenuItem(value: e.key, child: Text(e.value, style: const TextStyle(fontSize: 13))),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/* -------------------------------------------------------------- uploader */

class _UploaderTab extends StatefulWidget {
  const _UploaderTab();

  @override
  State<_UploaderTab> createState() => _UploaderTabState();
}

class _UploaderTabState extends State<_UploaderTab> {
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: UploadTracker.i,
      builder: (context, _) {
        final jobs = UploadTracker.i.jobs;
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
          children: [
            Row(
              children: [
                const Text('Uploads', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                const Spacer(),
                TextButton(
                  onPressed: () => UploadTracker.i.clearFinished(),
                  child: const Text('Clear finished', style: TextStyle(fontSize: 12, color: kMuted)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Upload background mein chalta rehta hai — app se bahar jaao ya screen lock karo, phir bhi chalta rahega.',
              style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.4),
            ),
            const SizedBox(height: 16),
            if (jobs.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Text('No uploads yet. Episodes tab se video upload karo.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: kMuted)),
              )
            else
              for (final j in jobs) _jobCard(j),
          ],
        );
      },
    );
  }

  Widget _jobCard(UploadJob j) {
    final done = j.status == 'done';
    final failed = j.status == 'failed';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: kSurface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: failed ? const Color(0xFFFF8A8A) : (done ? kBrand.withOpacity(0.5) : kLine)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                done ? Icons.check_circle : (failed ? Icons.error_outline : Icons.cloud_upload),
                size: 18,
                color: done ? kBrand : (failed ? const Color(0xFFFF8A8A) : kMuted),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(j.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              ),
              Text(
                done ? 'Done' : (failed ? 'Failed' : (j.status == 'cancelled' ? 'Cancelled' : '${j.percent}%')),
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: done ? kBrand : (failed ? const Color(0xFFFF8A8A) : kText)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: done ? 1 : (j.total > 0 ? j.sent / j.total : null),
              minHeight: 6,
              backgroundColor: kLine,
              valueColor: AlwaysStoppedAnimation<Color>(
                  failed ? const Color(0xFFFF8A8A) : kBrand),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(j.mb, style: const TextStyle(fontSize: 11, color: kMuted)),
              if (j.speed.isNotEmpty) ...[
                const SizedBox(width: 10),
                Text(j.speed, style: const TextStyle(fontSize: 11, color: kBrand)),
              ],
              const Spacer(),
              if (j.status == 'uploading')
                TextButton(
                  onPressed: () {
                    VideoUploader.cancel();
                    UploadTracker.i.cancel();
                  },
                  child: const Text('Cancel',
                      style: TextStyle(fontSize: 11.5, color: Color(0xFFFF8A8A))),
                )
              else if (done && j.url != null)
                const Text('Link ready', style: TextStyle(fontSize: 11, color: kBrand))
              else if (j.status == 'cancelled')
                const Text('Cancelled', style: TextStyle(fontSize: 11, color: kMuted)),
            ],
          ),
        ],
      ),
    );
  }
}

/* -------------------------------------------------------------- posts */

class _PostsTab extends StatefulWidget {
  final Library lib;
  final Future<void> Function(void Function(Map<String, dynamic>), String) onPublish;
  const _PostsTab({required this.lib, required this.onPublish});

  @override
  State<_PostsTab> createState() => _PostsTabState();
}

class _PostsTabState extends State<_PostsTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  String? _pid;
  final _caption = TextEditingController();
  final _url = TextEditingController();
  final _btnText = TextEditingController(text: '▶️ Watch Now');
  String _image = '';
  bool _busy = false;
  String? _msg;
  bool _okMsg = false;
  List<Map<String, dynamic>> _posts = [];

  @override
  void initState() {
    super.initState();
    _loadPosts();
  }

  Future<void> _loadPosts() async {
    final list = await AdminService.fetchPosts();
    if (mounted) setState(() => _posts = list);
  }

  @override
  void dispose() {
    _caption.dispose();
    _url.dispose();
    _btnText.dispose();
    super.dispose();
  }

  void _say(String m, {bool ok = false}) => setState(() {
        _msg = m;
        _okMsg = ok;
      });

  Future<void> _sendPlaylist() async {
    final pid = _pid;
    if (pid == null) return _say('Pick a playlist.');
    setState(() => _busy = true);
    final err = await AdminService.sendTelegramPost({'type': 'playlist', 'playlistId': pid});
    if (!mounted) return;
    setState(() => _busy = false);
    if (err.isEmpty) {
      _say('Post sent to Telegram ✅', ok: true);
      _loadPosts();
    } else {
      _say(err);
    }
  }

  Future<void> _pickImage() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.single.path;
    if (path == null) return;
    _say('Uploading image…');
    final url = await AdminService.uploadImage(path);
    if (!mounted) return;
    if (url.isEmpty) {
      _say('Image upload failed.');
    } else {
      setState(() => _image = url);
      _say('Image ready ✅', ok: true);
    }
  }

  Future<void> _sendCustom() async {
    if (_caption.text.trim().isEmpty) return _say('Caption likho.');
    setState(() => _busy = true);
    final err = await AdminService.sendTelegramPost({
      'type': 'custom',
      'caption': _caption.text.trim(),
      'image': _image,
      'url': _url.text.trim(),
      'buttonText': _btnText.text.trim(),
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (err.isEmpty) {
      _say('Post sent to Telegram ✅', ok: true);
      _caption.clear();
      _url.clear();
      setState(() => _image = '');
      _loadPosts();
    } else {
      _say(err);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final playlists = widget.lib.playlists;
    if (_pid == null && playlists.isNotEmpty) _pid = playlists.first.id;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
      children: [
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(_msg!,
                style: TextStyle(fontSize: 12, color: _okMsg ? kBrand : const Color(0xFFFF9D9D))),
          ),

        /* ---- playlist post ---- */
        const Text('Post a playlist', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Banner + saare episodes + buttons ke saath Telegram par jayega.',
            style: TextStyle(fontSize: 11.5, color: kMuted)),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: kSurface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: kLine),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _pid,
              isExpanded: true,
              dropdownColor: kSurface,
              items: [
                for (final p in playlists)
                  DropdownMenuItem(
                      value: p.id,
                      child: Text(p.title, style: const TextStyle(fontSize: 13))),
              ],
              onChanged: (v) => setState(() => _pid = v),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 42,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: _busy ? null : _sendPlaylist,
            icon: const Icon(Icons.send, size: 17),
            label: const Text('Send playlist post',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
          ),
        ),

        const SizedBox(height: 26),
        /* ---- custom post ---- */
        const Text('Custom post', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Apni banner image + caption + link.',
            style: TextStyle(fontSize: 11.5, color: kMuted)),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: _pickImage,
          child: Container(
            height: 130,
            decoration: BoxDecoration(
              color: kSurface2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: kLine),
              image: _image.isNotEmpty
                  ? DecorationImage(image: NetworkImage(_image), fit: BoxFit.cover)
                  : null,
            ),
            alignment: Alignment.center,
            child: _image.isEmpty
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add_photo_alternate_outlined, size: 26, color: kBrand),
                      SizedBox(height: 6),
                      Text('Banner image — 320×100 (same size everywhere)',
                          style: TextStyle(fontSize: 12, color: kMuted)),
                    ],
                  )
                : null,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _caption,
          maxLines: 4,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Caption (HTML allowed: <b>, <i>)',
            hintText: '🔥 Naya episode aa gaya!',
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _url,
          keyboardType: TextInputType.url,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Button link (optional)',
            hintText: 'https://…',
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _btnText,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(labelText: 'Button text', isDense: true),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 42,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: _busy ? null : _sendCustom,
            icon: const Icon(Icons.send, size: 17),
            label: const Text('Send custom post',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
          ),
        ),

        const SizedBox(height: 28),
        const Text('Home banners', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text(
          'Home ke bade banner mein kaun kaun dikhega. Delete karoge to woh banner carousel se hat jayega.',
          style: TextStyle(fontSize: 11, color: kMuted, height: 1.4),
        ),
        const SizedBox(height: 10),
        for (final p in widget.lib.playlists)
          Builder(builder: (context) {
            final hidden = widget.lib.home.heroHidden.contains(p.id);
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: hidden ? kLine : kBrand.withOpacity(0.5)),
              ),
              child: Row(
                children: [
                  Icon(hidden ? Icons.visibility_off_outlined : Icons.view_carousel_outlined,
                      size: 16, color: hidden ? kMuted : kBrand),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: hidden ? kMuted : kText)),
                        Text(hidden ? 'carousel se hata hua' : 'carousel mein dikh raha',
                            style: const TextStyle(fontSize: 9.5, color: kMuted)),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () => widget.onPublish((raw) {
                      final h = Map<String, dynamic>.from(raw['home'] ?? const {});
                      final list = List<dynamic>.from(h['heroHidden'] ?? const []);
                      if (hidden) {
                        list.remove(p.id);
                      } else if (!list.contains(p.id)) {
                        list.add(p.id);
                      }
                      h['heroHidden'] = list;
                      raw['home'] = h;
                    }, hidden ? 'Banner wapas: ${p.title}' : 'Banner hataya: ${p.title}'),
                    child: Icon(hidden ? Icons.add_circle_outline : Icons.delete_outline,
                        size: 17, color: hidden ? kBrand : const Color(0xFFFF7A7A)),
                  ),
                ],
              ),
            );
          }),
        for (final sl in widget.lib.home.heroSlides)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: kSurface2,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: kLine),
            ),
            child: Row(
              children: [
                const Icon(Icons.image_outlined, size: 16, color: kMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                      sl.title.isNotEmpty
                          ? sl.title
                          : (sl.type == 'custom' ? 'Custom banner' : sl.playlistId),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
                GestureDetector(
                  onTap: () => widget.onPublish((raw) {
                    final h = Map<String, dynamic>.from(raw['home'] ?? const {});
                    final slides = List<dynamic>.from(h['heroSlides'] ?? const []);
                    slides.removeWhere((x) => x is Map && x['id'] == sl.id);
                    h['heroSlides'] = slides;
                    raw['home'] = h;
                  }, 'Custom banner hataya'),
                  child: const Icon(Icons.delete_outline, size: 17, color: Color(0xFFFF7A7A)),
                ),
              ],
            ),
          ),
        if (widget.lib.home.heroHidden.isNotEmpty)
          TextButton.icon(
            onPressed: () => widget.onPublish((raw) {
              final h = Map<String, dynamic>.from(raw['home'] ?? const {});
              h['heroHidden'] = <String>[];
              raw['home'] = h;
            }, 'Saare banners wapas'),
            icon: const Icon(Icons.restore, size: 15, color: kBrand),
            label: const Text('Hataye hue banners wapas laao',
                style: TextStyle(fontSize: 11, color: kBrand)),
          ),

        const SizedBox(height: 24),
        Row(
          children: [
            const Text('Sent posts', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(onPressed: _loadPosts, child: const Text('Refresh', style: TextStyle(fontSize: 12))),
          ],
        ),
        if (_posts.isEmpty)
          const Text('Abhi tak koi post nahi.', style: TextStyle(fontSize: 12, color: kMuted))
        else
          for (final p in _posts)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kLine),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text((p['label'] ?? '').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        Text((p['at'] ?? '').toString().replaceFirst('T', ' ').split('.').first,
                            style: const TextStyle(fontSize: 10.5, color: kMuted)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFFFF8A8A)),
                    onPressed: () async {
                      final ok = await AdminService.deletePost((p['id'] ?? '').toString());
                      if (ok) _loadPosts();
                    },
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/* -------------------------------------------------------------- advertisers */

class _AdsTab extends StatefulWidget {
  const _AdsTab();

  @override
  State<_AdsTab> createState() => _AdsTabState();
}

class _AdsTabState extends State<_AdsTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  List<Map<String, dynamic>> _ads = [];
  List<Map<String, dynamic>> _requests = [];
  Map<String, int> _served = {};
  String _upi = 'lavkushkumar3258@naviaxis';
  int _minTopup = 200;
  bool _busy = false;
  String? _msg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await AdminService.fetchAdsAdmin();
    final views = await Api.fetchViews();
    final st = Map<String, dynamic>.from(data['settings'] as Map? ?? {});
    if (!mounted) return;
    setState(() {
      _ads = (data['advertisers'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      _requests = ((data['requests'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => (e['status'] ?? 'pending') == 'pending')
          .toList();
      _served = views;
      _upi = (st['upi'] ?? 'lavkushkumar3258@naviaxis').toString();
      _minTopup = (st['minTopup'] as num?)?.toInt() ?? 200;
    });
  }

  void _say(String m) => setState(() => _msg = m);

  Future<void> _status(String id, String status) async {
    setState(() => _busy = true);
    final err = await AdminService.adsAction({'action': 'status', 'id': id, 'status': status});
    if (!mounted) return;
    setState(() => _busy = false);
    if (err.isNotEmpty) return _say(err);
    _say(status == 'approved' ? 'Approved — ad live hai' : 'Status: $status');
    _load();
  }

  Future<void> _delete(String id) async {
    setState(() => _busy = true);
    await AdminService.adsAction({'action': 'delete', 'id': id});
    if (!mounted) return;
    setState(() => _busy = false);
    _load();
  }

  Future<void> _edit([Map<String, dynamic>? existing, Map<String, dynamic>? fromRequest]) async {
    final src = existing ?? fromRequest;
    final name = TextEditingController(text: (src?['name'] ?? '').toString());
    final contact = TextEditingController(text: (src?['contact'] ?? '').toString());
    final link = TextEditingController(text: (src?['link'] ?? '').toString());
    final cta = TextEditingController(text: (src?['cta'] ?? 'Visit').toString());
    final videoUrl = TextEditingController(text: (src?['videoUrl'] ?? '').toString());
    final purchased = TextEditingController(
        text: (src?['impressionsPurchased'] ?? src?['views'] ?? 5000).toString());
    final budget = TextEditingController(text: (src?['budget'] ?? src?['amount'] ?? 0).toString());
    /* admin-added ads are free — no budget field */
    String type = ['banner', 'rewarded', 'video'].contains((src?['type'] ?? '').toString())
        ? (src?['type'] ?? 'banner').toString()
        : 'banner';
    String image = (src?['image'] ?? '').toString();
    final skipCtrl = TextEditingController(
        text: (src?['skipAfter'] ?? (type == 'banner' ? 0 : 7)).toString());
    final daysCtrl = TextEditingController(
        text: (src?['days'] ?? (src?['endAt'] == null ? 30 : '30')).toString());

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 26),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(existing == null ? 'New advertiser' : 'Edit advertiser',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 14),
                _tf('Advertiser name', name, hint: 'Anime Merch Store'),
                _tf('Contact (phone / telegram)', contact),
                Row(
                  children: [
                    const Text('Type:', style: TextStyle(fontSize: 12.5, color: kMuted)),
                    const SizedBox(width: 10),
                    DropdownButton<String>(
                      value: type,
                      dropdownColor: kSurface,
                      items: const [
                        DropdownMenuItem(value: 'banner', child: Text('Banner (home card)', style: TextStyle(fontSize: 13))),
                        DropdownMenuItem(value: 'rewarded', child: Text('Video ad — no skip', style: TextStyle(fontSize: 13))),
                        DropdownMenuItem(value: 'video', child: Text('Video ad — skip after 7s', style: TextStyle(fontSize: 13))),
                      ],
                      onChanged: (v) => setLocal(() => type = v ?? 'banner'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: () async {
                    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
                    final path = picked?.files.single.path;
                    if (path == null) return;
                    final url = await AdminService.uploadImage(path);
                    if (url.isNotEmpty) setLocal(() => image = url);
                  },
                  child: Container(
                    height: 110,
                    decoration: BoxDecoration(
                      color: kSurface2,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: kLine),
                      image: image.isNotEmpty ? DecorationImage(image: NetworkImage(image), fit: BoxFit.cover) : null,
                    ),
                    alignment: Alignment.center,
                    child: image.isEmpty
                        ? const Text('Banner image — 320×100 (same size everywhere)', style: TextStyle(fontSize: 12, color: kMuted))
                        : null,
                  ),
                ),
                const SizedBox(height: 10),
                if (type != 'banner') _tf('Video ad URL (mp4)', videoUrl),
                _tf('Click link', link, hint: 'https://…'),
                _tf('Button text', cta),
                _tf('Impressions purchased', purchased, number: true),
                const SizedBox(height: 8),
                SizedBox(
                  height: 44,
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: kBrand,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: () async {
                      final err = await AdminService.adsAction({
                        'action': 'save',
                        'advertiser': {
                          'id': existing?['id'],
                          'name': name.text.trim(),
                          'contact': contact.text.trim(),
                          'type': type,
                          'image': image,
                          'videoUrl': videoUrl.text.trim(),
                          'link': link.text.trim(),
                          'cta': cta.text.trim(),
                          'status': existing?['status'] ?? 'pending',
                          'impressionsPurchased': int.tryParse(purchased.text.trim()) ?? 0,
                          'budget': int.tryParse(budget.text.trim()) ?? 0,
                        },
                      });
                      if (!ctx.mounted) return;
                      if (err.isNotEmpty) {
                        _say(err);
                        return;
                      }
                      Navigator.pop(ctx, true);
                    },
                    child: const Text('Save advertiser', style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (saved == true) {
      _say('Saved. Approve karo tab ad chalega.');
      _load();
    }
  }

  Widget _tf(String label, TextEditingController c, {String? hint, bool number = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: c,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(labelText: label, hintText: hint, isDense: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
      children: [
        Row(
          children: [
            const Text('Advertisers', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(onPressed: _load, child: const Text('Refresh', style: TextStyle(fontSize: 12))),
            TextButton.icon(
              onPressed: () => _edit(),
              icon: const Icon(Icons.add, size: 16, color: kBrand),
              label: const Text('Add', style: TextStyle(fontSize: 12, color: kBrand)),
            ),
          ],
        ),
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_msg!, style: const TextStyle(fontSize: 12, color: kBrand)),
          ),
        const Text('Approve karne ke baad hi ad app mein dikhega.',
            style: TextStyle(fontSize: 11.5, color: kMuted)),
        const SizedBox(height: 12),
        if (_requests.isNotEmpty) ...[
          const Text('Advertiser requests (verify karke approve karo)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          for (final r in _requests) _requestCard(r),
          const SizedBox(height: 18),
        ],
        if (_ads.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 30),
            child: Text('Koi advertiser nahi. Add dabao.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: kMuted)),
          )
        else
          for (final a in _ads) _card(a),
        const SizedBox(height: 24),
        const Text('Donation settings', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        TextField(
          controller: TextEditingController(text: _upi),
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(labelText: 'UPI ID', isDense: true),
          onSubmitted: (v) async {
            await AdminService.adsAction({'action': 'settings', 'settings': {'upi': v.trim()}});
            _load();
          },
        ),
        const SizedBox(height: 8),
        Text('Minimum top-up: ₹$_minTopup',
            style: const TextStyle(fontSize: 11.5, color: kMuted)),
      ],
    );
  }

  Widget _requestCard(Map<String, dynamic> r) {
    final id = (r['id'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kBrand.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: kBrand.withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text((r['name'] ?? '').toString(),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(height: 3),
          Text('${r['plan'] ?? ''}  ·  ₹${r['amount'] ?? 0}',
              style: const TextStyle(fontSize: 11, color: kMuted)),
          Text('Contact: ${r['contact'] ?? ''}',
              style: const TextStyle(fontSize: 11, color: kMuted)),
          if ((r['link'] ?? '').toString().isNotEmpty)
            Text('Link: ${r['link']}', style: const TextStyle(fontSize: 11, color: kMuted)),
          Text('Txn: ${r['txnId'] ?? ''}',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: kBrand)),
          if ((r['note'] ?? '').toString().isNotEmpty)
            Text((r['note'] ?? '').toString(), style: const TextStyle(fontSize: 11, color: kMuted)),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        await AdminService.adsAction({'action': 'request-status', 'id': id, 'status': 'approved'});
                        if (!mounted) return;
                        setState(() => _busy = false);
                        _say('Request verified — ab ad banao aur Approve karo.');
                        _load();
                        _edit(null, r);
                      },
                child: const Text('Verify ✓', style: TextStyle(fontSize: 12, color: kBrand)),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        await AdminService.adsAction({'action': 'request-status', 'id': id, 'status': 'rejected'});
                        if (!mounted) return;
                        setState(() => _busy = false);
                        _load();
                      },
                child: const Text('Reject', style: TextStyle(fontSize: 12, color: Color(0xFFFF8A8A))),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card(Map<String, dynamic> a) {
    final id = (a['id'] ?? '').toString();
    final status = (a['status'] ?? 'pending').toString();
    final bought = (a['impressionsPurchased'] as num?)?.toInt() ?? 0;
    final served = _served['ad_$id'] ?? (a['impressionsServed'] as num?)?.toInt() ?? 0;
    final left = bought - served;

    Color c = kMuted;
    if (status == 'approved') c = kBrand;
    if (status == 'rejected') c = const Color(0xFFFF8A8A);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kSurface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text((a['name'] ?? '').toString(),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: c.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: c.withOpacity(0.5)),
                ),
                child: Text(status.toUpperCase(),
                    style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: c)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('${a['type']} · ₹${a['budget'] ?? 0} · $served / $bought impressions',
              style: const TextStyle(fontSize: 11, color: kMuted)),
          Text(left > 0 ? '$left impressions bache' : 'Impressions poore ho gaye',
              style: TextStyle(fontSize: 11, color: left > 0 ? kBrand : const Color(0xFFFF8A8A))),
          const SizedBox(height: 8),
          Row(
            children: [
              if (status != 'approved')
                TextButton(
                  onPressed: _busy ? null : () => _status(id, 'approved'),
                  child: const Text('Approve', style: TextStyle(fontSize: 12, color: kBrand)),
                ),
              if (status == 'approved')
                TextButton(
                  onPressed: _busy ? null : () => _status(id, 'paused'),
                  child: const Text('Pause', style: TextStyle(fontSize: 12, color: kMuted)),
                ),
              TextButton(
                onPressed: _busy ? null : () => _edit(a),
                child: const Text('Edit', style: TextStyle(fontSize: 12, color: kMuted)),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 17, color: Color(0xFFFF8A8A)),
                onPressed: _busy ? null : () => _delete(id),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/* -------------------------------------------------------------- settings */

class _AnalyticsCard extends StatefulWidget {
  final Library lib;
  const _AnalyticsCard({required this.lib});

  @override
  State<_AnalyticsCard> createState() => _AnalyticsCardState();
}

class _AnalyticsCardState extends State<_AnalyticsCard> {
  Map<String, int> _views = {};
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    final v = await Api.fetchViews();
    if (!mounted) return;
    setState(() {
      _views = v;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final total = _views.values.fold<int>(0, (a, b) => a + b);
    final rows = _views.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final top = rows.take(8).toList();

    String label(String id) {
      for (final p in widget.lib.playlists) {
        for (final e in widget.lib.episodesOf(p.id)) {
          if (e.id == id) {
            return '${p.title.split('•').first.trim()} · S${e.season}E${e.n}';
          }
        }
      }
      return id;
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: kSurface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Analytics',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
              const Spacer(),
              GestureDetector(
                onTap: _busy ? null : _load,
                child: const Icon(Icons.refresh, size: 17, color: kMuted),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_busy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else ...[
            Row(
              children: [
                _stat('Total views', '$total'),
                const SizedBox(width: 10),
                _stat('Episodes watched', '${rows.where((e) => e.value > 0).length}'),
                const SizedBox(width: 10),
                _stat('Playlists', '${widget.lib.playlists.length}'),
              ],
            ),
            if (top.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('Top episodes',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: kMuted)),
              const SizedBox(height: 6),
              for (final r in top)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(label(r.key),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11)),
                      ),
                      const SizedBox(width: 8),
                      Text('${r.value}',
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w800, color: kBrand)),
                    ],
                  ),
                ),
            ] else
              const Text('Abhi koi view nahi aaya.',
                  style: TextStyle(fontSize: 11, color: kMuted)),
          ],
        ],
      ),
    );
  }

  Widget _stat(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: kSurface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: kLine),
        ),
        child: Column(
          children: [
            Text(value,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: kBrand)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 9, color: kMuted)),
          ],
        ),
      ),
    );
  }
}

class _SettingsTab extends StatefulWidget {
  final Library lib;
  final Future<void> Function(void Function(Map<String, dynamic>), String) onPublish;
  const _SettingsTab({required this.lib, required this.onPublish});

  @override
  State<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<_SettingsTab> with AutomaticKeepAliveClientMixin {
  Future<void> _editCollection(HomeCollection? existing) async {
    final title = TextEditingController(text: existing?.title ?? '');
    final picked = <String>{...?existing?.ids};
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: kSurface,
          title: Text(existing == null ? 'New collection' : 'Edit collection',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: title,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                      labelText: 'Title', hintText: 'Binge-worthy', isDense: true),
                ),
                const SizedBox(height: 12),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Playlists chuno',
                      style: TextStyle(fontSize: 11, color: kMuted)),
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        for (final p in widget.lib.playlists)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            activeColor: kBrand,
                            value: picked.contains(p.id),
                            title: Text(p.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5)),
                            onChanged: (v) => setLocal(() {
                              if (v == true) {
                                picked.add(p.id);
                              } else {
                                picked.remove(p.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final t = title.text.trim();
    if (t.isEmpty || picked.isEmpty) return;
    widget.onPublish((raw) {
      final h = Map<String, dynamic>.from(raw['home'] ?? const {});
      final list = List<dynamic>.from(h['collections'] ?? const []);
      list.removeWhere((x) => x is Map && x['title'] == (existing?.title ?? t));
      list.add({'title': t, 'ids': picked.toList()});
      h['collections'] = list;
      raw['home'] = h;
    }, 'Collection saved');
  }


  @override
  bool get wantKeepAlive => true;

  late final _tabs = TextEditingController(text: widget.lib.home.tabs.join(', '));
  late final _cats = TextEditingController(text: widget.lib.home.categories.join(', '));
  late final _secs = TextEditingController(
    text: widget.lib.home.sections.map((s) => '${s.title} | ${s.source} | ${s.limit}').join('\n'),
  );
  late final _ann = TextEditingController(text: widget.lib.home.announcement);
  final _accName = TextEditingController();
  final _accKey = TextEditingController();
  List<UfoAccount> _ufo = [];
  bool _ufoLoaded = false;
  List<Map<String, dynamic>> _reports = [];
  late String _heroId = widget.lib.home.heroId;

  @override
  void initState() {
    super.initState();
    UfoloadService.accounts().then((l) {
      if (mounted) setState(() {
        _ufo = l;
        _ufoLoaded = true;
      });
    });
  }

  @override
  void dispose() {
    _accName.dispose();
    _accKey.dispose();
    super.dispose();
  }

  String _playlistTitle(String id) {
    for (final p in widget.lib.playlists) {
      if (p.id == id) return p.title;
    }
    return 'Playlist';
  }

  void _saveSlides(List<Map<String, dynamic>> slides) {
    widget.onPublish((raw) {
      final prev = (raw['home'] is Map) ? Map<String, dynamic>.from(raw['home'] as Map) : <String, dynamic>{};
      raw['home'] = {...prev, 'heroSlides': slides};
    }, 'Home banner saved.');
  }

  List<Map<String, dynamic>> _currentSlides() => widget.lib.home.heroSlides
      .map((s) => {
            'id': s.id,
            'type': s.type,
            'playlistId': s.playlistId,
            'image': s.image,
            'title': s.title,
            'subtitle': s.subtitle,
            'url': s.url,
          })
      .toList();

  void _removeSlide(String id) {
    final list = _currentSlides()..removeWhere((s) => s['id'] == id);
    _saveSlides(list);
  }

  Future<void> _addSlideFromPlaylist(BuildContext context) async {
    if (widget.lib.playlists.isEmpty) return;
    String pid = widget.lib.playlists.first.id;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Banner from playlist', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: DropdownButton<String>(
          value: pid,
          isExpanded: true,
          dropdownColor: kSurface,
          items: [
            for (final p in widget.lib.playlists)
              DropdownMenuItem(value: p.id, child: Text(p.title, style: const TextStyle(fontSize: 13))),
          ],
          onChanged: (v) => pid = v ?? pid,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true) return;
    final list = _currentSlides()
      ..add({
        'id': 'h${DateTime.now().millisecondsSinceEpoch}',
        'type': 'playlist',
        'playlistId': pid,
        'image': '',
        'title': '',
        'subtitle': '',
        'url': '',
      });
    _saveSlides(list);
  }

  Future<void> _addCustomSlide(BuildContext context) async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.single.path;
    if (path == null) return;
    final url = await AdminService.uploadImage(path);
    if (!mounted) return;
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Image upload failed.')),
      );
      return;
    }
    final title = TextEditingController();
    final link = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Custom banner', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(labelText: 'Title', isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: link,
              keyboardType: TextInputType.url,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                  labelText: 'Link (optional)', hintText: 'https://…', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true) return;
    final list = _currentSlides()
      ..add({
        'id': 'h${DateTime.now().millisecondsSinceEpoch}',
        'type': 'custom',
        'playlistId': '',
        'image': url,
        'title': title.text.trim(),
        'subtitle': '',
        'url': link.text.trim(),
      });
    _saveSlides(list);
  }

  Future<void> _backup(BuildContext context) async {
    final accs = await UfoloadService.accounts();
    final data = {
      'publishKey': AdminService.currentKey,
      'accounts': accs.map((a) => {'name': a.name, 'key': a.key}).toList(),
    };
    final code = base64Encode(utf8.encode(jsonEncode(data)));
    if (!context.mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Backup code', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Isse kahin save kar lo (notes, Telegram saved messages).',
                style: TextStyle(fontSize: 12, color: kMuted)),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kLine),
              ),
              child: SelectableText(code,
                  maxLines: 6,
                  style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: kText)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Copied — save it somewhere safe.')),
              );
            },
            child: const Text('Copy'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Future<void> _restore(BuildContext context) async {
    final ctrl = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Restore keys', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: TextField(
          controller: ctrl,
          maxLines: 4,
          style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
          decoration: const InputDecoration(hintText: 'Paste the backup code', isDense: true),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restore')),
        ],
      ),
    );
    if (go != true) return;
    try {
      final j = jsonDecode(utf8.decode(base64Decode(ctrl.text.trim())));
      final list = <UfoAccount>[];
      for (final a in (j['accounts'] as List? ?? const [])) {
        if (a is Map) list.add(UfoAccount(name: (a['name'] ?? 'Account').toString(), key: (a['key'] ?? '').toString()));
      }
      await UfoloadService.saveAccounts(list);
      final pk = (j['publishKey'] ?? '').toString();
      if (pk.isNotEmpty) await AdminService.saveKey(pk);
      if (!mounted) return;
      setState(() => _ufo = list);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restored ${list.length} account(s).')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invalid backup code.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
      children: [
        _AnalyticsCard(lib: widget.lib),
        const SizedBox(height: 18),
        const Text('Home layout — app + website',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        TextField(
          controller: _tabs,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(labelText: 'Tabs (comma separated)', isDense: true),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _cats,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(labelText: 'Categories (comma separated)', isDense: true),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _secs,
          maxLines: 5,
          style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace'),
          decoration: const InputDecoration(
            labelText: 'Sections — one per line: Title | source | limit',
            hintText: 'Trending Now 🔥 | recent | 12',
            isDense: true,
          ),
        ),
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('source: recent · rating · featured · continue · genre:Action',
              style: TextStyle(fontSize: 11, color: kMuted)),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _ann,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Announcement banner (home)',
            hintText: 'Har Friday naya episode',
            isDense: true,
          ),
        ),
        const SizedBox(height: 14),
        const Text('Hero playlist (big banner)',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kMuted)),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: kSurface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: kLine),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: widget.lib.playlists.any((p) => p.id == _heroId) ? _heroId : '',
              isExpanded: true,
              dropdownColor: kSurface,
              items: [
                const DropdownMenuItem(value: '', child: Text('Auto (featured)', style: TextStyle(fontSize: 13))),
                for (final p in widget.lib.playlists)
                  DropdownMenuItem(value: p.id, child: Text(p.title, style: const TextStyle(fontSize: 13))),
              ],
              onChanged: (v) => setState(() => _heroId = v ?? ''),
            ),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 46,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: Colors.black,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () {
              final tabs = _tabs.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
              final cats = _cats.text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
              final secs = <Map<String, dynamic>>[];
              for (final line in _secs.text.split('\n')) {
                final parts = line.split('|').map((e) => e.trim()).toList();
                if (parts.isEmpty || parts[0].isEmpty) continue;
                secs.add({
                  'title': parts[0],
                  'source': parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'recent',
                  'limit': parts.length > 2 ? (int.tryParse(parts[2]) ?? 10) : 10,
                });
              }
              widget.onPublish((raw) {
                final prev = (raw['home'] is Map) ? Map<String, dynamic>.from(raw['home'] as Map) : <String, dynamic>{};
                raw['home'] = {
                  ...prev,
                  'tabs': tabs,
                  'categories': cats,
                  'sections': secs,
                  'announcement': _ann.text.trim(),
                  'heroId': _heroId,
                };
              }, 'Home layout saved.');
            },
            child: const Text('Save home layout', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ),
        const SizedBox(height: 30),
        const Text('UFOLOAD accounts',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text(
          'Har account ka apna free quota hota hai — jitne chaho add karo, upload karte waqt chun lo.',
          style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.4),
        ),
        const SizedBox(height: 12),
        if (!_ufoLoaded)
          const Text('Loading…', style: TextStyle(fontSize: 12, color: kMuted))
        else if (_ufo.isEmpty)
          const Text('No account added yet.', style: TextStyle(fontSize: 12, color: kMuted))
        else
          for (var i = 0; i < _ufo.length; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: kLine),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_ufo[i].name,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                        Text(_ufo[i].masked,
                            style: const TextStyle(fontSize: 11, color: kMuted)),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18, color: Color(0xFFFF8A8A)),
                    onPressed: () async {
                      await UfoloadService.removeAccount(i);
                      final l = await UfoloadService.accounts();
                      if (mounted) setState(() => _ufo = l);
                    },
                  ),
                ],
              ),
            ),
        const SizedBox(height: 10),
        TextField(
          controller: _accName,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'Account name',
            hintText: 'Account 2',
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _accKey,
          obscureText: true,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            labelText: 'API key (ufo_…)',
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 42,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: kBrand.withOpacity(0.6)),
              foregroundColor: kBrand,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.add, size: 17),
            label: const Text('Add account', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            onPressed: () async {
              if (_accKey.text.trim().isEmpty) return;
              await UfoloadService.addAccount(_accName.text, _accKey.text);
              _accName.clear();
              _accKey.clear();
              final l = await UfoloadService.accounts();
              if (mounted) setState(() => _ufo = l);
            },
          ),
        ),
        const SizedBox(height: 30),
        Row(
          children: [
            const Text('Broken link reports',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(
              onPressed: () async {
                final r = await Api.fetchReports(AdminService.currentKey);
                if (mounted) setState(() => _reports = r);
              },
              child: const Text('Load', style: TextStyle(fontSize: 12, color: kBrand)),
            ),
          ],
        ),
        if (_reports.isEmpty)
          const Text('No reports loaded. Tap Load.',
              style: TextStyle(fontSize: 11.5, color: kMuted))
        else
          for (final r in _reports.take(20))
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kLine),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${r['playlistId']} · ${r['episodeId']}',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                  if ((r['note'] ?? '').toString().isNotEmpty)
                    Text(r['note'].toString(),
                        style: const TextStyle(fontSize: 11, color: kMuted)),
                  Text(r['at'].toString(),
                      style: const TextStyle(fontSize: 10, color: kMuted)),
                ],
              ),
            ),
        const SizedBox(height: 28),
        Row(
          children: [
            const Text('Home banner',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            const Spacer(),
            Switch(
              value: widget.lib.home.heroEnabled,
              activeColor: kBrand,
              onChanged: (v) => widget.onPublish((raw) {
                final prev = Map<String, dynamic>.from(raw['home'] ?? const {});
                prev['heroEnabled'] = v;
                raw['home'] = prev;
              }, v ? 'Home banner ON' : 'Home banner OFF'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text('Band karoge to home par bada banner nahi dikhega — seedha sections aayenge.',
            style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.4)),
        const SizedBox(height: 14),
        Row(
          children: [
            const Text('Collections',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton.icon(
              onPressed: () => _editCollection(null),
              icon: const Icon(Icons.add, size: 15, color: kBrand),
              label: const Text('Add', style: TextStyle(fontSize: 11.5, color: kBrand)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text('Home par apni rows banao — "Binge-worthy", "New this month" waghaira.',
            style: TextStyle(fontSize: 11, color: kMuted, height: 1.4)),
        const SizedBox(height: 8),
        for (final c in widget.lib.home.collections)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: kSurface2,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: kLine),
            ),
            child: Row(
              children: [
                const Icon(Icons.collections_bookmark_outlined, size: 16, color: kMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      Text('${c.ids.length} playlists',
                          style: const TextStyle(fontSize: 9.5, color: kMuted)),
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: () => _editCollection(c),
                  child: const Icon(Icons.edit, size: 15, color: kMuted),
                ),
                const SizedBox(width: 12),
                GestureDetector(
                  onTap: () => widget.onPublish((raw) {
                    final h = Map<String, dynamic>.from(raw['home'] ?? const {});
                    final list = List<dynamic>.from(h['collections'] ?? const []);
                    list.removeWhere((x) => x is Map && x['title'] == c.title);
                    h['collections'] = list;
                    raw['home'] = h;
                  }, 'Collection hataya'),
                  child: const Icon(Icons.delete_outline, size: 17, color: Color(0xFFFF7A7A)),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),

        const Text('Home banner slides', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Home ke bade banner mein jo dikhe — playlist se ya apni image+link se.',
            style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.4)),
        const SizedBox(height: 10),
        for (final sl in widget.lib.home.heroSlides)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: kSurface2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: kLine),
            ),
            child: Row(
              children: [
                Icon(sl.type == 'custom' ? Icons.image : Icons.play_circle_outline,
                    size: 16, color: kBrand),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    sl.type == 'custom'
                        ? (sl.title.isEmpty ? 'Custom banner' : sl.title)
                        : _playlistTitle(sl.playlistId),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 17, color: Color(0xFFFF8A8A)),
                  onPressed: () => _removeSlide(sl.id),
                ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: kBrand.withOpacity(0.55)),
                  foregroundColor: kBrand,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('From playlist', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                onPressed: () => _addSlideFromPlaylist(context),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: kBrand.withOpacity(0.55)),
                  foregroundColor: kBrand,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                label: const Text('Custom banner', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                onPressed: () => _addCustomSlide(context),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        const Text('Backup & restore',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text(
          'Reinstall karne par Android app ka data delete kar deta hai. Yeh code save kar lo — '
          'naye install par paste karke saari keys wapas aa jayengi.',
          style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.4),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: kBrand.withOpacity(0.55)),
                  foregroundColor: kBrand,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.save_alt, size: 17),
                label: const Text('Backup keys', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                onPressed: () => _backup(context),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: kBrand.withOpacity(0.55)),
                  foregroundColor: kBrand,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                icon: const Icon(Icons.restore, size: 17),
                label: const Text('Restore keys', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                onPressed: () => _restore(context),
              ),
            ),
          ],
        ),
        const SizedBox(height: 26),
        const Text('About the app icon',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        const Text(
          'Android does not allow changing the launcher icon from inside the app — the icon is part of the APK. '
          'To use a new icon, the app has to be rebuilt; every user then gets it through the in-app update prompt.',
          style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.5),
        ),
      ],
    );
  }
}
