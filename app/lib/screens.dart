import 'dart:convert';
import 'dart:ui' as ui;
import 'dart:io';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/rendering.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'ads.dart';
import 'admin.dart';
import 'advertise.dart';
import 'api.dart';
import 'firebase_service.dart';
import 'media.dart';
import 'models.dart';
import 'scope.dart';
import 'store.dart';
import 'update.dart';
import 'ui.dart';

/* ------------------------------------------------------------------ home */

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 3; // Anime
  UpdateInfo? _update;
  AdItem? _ad;
  AdItem? _smallAd;
  Timer? _adRotate;
  List<AdItem> _liveAds = [];
  bool _adCounted = false;
  List<Playlist> _trending = [];

  @override
  void initState() {
    super.initState();
    UpdateService.check().then((info) {
      if (mounted && info != null) setState(() => _update = info);
    });
    _loadTrending();
    _refreshAd();
    _adRotate = Timer.periodic(const Duration(minutes: 2), (_) => _nextAd());
  }

  bool _adBusy = false;

  /// Moves to the next live banner (every 2 minutes).
  void _nextAd() {
    if (_liveAds.length < 2) return;
    final i = _liveAds.indexWhere((a) => a.id == _ad?.id);
    final next = _liveAds[(i + 1) % _liveAds.length];
    if (!mounted || next.id == _ad?.id) return;
    setState(() {
      _ad = next;
      _smallAd = next;
    });
    Api.countAdView(next.id);
  }

  Future<void> _refreshAd() async {
    if (_adBusy) return;
    _adBusy = true;
    try {
      final list = await Api.fetchAds();
      if (!mounted) return;
      final live = list.where((a) => a.isLive && !a.isVideo).toList();
      _liveAds = live;
      if (live.isEmpty) {
        if (_ad != null || _smallAd != null) {
          setState(() {
            _ad = null;
            _smallAd = null;
          });
        }
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getString('last_banner_ad') ?? '';
      final pick = live.firstWhere((a) => a.id != last, orElse: () => live.first);
      if (_ad?.id == pick.id) return; /* nothing new — no rebuild, no extra count */
      await prefs.setString('last_banner_ad', pick.id);
      if (!mounted) return;
      setState(() {
        _ad = pick;
        _smallAd = pick;
      });
      Api.countAdView(pick.id);
    } finally {
      _adBusy = false;
    }
  }

  void _oldFetchAds() {
    Api.fetchAds().then((list) async {
      if (!mounted || list.isEmpty) return;
      final live = list.where((a) => a.isLive && !a.isVideo).toList();
      if (live.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getString('last_banner_ad') ?? '';
      var pick = live.firstWhere((a) => a.id != last, orElse: () => live.first);
      await prefs.setString('last_banner_ad', pick.id);
      if (!mounted) return;
      setState(() => _ad = pick);
      Api.countAdView(pick.id);
      if (!_adCounted) {
        _adCounted = true;
        Api.countView('ad_${list.first.id}');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = LibScope.of(context);
    final lib = scope.library;

    return Scaffold(
      body: RefreshIndicator(
        color: kBrand,
        backgroundColor: kSurface,
        onRefresh: scope.reload,
        child: _body(context, scope, lib),
      ),
    );
  }

  Future<void> _loadTrending() async {
    final views = await Api.fetchViews();
    if (!mounted) return;
    final lib = LibScope.of(context).library;
    if (lib == null) return;
    final score = <String, int>{};
    for (final p in lib.playlists) {
      var sum = 0;
      for (final e in lib.episodesOf(p.id)) {
        sum += views[e.id] ?? 0;
      }
      score[p.id] = sum;
    }
    final list = List<Playlist>.from(lib.playlists)
      ..sort((a, b) => (score[b.id] ?? 0).compareTo(score[a.id] ?? 0));
    final nonZero = list.where((p) => (score[p.id] ?? 0) > 0).toList();
    setState(() => _trending = nonZero);
  }

  Widget _body(BuildContext context, LibScope scope, Library? lib) {
    _refreshAd(); /* paused/deleted ads disappear without a restart */
    if (scope.loading && lib == null) {
      return ListView(
        padding: const EdgeInsets.only(top: 14),
        children: const [
          ShimmerBox(height: 200, radius: 0),
          SizedBox(height: 16),
          ShimmerRow(),
          SizedBox(height: 10),
          ShimmerRow(),
        ],
      );
    }
    if (lib == null) {
      return ListView(children: [
        const SizedBox(height: 120),
        EmptyState(
          icon: Icons.cloud_off,
          title: 'Could not load the library',
          message: scope.error ?? 'Check your internet connection and try again.',
          action: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kBrand, foregroundColor: Colors.black),
            onPressed: () => scope.reload(),
            child: const Text('Retry'),
          ),
        ),
      ]);
    }
    if (lib.playlists.isEmpty) {
      return ListView(children: const [
        SizedBox(height: 120),
        EmptyState(
          icon: Icons.movie_filter_outlined,
          title: 'Nothing here yet',
          message: 'Playlists added on the website appear here automatically.',
        ),
      ]);
    }

    final layout = lib.home;
    final tabs = layout.tabs;
    final tabIndex = _tab < tabs.length ? _tab : 0;

    final featured = lib.playlists.where((p) => p.featured).toList();
    final pinned = layout.heroId.isEmpty
        ? null
        : lib.playlists.where((p) => p.id == layout.heroId).cast<Playlist?>().firstWhere((p) => true, orElse: () => null);
    final hero = pinned ?? (featured.isNotEmpty ? featured.first : lib.playlists.first);
    final ordered = List<Playlist>.from(lib.playlists);
    final hasOrder = ordered.any((p) => p.order >= 0);
    if (hasOrder) {
      ordered.sort((a, b) {
        final ao = a.order < 0 ? 9999 : a.order;
        final bo = b.order < 0 ? 9999 : b.order;
        return ao.compareTo(bo);
      });
    } else {
      ordered.sort((a, b) => b.year.compareTo(a.year));
    }
    final recent = ordered;
    final top = List<Playlist>.from(lib.playlists)..sort((a, b) => b.rating.compareTo(a.rating));

    List<Playlist> poolFor(String source) {
      if (source == 'rating') return top;
      if (source == 'featured') return featured.isEmpty ? recent : featured;
      if (source.startsWith('genre:')) {
        final g = source.substring(6).toLowerCase();
        final hit = lib.playlists
            .where((p) => p.genres.any((x) => x.toLowerCase() == g))
            .toList();
        return hit.isEmpty ? recent : hit;
      }
      return recent;
    }

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        /* search + tabs */
        SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                child: Row(
                  children: [
                    const Expanded(
                      child: IgnorePointer(
                        child: TextField(
                          enabled: false,
                          style: TextStyle(fontSize: 13),
                          decoration: InputDecoration(
                            hintText: 'Search anime, movies…',
                            prefixIcon: Icon(Icons.search, size: 19, color: kMuted),
                            contentPadding: EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    IconButton(
                      icon: const Icon(Icons.menu, color: kText),
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  itemCount: tabs.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 18),
                  itemBuilder: (context, i) {
                    final on = i == tabIndex;
                    return GestureDetector(
                      onTap: () => setState(() => _tab = i),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(tabs[i],
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                                  color: on ? kText : kMuted)),
                          const SizedBox(height: 5),
                          Container(
                            height: 2.5,
                            width: 18,
                            decoration: BoxDecoration(
                              color: on ? kBrand : Colors.transparent,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),

        if (_update != null) UpdateBanner(info: _update!),
        Builder(builder: (context) {
          final scope = LibScope.of(context);
          final offline = scope.error != null && scope.library == null;
          if (!offline) return const SizedBox.shrink();
          return Container(
            margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF3A2A12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF7A5A24)),
            ),
            child: Row(
              children: [
                const Icon(Icons.wifi_off, size: 16, color: Color(0xFFFFC06B)),
                const SizedBox(width: 9),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Internet nahi hai / No internet',
                          style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFFFFD79A))),
                      SizedBox(height: 2),
                      Text('Videos tab se downloaded videos dekho.',
                          style: TextStyle(fontSize: 10.5, color: Color(0xFFD9B87E))),
                    ],
                  ),
                ),
                GestureDetector(
                  onTap: () => scope.reload(),
                  child: const Icon(Icons.refresh, size: 17, color: Color(0xFFFFC06B)),
                ),
              ],
            ),
          );
        }),
        if (layout.announcement.trim().isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: kBrand.withOpacity(0.13),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: kBrand.withOpacity(0.45)),
            ),
            child: Text('📢  ${layout.announcement}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
        const SizedBox(height: 10),
        if (_ad != null) AdBanner(ad: _ad!),
        if (!layout.heroEnabled)
          const SizedBox.shrink()
        else
        Builder(builder: (context) {
          /* custom slides first; playlists fill in, minus the ones hidden
             from the admin Posts tab */
          final custom = layout.heroSlides;
          final auto = lib.playlists
              .where((p) => !layout.heroHidden.contains(p.id))
              .map((p) => HeroSlide(id: 'p_${p.id}', type: 'playlist', playlistId: p.id))
              .toList();
          /* custom banners first, then every playlist that is not hidden —
             a newly created playlist always reaches the carousel */
          final seen = <String>{};
          final slides = <HeroSlide>[];
          for (final sl in custom) {
            if (sl.type == 'playlist' && sl.playlistId.isNotEmpty) {
              if (!seen.add(sl.playlistId)) continue;
            }
            slides.add(sl);
          }
          for (final sl in auto) {
            if (seen.add(sl.playlistId)) slides.add(sl);
          }
          /* even a single slide uses the carousel, so the banner you see is
             always the one configured — never a random "featured" fallback */
          if (slides.isNotEmpty) return _HeroSlides(slides: slides, library: lib);
          return _HeroCard(playlist: hero, library: lib);
        }),

        /* categories */
        const SectionTitle('Categories'),
        SizedBox(
          height: 40,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: layout.categories.length,
            itemBuilder: (context, i) {
              const colors = [
                Color(0xFF2BD97C), Color(0xFF2B4C7E), Color(0xFF7E4A2B),
                Color(0xFF5E2B7E), Color(0xFF2B7E6E), Color(0xFF7E2B4A),
              ];
              return _CountryTile(layout.categories[i], colors[i % colors.length]);
            },
          ),
        ),

        /* admin-made collections ("Binge-worthy", "New this month", …) */
        ...layout.collections.expand((c) {
          final items = <Playlist>[];
          for (final id in c.ids) {
            final p = lib.playlists.where((x) => x.id == id).cast<Playlist?>().firstWhere(
                  (x) => true,
                  orElse: () => null,
                );
            if (p != null) items.add(p);
          }
          if (items.isEmpty) return <Widget>[];
          return <Widget>[
            SectionTitle(c.title, trailing: _SeeAll()),
            _Row(items: items, library: lib),
          ];
        }),

        /* real views decide the order */
        if (_trending.isNotEmpty) ...[
          SectionTitle('Trending this week', trailing: _SeeAll()),
          _Row(items: _trending.take(10).toList(), library: lib),
          if (_smallAd != null) AdBanner(ad: _smallAd!, small: true),
        ],

        /* admin-controlled rows */
        ...layout.sections.expand((sec) {
          final items = poolFor(sec.source);
          if (items.isEmpty) return <Widget>[];
          final take = items.length > sec.limit ? items.sublist(0, sec.limit) : items;
          return <Widget>[
            SectionTitle(sec.title, trailing: _SeeAll()),
            _Row(items: take, library: lib),
            if (_smallAd != null) AdBanner(ad: _smallAd!, small: true),
          ];
        }),

        const SizedBox(height: 10),
        const StartioBanner(),
        const SizedBox(height: 20),
      ],
    );
  }
}

class _SeeAll extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {},
      child: const Row(children: [
        Text('All', style: TextStyle(fontSize: 12, color: kMuted)),
        Icon(Icons.chevron_right, size: 16, color: kMuted),
      ]),
    );
  }
}

class _CountryTile extends StatelessWidget {
  final String label;
  final Color color;
  const _CountryTile(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [color.withOpacity(0.55), kSurface2]),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

/// Full-width banner ad — the whole image is shown, nothing cropped.
class AdBanner extends StatelessWidget {
  final AdItem ad;
  final EdgeInsets margin;
  final bool small;
  const AdBanner({super.key, required this.ad, this.margin = const EdgeInsets.fromLTRB(14, 6, 14, 6), this.small = false});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        if (ad.link.isNotEmpty) {
          launchUrl(Uri.parse(ad.link), mode: LaunchMode.externalApplication);
        }
      },
      child: Container(
        margin: margin,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine),
        ),
        child: Stack(
          children: [
            /* small strip = fixed height and cropped; large = whole image */
            SizedBox(
              width: double.infinity,
              height: small ? 64 : null,
              child: AppImage(
                src: ad.image,
                fit: small ? BoxFit.cover : BoxFit.contain,
                cacheWidth: small ? 800 : 1200,
              ),
            ),
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('Ad',
                    style: TextStyle(fontSize: 8.5, color: Colors.white70, fontWeight: FontWeight.w700)),
              ),
            ),
            if (ad.cta.isNotEmpty)
              Positioned(
                right: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: kBrand,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(ad.cta,
                      style: const TextStyle(
                          fontSize: 10.5, fontWeight: FontWeight.w900, color: Colors.black)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SponsorCard extends StatelessWidget {
  final AdItem ad;
  const _SponsorCard({required this.ad});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        if (ad.link.isNotEmpty) launchUrl(Uri.parse(ad.link), mode: LaunchMode.externalApplication);
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 46,
                height: 46,
                child: AppImage(src: ad.image, cacheWidth: 140, fallback: Container(color: kLine)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ad.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  const Text('Sponsored',
                      style: TextStyle(fontSize: 9.5, color: kMuted, letterSpacing: .4)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kBrand.withOpacity(0.5)),
              ),
              child: Text(ad.cta,
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: kBrand)),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroSlides extends StatefulWidget {
  final List<HeroSlide> slides;
  final Library library;
  const _HeroSlides({required this.slides, required this.library});

  @override
  State<_HeroSlides> createState() => _HeroSlidesState();
}

class _HeroSlidesState extends State<_HeroSlides> with SingleTickerProviderStateMixin {
  final _pc = PageController(viewportFraction: 1.0);
  int _page = 0;
  late final AnimationController _ken = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat(reverse: true);

  Timer? _auto;

  @override
  void initState() {
    super.initState();
    _startAuto();
  }

  void _startAuto() {
    _auto?.cancel();
    if (widget.slides.length < 2) return;
    _auto = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || !_pc.hasClients) return;
      final next = (_page + 1) % widget.slides.length;
      _pc.animateToPage(next,
          duration: const Duration(milliseconds: 550), curve: Curves.easeInOut);
    });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _ken.dispose();
    _pc.dispose();
    super.dispose();
  }

  void _open(HeroSlide slide) {
    if (slide.type == 'custom') {
      if (slide.url.isNotEmpty) launchUrl(Uri.parse(slide.url), mode: LaunchMode.externalApplication);
      return;
    }
    final pl = widget.library.playlists.where((p) => p.id == slide.playlistId).cast<Playlist?>().firstWhere(
          (p) => true,
          orElse: () => null,
        );
    if (pl == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: pl.id)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 430,
          child: PageView.builder(
            controller: _pc,
            itemCount: widget.slides.length,
            onPageChanged: (i) {
              setState(() => _page = i);
              _startAuto(); /* manual swipe restarts the timer */
            },
            itemBuilder: (context, i) {
              final slide = widget.slides[i];
              Playlist? pl;
              if (slide.type != 'custom') {
                for (final p in widget.library.playlists) {
                  if (p.id == slide.playlistId) pl = p;
                }
              }
              /* custom slide image > playlist banner > playlist poster */
              final image = slide.image.isNotEmpty
                  ? slide.image
                  : (pl == null ? '' : (pl.banner.isNotEmpty ? pl.banner : pl.thumb));
              final title = slide.title.isNotEmpty ? slide.title : (pl?.title ?? '');
              final sub = slide.subtitle.isNotEmpty
                  ? slide.subtitle
                  : (pl == null ? '' : '${pl.year} · ${pl.genres.take(2).join(', ')}');

              return GestureDetector(
                onTap: () => _open(slide),
                child: Container(
                  margin: EdgeInsets.zero,
                  decoration: const BoxDecoration(color: kSurface2),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      /* blurred backdrop so the whole banner fits without cropping */
                      AppImage(src: image, cacheWidth: 900, fallback: Container(color: kSurface2)),
                      DecoratedBox(
                        decoration: BoxDecoration(color: Colors.black.withOpacity(0.35)),
                      ),
                      AnimatedBuilder(
                        animation: _ken,
                        builder: (context, child) => Transform.scale(
                          scale: 1.0 + 0.06 * _ken.value,
                          child: child,
                        ),
                        child: AppImage(
                          src: image,
                          fit: BoxFit.contain,
                          cacheWidth: 1200,
                          fallback: const SizedBox.shrink(),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, kBg.withOpacity(0.35), kBg],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 14,
                        right: 14,
                        bottom: 14,
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 20, fontWeight: FontWeight.w900, height: 1.2)),
                                  if (sub.isNotEmpty)
                                    Text(sub,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11.5, color: kMuted)),
                                ],
                              ),
                            ),
                            Container(
                              width: 50,
                              height: 50,
                              decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                              child: Icon(
                                slide.type == 'custom' ? Icons.open_in_new : Icons.play_arrow,
                                color: Colors.black,
                                size: 24,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.slides.length; i++)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _page ? 16 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == _page ? kBrand : kLine,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _HeroCard extends StatelessWidget {
  final Playlist playlist;
  final Library library;
  const _HeroCard({required this.playlist, required this.library});

  @override
  Widget build(BuildContext context) {
    final img = playlist.banner.isNotEmpty ? playlist.banner : playlist.thumb;
    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: playlist.id)),
      ),
      child: Stack(
        children: [
          AspectRatio(
            aspectRatio: 16 / 10,
            child: AppImage(src: img, cacheWidth: 900, fallback: Container(color: kSurface2)),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, kBg.withOpacity(0.9)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 10,
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: kSurface.withOpacity(0.92),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 44,
                      height: 58,
                      child: AppImage(src: playlist.thumb, cacheWidth: 200,
                          fallback: Container(color: kSurface2)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(playlist.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 3),
                        Text(
                          [if (playlist.year > 0) '${playlist.year}', 'Anime'].join(' · '),
                          style: const TextStyle(fontSize: 11, color: kMuted),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      final eps = library.episodesOf(playlist.id);
                      if (eps.isEmpty) return;
                      Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => PlayerScreen(playlist: playlist, episodes: eps, index: 0),
                      ));
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                      child: const Icon(Icons.play_arrow, size: 20, color: Colors.black),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final List<Playlist> items;
  final Library library;
  const _Row({required this.items, required this.library});

  @override
  Widget build(BuildContext context) {
    /* two rows, scrolling sideways */
    const cardW = 118.0;
    const cardH = 248.0;
    return SizedBox(
      height: cardH * 2 + 12,
      child: GridView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 12,
          childAspectRatio: cardW / cardH,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) => PosterCard(
          playlist: items[i],
          width: cardW,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: items[i].id)),
          ),
        ),
      ),
    );
  }
}

class _SeeAll extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {},
      child: const Row(children: [
        Text('All', style: TextStyle(fontSize: 12, color: kMuted)),
        Icon(Icons.chevron_right, size: 16, color: kMuted),
      ]),
    );
  }
}

class _CountryTile extends StatelessWidget {
  final String label;
  final Color color;
  const _CountryTile(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [color.withOpacity(0.55), kSurface2]),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

/// Full-width banner ad — the whole image is shown, nothing cropped.
class AdBanner extends StatelessWidget {
  final AdItem ad;
  final EdgeInsets margin;
  final bool small;
  const AdBanner({super.key, required this.ad, this.margin = const EdgeInsets.fromLTRB(14, 6, 14, 6), this.small = false});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        if (ad.link.isNotEmpty) {
          launchUrl(Uri.parse(ad.link), mode: LaunchMode.externalApplication);
        }
      },
      child: Container(
        margin: margin,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine),
        ),
        child: Stack(
          children: [
            /* small strip = fixed height and cropped; large = whole image */
            SizedBox(
              width: double.infinity,
              height: small ? 64 : null,
              child: AppImage(
                src: ad.image,
                fit: small ? BoxFit.cover : BoxFit.contain,
                cacheWidth: small ? 800 : 1200,
              ),
            ),
            Positioned(
              left: 8,
              top: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('Ad',
                    style: TextStyle(fontSize: 8.5, color: Colors.white70, fontWeight: FontWeight.w700)),
              ),
            ),
            if (ad.cta.isNotEmpty)
              Positioned(
                right: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: kBrand,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(ad.cta,
                      style: const TextStyle(
                          fontSize: 10.5, fontWeight: FontWeight.w900, color: Colors.black)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SponsorCard extends StatelessWidget {
  final AdItem ad;
  const _SponsorCard({required this.ad});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        if (ad.link.isNotEmpty) launchUrl(Uri.parse(ad.link), mode: LaunchMode.externalApplication);
      },
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kLine),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 46,
                height: 46,
                child: AppImage(src: ad.image, cacheWidth: 140, fallback: Container(color: kLine)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(ad.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                  const Text('Sponsored',
                      style: TextStyle(fontSize: 9.5, color: kMuted, letterSpacing: .4)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kBrand.withOpacity(0.5)),
              ),
              child: Text(ad.cta,
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: kBrand)),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroSlides extends StatefulWidget {
  final List<HeroSlide> slides;
  final Library library;
  const _HeroSlides({required this.slides, required this.library});

  @override
  State<_HeroSlides> createState() => _HeroSlidesState();
}

class _HeroSlidesState extends State<_HeroSlides> with SingleTickerProviderStateMixin {
  final _pc = PageController(viewportFraction: 1.0);
  int _page = 0;
  late final AnimationController _ken = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat(reverse: true);

  Timer? _auto;

  @override
  void initState() {
    super.initState();
    _startAuto();
  }

  void _startAuto() {
    _auto?.cancel();
    if (widget.slides.length < 2) return;
    _auto = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || !_pc.hasClients) return;
      final next = (_page + 1) % widget.slides.length;
      _pc.animateToPage(next,
          duration: const Duration(milliseconds: 550), curve: Curves.easeInOut);
    });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _ken.dispose();
    _pc.dispose();
    super.dispose();
  }

  void _open(HeroSlide slide) {
    if (slide.type == 'custom') {
      if (slide.url.isNotEmpty) launchUrl(Uri.parse(slide.url), mode: LaunchMode.externalApplication);
      return;
    }
    final pl = widget.library.playlists.where((p) => p.id == slide.playlistId).cast<Playlist?>().firstWhere(
          (p) => true,
          orElse: () => null,
        );
    if (pl == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: pl.id)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 430,
          child: PageView.builder(
            controller: _pc,
            itemCount: widget.slides.length,
            onPageChanged: (i) {
              setState(() => _page = i);
              _startAuto(); /* manual swipe restarts the timer */
            },
            itemBuilder: (context, i) {
              final slide = widget.slides[i];
              Playlist? pl;
              if (slide.type != 'custom') {
                for (final p in widget.library.playlists) {
                  if (p.id == slide.playlistId) pl = p;
                }
              }
              /* custom slide image > playlist banner > playlist poster */
              final image = slide.image.isNotEmpty
                  ? slide.image
                  : (pl == null ? '' : (pl.banner.isNotEmpty ? pl.banner : pl.thumb));
              final title = slide.title.isNotEmpty ? slide.title : (pl?.title ?? '');
              final sub = slide.subtitle.isNotEmpty
                  ? slide.subtitle
                  : (pl == null ? '' : '${pl.year} · ${pl.genres.take(2).join(', ')}');

              return GestureDetector(
                onTap: () => _open(slide),
                child: Container(
                  margin: EdgeInsets.zero,
                  decoration: const BoxDecoration(color: kSurface2),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      /* blurred backdrop so the whole banner fits without cropping */
                      AppImage(src: image, cacheWidth: 900, fallback: Container(color: kSurface2)),
                      DecoratedBox(
                        decoration: BoxDecoration(color: Colors.black.withOpacity(0.35)),
                      ),
                      AnimatedBuilder(
                        animation: _ken,
                        builder: (context, child) => Transform.scale(
                          scale: 1.0 + 0.06 * _ken.value,
                          child: child,
                        ),
                        child: AppImage(
                          src: image,
                          fit: BoxFit.contain,
                          cacheWidth: 1200,
                          fallback: const SizedBox.shrink(),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, kBg.withOpacity(0.35), kBg],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 14,
                        right: 14,
                        bottom: 14,
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 20, fontWeight: FontWeight.w900, height: 1.2)),
                                  if (sub.isNotEmpty)
                                    Text(sub,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11.5, color: kMuted)),
                                ],
                              ),
                            ),
                            Container(
                              width: 50,
                              height: 50,
                              decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                              child: Icon(
                                slide.type == 'custom' ? Icons.open_in_new : Icons.play_arrow,
                                color: Colors.black,
                                size: 24,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < widget.slides.length; i++)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == _page ? 16 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == _page ? kBrand : kLine,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _HeroCard extends StatelessWidget {
  final Playlist playlist;
  final Library library;
  const _HeroCard({required this.playlist, required this.library});

  @override
  Widget build(BuildContext context) {
    final img = playlist.banner.isNotEmpty ? playlist.banner : playlist.thumb;
    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: playlist.id)),
      ),
      child: Stack(
        children: [
          AspectRatio(
            aspectRatio: 16 / 10,
            child: AppImage(src: img, cacheWidth: 900, fallback: Container(color: kSurface2)),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, kBg.withOpacity(0.9)],
                ),
              ),
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 10,
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: kSurface.withOpacity(0.92),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 44,
                      height: 58,
                      child: AppImage(src: playlist.thumb, cacheWidth: 200,
                          fallback: Container(color: kSurface2)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(playlist.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 3),
                        Text(
                          [if (playlist.year > 0) '${playlist.year}', 'Anime'].join(' · '),
                          style: const TextStyle(fontSize: 11, color: kMuted),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      final eps = library.episodesOf(playlist.id);
                      if (eps.isEmpty) return;
                      Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => PlayerScreen(playlist: playlist, episodes: eps, index: 0),
                      ));
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                      child: const Icon(Icons.play_arrow, size: 20, color: Colors.black),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final List<Playlist> items;
  final Library library;
  const _Row({required this.items, required this.library});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 248,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, i) => PosterCard(
          playlist: items[i],
          width: 118,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: items[i].id)),
          ),
        ),
      ),
    );
  }
}

/* ---------------------------------------------------------------- browse */

class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  String _q = '';
  String? _genre;
  int? _year;
  String? _lang;

  @override
  Widget build(BuildContext context) {
    final lib = LibScope.of(context).library;
    final all = lib?.playlists ?? const <Playlist>[];

    /* filter options come from the library itself */
    final genres = <String>{for (final p in all) ...p.genres}.toList()..sort();
    final years = <int>{for (final p in all) if (p.year > 0) p.year}.toList()
      ..sort((a, b) => b.compareTo(a));
    final langs = <String>{for (final p in all) ...p.audio}.toList()..sort();

    var list = all.where((p) {
      if (_q.isNotEmpty) {
        final q = _q.toLowerCase();
        final hit = p.title.toLowerCase().contains(q) ||
            p.genres.any((g) => g.toLowerCase().contains(q));
        if (!hit) return false;
      }
      if (_genre != null && !p.genres.contains(_genre)) return false;
      if (_year != null && p.year != _year) return false;
      if (_lang != null && !p.audio.contains(_lang)) return false;
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Browse')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: TextField(
              onChanged: (v) => setState(() => _q = v.trim()),
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                hintText: 'Search anime, genres…',
                prefixIcon: Icon(Icons.search, size: 19, color: kMuted),
              ),
            ),
          ),
          if (genres.isNotEmpty || years.isNotEmpty || langs.isNotEmpty)
            SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _filterChip('All', _genre == null && _year == null && _lang == null,
                      () => setState(() {
                            _genre = null;
                            _year = null;
                            _lang = null;
                          })),
                  for (final g in genres)
                    _filterChip(g, _genre == g,
                        () => setState(() => _genre = _genre == g ? null : g)),
                  for (final y in years)
                    _filterChip('$y', _year == y,
                        () => setState(() => _year = _year == y ? null : y)),
                  for (final l in langs)
                    _filterChip(l, _lang == l,
                        () => setState(() => _lang = _lang == l ? null : l)),
                ],
              ),
            ),
          Expanded(
            child: list.isEmpty
                ? const EmptyState(
                    icon: Icons.search_off,
                    title: 'Nothing found',
                    message: 'Try a different name or filter.',
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 12,
                      childAspectRatio: 0.44,
                    ),
                    itemCount: list.length,
                    itemBuilder: (context, i) => PosterCard(
                      playlist: list[i],
                      width: double.infinity,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => PlaylistScreen(playlistId: list[i].id)),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

Widget _filterChip(String label, bool on, VoidCallback onTap) {
  return Padding(
    padding: const EdgeInsets.only(right: 8),
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? kBrand : kSurface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? kBrand : kLine),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: on ? Colors.black : kText)),
      ),
    ),
  );
}

/* ------------------------------------------------------- share card */

/// Renders a poster + title + link card and shares it as an image.
Future<void> sharePlaylistCard(BuildContext context, Playlist p) async {
  final key = GlobalKey();
  final overlay = Overlay.of(context, rootOverlay: true);
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: -3000,
      top: 0,
      child: RepaintBoundary(
        key: key,
        child: _ShareCard(playlist: p),
      ),
    ),
  );
  overlay.insert(entry);
  try {
    await Future.delayed(const Duration(milliseconds: 320));
    final boundary = key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return;
    final file = File('${Directory.systemTemp.path}/anipix_share.png');
    await file.writeAsBytes(data.buffer.asUint8List());
    final text = '${p.title}\nWatch on AniPix Stream\n$kAppUrl\n$kTelegramUrl';
    final ok = await Ads.shareImage(file.path, text);
    if (!ok) {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Link copy ho gaya'), duration: Duration(seconds: 2)),
        );
      }
    }
  } catch (_) {
    await Clipboard.setData(ClipboardData(text: kShareText));
  } finally {
    entry.remove();
  }
}

class _ShareCard extends StatelessWidget {
  final Playlist playlist;
  const _ShareCard({required this.playlist});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 360,
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0E1319), Color(0xFF152028)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(
              aspectRatio: 3 / 4,
              child: AppImage(src: playlist.banner.isNotEmpty ? playlist.banner : playlist.thumb,
                  cacheWidth: 900),
            ),
          ),
          const SizedBox(height: 14),
          Text(playlist.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w900, color: Colors.white, height: 1.25)),
          const SizedBox(height: 6),
          Text(
            [
              if (playlist.year > 0) '${playlist.year}',
              if (playlist.rating > 0) '★ ${playlist.rating}',
              if (playlist.genres.isNotEmpty) playlist.genres.first,
            ].join(' · '),
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AA3B2)),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: kBrand,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text('Watch now',
                    style: TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w900, color: Colors.black)),
              ),
              const Spacer(),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('AniPix Stream',
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w900, color: Colors.white)),
                  Text('anipix.itch.io/anipix-stream',
                      style: TextStyle(fontSize: 8.5, color: Color(0xFF7C8492))),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/* -------------------------------------------------------------- playlist */

class PlaylistScreen extends StatefulWidget {
  final String playlistId;
  const PlaylistScreen({super.key, required this.playlistId});

  @override
  State<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends State<PlaylistScreen> {
  int? _season;
  String? _lang;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    Ads.interstitial(); /* playlist opened */
    /* always open with the latest library so a new season/episode shows */
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) LibScope.of(context).reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    final lib = LibScope.of(context).library;
    final playlist = lib?.byId(widget.playlistId);
    if (playlist == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(
          icon: Icons.error_outline,
          title: 'Not found',
          message: 'This playlist is no longer available.',
        ),
      );
    }

    final eps = lib!.episodesOf(playlist.id);
    final seasons = <int>{for (final e in eps) e.season}.toList()..sort();
    final active = _season ?? (seasons.isEmpty ? 1 : seasons.first);
    final seasonEps = eps.where((e) => e.season == active).toList();
    final lang = _lang ?? (playlist.audio.isNotEmpty ? playlist.audio.first : 'Original');
    final others = lib.playlists.where((x) => x.id != playlist.id).toList();
    final inList = Store.i.inWatchlist(playlist.id);

    return Scaffold(
      backgroundColor: kBg,
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kBrand,
        foregroundColor: Colors.black,
        onPressed: () => _openDownloads(context, eps),
        icon: const Icon(Icons.download, size: 18),
        label: const Text('Download', style: TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: CustomScrollView(
        slivers: [
          /* ---------- player area ---------- */
          SliverToBoxAdapter(
            child: Stack(
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Hero(
                    tag: 'poster_${playlist.id}',
                    child: AppImage(
                      src: playlist.banner.isNotEmpty ? playlist.banner : playlist.thumb,
                      cacheWidth: 900,
                      fallback: Container(color: Colors.black),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black.withOpacity(0.45), kBg],
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: Center(
                    child: GestureDetector(
                      onTap: () {
                        if (seasonEps.isEmpty) return;
                        Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => PlayerScreen(
                            playlist: playlist,
                            episodes: eps,
                            index: eps.indexOf(seasonEps.first),
                          ),
                        ));
                      },
                      child: Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.55),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white24),
                        ),
                        child: const Icon(Icons.play_arrow, size: 32, color: Colors.white),
                      ),
                    ),
                  ),
                ),
                SafeArea(
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new, size: 20, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),

          /* ---------- title + meta + actions ---------- */
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('${playlist.title} [$lang]',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, height: 1.2)),
                      ),
                      const Text('Info', style: TextStyle(fontSize: 12, color: kMuted)),
                      const Icon(Icons.chevron_right, size: 16, color: kMuted),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.star, size: 12, color: Color(0xFFF5C518)),
                      const SizedBox(width: 4),
                      Text(playlist.rating.toStringAsFixed(1),
                          style: const TextStyle(fontSize: 11.5, color: kMuted, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          [
                            if (playlist.year > 0) '${playlist.year}',
                            'Japan',
                            'Anime',
                            if (seasons.length > 1) '${seasons.length} seasons',
                          ].join(' · '),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5, color: kMuted),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _ActionChip(
                          icon: inList ? Icons.check : Icons.playlist_add,
                          label: inList ? 'In list' : 'Add to list',
                          onTap: () async {
                            await Store.i.toggleWatchlist(playlist.id);
                            setState(() {});
                          },
                        ),
                        const SizedBox(width: 8),
                        _ActionChip(
                          icon: Icons.ios_share,
                          label: 'Share',
                          onTap: () async {
                            await sharePlaylistCard(context, playlist);
                            if (!context.mounted) return;
                            if (false) {
                              Clipboard.setData(const ClipboardData(text: kShareText));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Link copied'), duration: Duration(seconds: 2)),
                              );
                            }
                          },
                        ),
                        const SizedBox(width: 8),
                        _ActionChip(
                          icon: Icons.download_outlined,
                          label: 'Download',
                          onTap: () => _openDownloads(context, eps),
                        ),
                        const SizedBox(width: 8),
                        _ActionChip(
                          icon: Icons.video_library_outlined,
                          label: 'View downloads',
                          onTap: () => _openDownloads(context, eps),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  /* resources */
                  Row(
                    children: [
                      const Text('Resources', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      const SizedBox(width: 6),
                      const Text('Uploaded by AniPix', style: TextStyle(fontSize: 11, color: kMuted)),
                      const SizedBox(width: 4),
                      const Icon(Icons.help_outline, size: 13, color: kMuted),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _DropChip(
                        label: '${playlist.audio.length > 1 ? lang : '$lang dub'}',
                        onTap: () => _pickLang(context, playlist, lang),
                      ),
                      const SizedBox(width: 8),
                      _DropChip(
                        label: 'Season ${active.toString().padLeft(2, '0')}',
                        onTap: () => _pickSeason(context, seasons, active),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],
              ),
            ),
          ),

          /* ---------- episode list ---------- */
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 20, 14, 10),
              child: Text('Episodes · Season ${active.toString().padLeft(2, '0')}',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final ep = seasonEps[i];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  leading: Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: kSurface2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: kLine),
                    ),
                    child: Text(ep.n.toString().padLeft(2, '0'),
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  ),
                  title: Text(
                    ep.title.isNotEmpty ? ep.title : 'Episode ${ep.n}',
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(ep.sources.map((x) => x.q).join(' · '),
                      style: const TextStyle(fontSize: 11, color: kMuted)),
                  trailing: const Icon(Icons.play_circle_outline, size: 22, color: kBrand),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PlayerScreen(
                      playlist: playlist,
                      episodes: eps,
                      index: eps.indexOf(ep),
                    ),
                  )),
                );
              },
              childCount: seasonEps.length,
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 100)),
        ],
      ),
    );
  }

  void _pickSeason(BuildContext context, List<int> seasons, int active) {
    if (seasons.isEmpty) return;
    final lib = LibScope.of(context).library;
    final eps = lib?.episodesOf(widget.playlistId) ?? const <Episode>[];
    Playlist? playlist;
    for (final p in lib?.playlists ?? const <Playlist>[]) {
      if (p.id == widget.playlistId) {
        playlist = p;
        break;
      }
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${seasons.length} seasons',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              for (final s in seasons)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: GestureDetector(
                    onTap: () {
                      setState(() => _season = s);
                      Navigator.of(context).pop();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                      decoration: BoxDecoration(
                        color: s == active ? kBrand.withOpacity(0.18) : kSurface2,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: s == active ? kBrand : kLine),
                      ),
                      child: Row(
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Season ${s.toString().padLeft(2, '0')}',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: s == active ? kBrand : kText)),
                              const SizedBox(height: 2),
                              Text('${eps.where((e) => e.season == s).length} episodes',
                                  style: const TextStyle(fontSize: 9.5, color: kMuted)),
                            ],
                          ),
                          const Spacer(),
                          if ((lib?.seasonInfo(playlist?.id ?? '', s)?.rating ?? 0) > 0)
                            Text('★ ${lib!.seasonInfo(playlist?.id ?? '', s)!.rating.toStringAsFixed(1)}',
                                style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFFFD166))),
                          if ((lib?.seasonInfo(playlist?.id ?? '', s)?.year ?? 0) > 0) ...[
                            const SizedBox(width: 8),
                            Text('${lib!.seasonInfo(playlist?.id ?? '', s)!.year}',
                                style: const TextStyle(fontSize: 11, color: kMuted)),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickLang(BuildContext context, Playlist playlist, String active) {
    final langs = playlist.audio.isEmpty ? ['Original'] : playlist.audio;
    showModalBottomSheet(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Select language',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final l in langs)
                    _SheetTile(
                      label: '$l dub',
                      on: l == active,
                      onTap: () {
                        setState(() => _lang = l);
                        Navigator.of(context).pop();
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openDownloads(BuildContext context, List<Episode> eps) {
    showModalBottomSheet(
      context: context,
      backgroundColor: kSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (context) {
        final withDownloads = eps.where((e) => e.downloads.isNotEmpty).toList();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Download', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                if (withDownloads.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text('Downloads will be available in a future update.',
                        style: TextStyle(fontSize: 12.5, color: kMuted)),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.5),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final e in withDownloads)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.check_circle, color: kBrand, size: 20),
                            title: Text('S${e.season} E${e.n}',
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                            subtitle: Text(e.downloads.map((d) => d.q).join(' · '),
                                style: const TextStyle(fontSize: 11, color: kMuted)),
                            trailing: const Icon(Icons.download, size: 18, color: kBrand),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SheetTile extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _SheetTile({required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final w = (MediaQuery.sizeOf(context).width - 42) / 2;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: w,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? kBrand.withOpacity(0.18) : kSurface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? kBrand : kLine),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: on ? kBrand : kText)),
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _ActionChip({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: kLine),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: kText),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _DropChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _DropChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: kLine),
        ),
        child: Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            const SizedBox(width: 5),
            const Icon(Icons.keyboard_arrow_down, size: 15, color: kMuted),
          ],
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _Tab({required this.label, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w800, color: on ? kText : kMuted)),
          const SizedBox(height: 5),
          Container(
            height: 2.5,
            width: 24,
            decoration: BoxDecoration(
              color: on ? kBrand : Colors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }
}

/* ---------------------------------------------------------------- player */

/// Daily limits stay off until the plans go live.
const bool kPlansEnabled = false;

const Map<String, int> kPlanLimits = {
  'basic': 3,
  'basicmax': 8,
  'premium': 15,
  'premiummax': 25,
};

const Map<String, String> kPlanNames = {
  'basic': 'Basic (Free)',
  'basicmax': 'Basic Max',
  'premium': 'Premium',
  'premiummax': 'Premium Max',
};

class PlayerScreen extends StatefulWidget {
  final Playlist playlist;
  final List<Episode> episodes;
  final int index;

  const PlayerScreen({super.key, required this.playlist, required this.episodes, required this.index});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late int _index = widget.index;
  VideoPlayerController? _video;
  AdItem? _adItem;          // pre-roll ad, if one is live
  AdItem? _playerAd;        // banner under the video
  VideoPlayerController? _adVideo;
  bool _adDone = true;
  int _adLeft = 0;
  Timer? _adTimer;
  WebViewController? _web;
  int _sourceIndex = 0;
  bool _busy = true;

  Episode get _episode => widget.episodes[_index];
  EpSource? get _source => _episode.sources.isEmpty ? null : _episode.sources[_sourceIndex];

  /// 480p first (when the admin uploaded it), otherwise the first source.
  int _defaultSourceIndex(Episode e) {
    final i = e.sources.indexWhere((s) => s.q.startsWith('480'));
    return i >= 0 ? i : 0;
  }

  @override
  void initState() {
    super.initState();
    _sourceIndex = _defaultSourceIndex(_episode);
    Store.i.pushHistory(widget.playlist.id, _episode.season, _episode.n);
    /* rewarded video on every episode open; fall back to an interstitial
       when Start.io has no rewarded fill for this user */
    Api.countView(_episode.id);
    /* daily limit check, then the 5-minute watch timer */
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      /* every video needs a signed-in account (coins live on it) */
      if (!FirebaseService.signedIn) {
        await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AuthScreen()),
        );
        if (!mounted) return;
        if (!FirebaseService.signedIn) {
          Navigator.of(context).maybePop();
          return;
        }
      }
      await _loadPreRoll();
      final allowed = await _checkDailyLimit() && await _checkCoins(_episode.id);
      if (!mounted) return;
      if (!allowed) {
        Navigator.of(context).maybePop();
        return;
      }
      _startWatchTimer();
    });
    Ads.rewarded().then((ok) {
      if (!ok) Ads.interstitial();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _setup());
  }

  Future<void> _setup() async {
    await _video?.dispose();
    _video = null;
    _web = null;
    final src = _source;
    if (src == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    setState(() => _busy = true);

    if (src.isFile) {
      final c = VideoPlayerController.networkUrl(Uri.parse(src.url));
      try {
        await c.initialize();
        await c.play();
        if (!mounted) {
          await c.dispose();
          return;
        }
        setState(() {
          _video = c;
          _busy = false;
        });
        Ads.setPlaying(true);
      } catch (_) {
        await c.dispose();
        if (mounted) setState(() => _busy = false);
      }
    } else {
      _web = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.black)
        ..loadRequest(Uri.parse(src.url));
      if (mounted) setState(() => _busy = false);
      Ads.setPlaying(true);
    }
  }

  @override
  void dispose() {
    _watchTimer?.cancel();
    _adTimer?.cancel();
    _adVideo?.dispose();
    Ads.setPlaying(false);
    _video?.dispose();
    super.dispose();
  }

  SeasonInfo? _seasonMeta(int n) {
    final lib = LibScope.of(context).library;
    return lib?.seasonInfo(widget.playlist.id, n);
  }

  void _pickSeasonSheet(int current) {
    final seasons = <int>{for (final x in widget.episodes) x.season}.toList()..sort();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${seasons.length} seasons',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
              const SizedBox(height: 12),
              for (final sn in seasons)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: GestureDetector(
                    onTap: () {
                      Navigator.pop(ctx);
                      final idx = widget.episodes.indexWhere((x) => x.season == sn);
                      if (idx >= 0) _goTo(idx);
                    },
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                      decoration: BoxDecoration(
                        color: sn == current ? kBrand.withOpacity(0.18) : kSurface2,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: sn == current ? kBrand : kLine),
                      ),
                      child: Row(
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Season ${sn.toString().padLeft(2, '0')}',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: sn == current ? kBrand : kText)),
                              const SizedBox(height: 2),
                              Text(
                                  '${widget.episodes.where((x) => x.season == sn).length} episodes',
                                  style: const TextStyle(fontSize: 9.5, color: kMuted)),
                            ],
                          ),
                          const Spacer(),
                          if ((_seasonMeta(sn)?.rating ?? 0) > 0)
                            Text('★ ${_seasonMeta(sn)!.rating.toStringAsFixed(1)}',
                                style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFFFD166))),
                          if ((_seasonMeta(sn)?.year ?? 0) > 0) ...[
                            const SizedBox(width: 8),
                            Text('${_seasonMeta(sn)!.year}',
                                style: const TextStyle(fontSize: 11, color: kMuted)),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _downloadEpisode(EpSource d) async {
    /* storage permission first — no permission, no download */
    final permitted = await MediaService.ensureStorage();
    if (!permitted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Download ke liye storage permission chahiye'),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    final uri = Uri.parse(d.url);
    var ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok) ok = await launchUrl(uri, mode: LaunchMode.platformDefault);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open ${d.q} download link'), duration: const Duration(seconds: 3)),
      );
    }
  }

  Future<void> _reportEpisode(BuildContext context) async {
    final note = TextEditingController();
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Report this episode', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Video not playing, wrong episode or bad quality? Tell us.',
                style: TextStyle(fontSize: 12.5, color: kMuted, height: 1.4)),
            const SizedBox(height: 12),
            TextField(
              controller: note,
              maxLines: 3,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(hintText: 'What is wrong? (optional)', isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send report')),
        ],
      ),
    );
    if (send != true) return;

    final ok = await Api.sendReport(
      playlistId: widget.playlist.id,
      episodeId: _episode.id,
      note: note.text.trim(),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Report sent — thank you!' : 'Could not send. Check your connection.'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Timer? _watchTimer;

  /// Counts the episode only if it was watched for 5+ minutes.
  void _startWatchTimer() {
    _watchTimer?.cancel();
    _watchTimer = Timer(const Duration(minutes: 5), () async {
      if (!mounted) return;
      final n = await FirebaseService.bumpDaily();
      if (!mounted || n == 0) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Aaj ka episode count hua ($n)'), duration: const Duration(seconds: 2)),
      );
    });
  }

  /// Costs 100 coins per episode (shared wallet with the wallpaper app).
  Future<bool> _checkCoins(String episodeId) async {
    if (!FirebaseService.ready || !FirebaseService.signedIn) return true;
    /* the owner is never charged */
    if (FirebaseService.isAdmin) return true;
    /* fail-open: if the wallet can't be read (missing doc, rules, offline)
       the episode still plays — we never block video on a backend hiccup */
    final prof = await FirebaseService.profile();
    if (prof.isEmpty) return true;

    /* already unlocked in the last 24h -> free */
    if (FirebaseService.isUnlocked(prof, episodeId)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ye episode 24 ghante ke liye khula hua hai — coins nahi lagenge'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return true;
    }

    final have = (prof['coins'] as num?)?.toInt() ?? 0;
    if (have >= 100) {
      final left = await FirebaseService.spendCoins(100);
      if (left != null) {
        await FirebaseService.markUnlocked(prof, episodeId);
        if (mounted) _showCoinSpend();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('100 coins kate · baaki $left'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
        return true;
      }
    }
    if (!mounted) return false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Coins khatam',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: Text(
          'Is episode ke liye 100 coins chahiye.\nAapke paas $have coins hain.\n\n'
          'Wallpaper app mein ads dekh ke coins kamao — wahi coins yahan dikhenge.',
          style: const TextStyle(fontSize: 13, color: kMuted, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
    return false;
  }

  /// Picks a live video ad (rotating) and plays it before the episode.
  Future<void> _loadPreRoll() async {
    try {
      final list = await Api.fetchAds();
      final banners = list.where((a) => a.isLive && !a.isVideo).toList();
      if (mounted) {
        setState(() => _playerAd = banners.isEmpty ? null : banners.first);
      }
      final vids = list.where((a) => a.isLive && a.isVideo).toList();
      if (vids.isEmpty || !mounted) return;
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getString('last_video_ad') ?? '';
      final pick = vids.firstWhere((a) => a.id != last, orElse: () => vids.first);
      await prefs.setString('last_video_ad', pick.id);

      final url = pick.videoUrl;
      if (url.isEmpty) {
        setState(() {
          _adItem = pick;
          _adDone = false;
          _adLeft = pick.skipAfter > 0 ? pick.skipAfter : 5;
        });
      } else {
        final c = VideoPlayerController.networkUrl(Uri.parse(url));
        await c.initialize();
        await c.play();
        if (!mounted) {
          await c.dispose();
          return;
        }
        setState(() {
          _adVideo = c;
          _adItem = pick;
          _adDone = false;
          _adLeft = pick.skipAfter > 0 ? pick.skipAfter : 5;
        });
      }
      Api.countAdView(pick.id);
      _adTimer?.cancel();
      _adTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return t.cancel();
        if (_adLeft <= 1) {
          t.cancel();
          setState(() => _adLeft = 0);
        } else {
          setState(() => _adLeft--);
        }
      });
    } catch (_) {}
  }

  void _closeAd() {
    _adTimer?.cancel();
    _adVideo?.dispose();
    setState(() {
      _adVideo = null;
      _adItem = null;
      _adDone = true;
    });
  }

  /// Floating "−100" over the player.
  void _showCoinSpend() {
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Positioned(
        top: MediaQuery.of(context).size.height * 0.30,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 1100),
            builder: (context, t, child) => Opacity(
              opacity: t < 0.75 ? 1 : (1 - t) * 4,
              child: Transform.translate(offset: Offset(0, -40 * t), child: child),
            ),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.78),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: kBrand.withOpacity(0.7)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.monetization_on, size: 17, color: kBrand),
                    SizedBox(width: 7),
                    Text('−100 coins',
                        style: TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w900, color: kBrand)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    Timer(const Duration(milliseconds: 1150), () {
      try {
        entry.remove();
      } catch (_) {}
    });
  }

  Future<bool> _checkDailyLimit() async {
    /* plans are not live yet — flip this to true when they are */
    if (!kPlansEnabled) return true;
    if (!FirebaseService.ready || !FirebaseService.signedIn) return true;
    final prof = await FirebaseService.profile();
    final plan = (prof['plan'] ?? 'basic').toString();
    final limit = kPlanLimits[plan] ?? 3;
    final used = await FirebaseService.dailyCount();
    if (used < limit) return true;

    if (!mounted) return false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Daily limit reached', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        content: Text(
          'Aapka ${kPlanNames[plan] ?? plan} plan din mein $limit episodes deta hai.\n'
          'Kal wapas aao, ya plan upgrade karo.',
          style: const TextStyle(fontSize: 13, color: kMuted, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              launchUrl(Uri.parse('https://t.me/lovelyanime_admin'),
                  mode: LaunchMode.externalApplication);
            },
            child: const Text('Upgrade', style: TextStyle(color: kBrand)),
          ),
        ],
      ),
    );
    return false;
  }

  Widget _pillButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool on = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: on ? kBrand.withOpacity(0.18) : kSurface2,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: on ? kBrand : kLine),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: on ? kBrand : kText),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: on ? kBrand : kText)),
          ],
        ),
      ),
    );
  }

  void _goTo(int i) {
    if (i < 0 || i >= widget.episodes.length) return;
    setState(() {
      _index = i;
      _sourceIndex = _defaultSourceIndex(_episode);
    });
    Store.i.pushHistory(widget.playlist.id, _episode.season, _episode.n);
    _setup();
  }

  @override
  Widget build(BuildContext context) {
    final ep = _episode;
    final src = _source;

    final body = ValueListenableBuilder<bool>(
      valueListenable: Ads.inPip,
      builder: (context, inPip, _) => Scaffold(
      backgroundColor: inPip ? Colors.black : kBg,
      appBar: inPip
          ? null
          : AppBar(
              title: Text('S${ep.season} E${ep.n}', style: const TextStyle(fontSize: 15)),
            ),
      body: inPip
          ? Container(
              color: Colors.black,
              alignment: Alignment.center,
              child: AspectRatio(aspectRatio: 16 / 9, child: _buildVideoArea(src)),
            )
          : ListView(
        children: [
          Container(
            color: Colors.black,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: _buildVideoArea(src),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.playlist.title,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Season ${ep.season} · Episode ${ep.n}${ep.title.isNotEmpty ? ' · ${ep.title}' : ''}',
                    style: const TextStyle(fontSize: 12, color: kMuted)),

                /* like / share / watchlist / pip / report */
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                  children: [
                    _pillButton(
                      icon: Store.i.isLiked(widget.playlist.id) ? Icons.favorite : Icons.favorite_border,
                      label: Store.i.isLiked(widget.playlist.id) ? 'Liked' : 'Like',
                      on: Store.i.isLiked(widget.playlist.id),
                      onTap: () async {
                        await Store.i.toggleLike(widget.playlist.id);
                        setState(() {});
                      },
                    ),
                    const SizedBox(width: 8),
                    _pillButton(
                      icon: Icons.ios_share,
                      label: 'Share',
                      onTap: () async {
                        await sharePlaylistCard(context, widget.playlist);
                        if (!context.mounted) return;
                        if (false) {
                          Clipboard.setData(const ClipboardData(text: kShareText));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Link copied'), duration: Duration(seconds: 2)),
                          );
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _pillButton(
                      icon: Store.i.inWatchlist(widget.playlist.id) ? Icons.check : Icons.playlist_add,
                      label: Store.i.inWatchlist(widget.playlist.id) ? 'In list' : 'Watchlist',
                      on: Store.i.inWatchlist(widget.playlist.id),
                      onTap: () async {
                        await Store.i.toggleWatchlist(widget.playlist.id);
                        setState(() {});
                      },
                    ),
                    const SizedBox(width: 8),
                    _pillButton(
                      icon: Icons.picture_in_picture_alt,
                      label: 'PiP',
                      onTap: () async {
                        final ok = await Ads.enterPip();
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('Picture-in-Picture is not available on this device.'),
                                duration: Duration(seconds: 2)),
                          );
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _pillButton(
                      icon: Icons.flag_outlined,
                      label: 'Report',
                      onTap: () => _reportEpisode(context),
                    ),
                  ],
                  ),
                ),

                /* season picker — same style as the playlist page */
                if (<int>{for (final x in widget.episodes) x.season}.length > 1) ...[
                  const SizedBox(height: 14),
                  GestureDetector(
                    onTap: () => _pickSeasonSheet(ep.season),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: kSurface2,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: kLine),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('Season ${ep.season.toString().padLeft(2, '0')}',
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                          const SizedBox(width: 8),
                          const Icon(Icons.keyboard_arrow_down, size: 17, color: kMuted),
                        ],
                      ),
                    ),
                  ),
                ],

                /* quick episode switcher, Moviebox style */
                if (widget.episodes.any((x) => x.season == ep.season)) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 44,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: widget.episodes.where((x) => x.season == ep.season).length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, i) {
                        final sameSeason =
                            widget.episodes.where((x) => x.season == ep.season).toList();
                        final target = sameSeason[i];
                        final on = target.n == ep.n;
                        return GestureDetector(
                          onTap: () => _goTo(widget.episodes.indexOf(target)),
                          child: Container(
                            width: 62,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: on ? kBrand : kSurface2,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(color: on ? kBrand : kLine),
                            ),
                            child: Text(
                              target.n.toString().padLeft(2, '0'),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: on ? Colors.white : kText,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],

                if (ep.sources.length > 1) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (var i = 0; i < ep.sources.length; i++)
                        GestureDetector(
                          onTap: () {
                            setState(() => _sourceIndex = i);
                            _setup();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: i == _sourceIndex ? kBrand : kSurface2,
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: i == _sourceIndex ? kBrand : kLine),
                            ),
                            child: Text(ep.sources[i].q,
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: i == _sourceIndex ? Colors.white : kMuted)),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: kText,
                          side: const BorderSide(color: kLine),
                        ),
                        onPressed: _index > 0 ? () => _goTo(_index - 1) : null,
                        icon: const Icon(Icons.skip_previous, size: 18),
                        label: const Text('Previous'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: kBrand,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _index < widget.episodes.length - 1 ? () => _goTo(_index + 1) : null,
                        icon: const Icon(Icons.skip_next, size: 18),
                        label: const Text('Next'),
                      ),
                    ),
                  ],
                ),
                if (ep.downloads.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const Text('Download', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final d in ep.downloads)
                        GestureDetector(
                          onTap: () => _downloadEpisode(d),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: kBrand.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: kBrand.withOpacity(0.5)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.download, size: 14, color: kBrand),
                                const SizedBox(width: 6),
                                Text('${d.q} · MP4',
                                    style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: kBrand)),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),
                const Text('For you',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),
                SizedBox(
                  height: 236,
                  child: Builder(builder: (context) {
                    final lib = LibScope.of(context).library;
                    final others = (lib?.playlists ?? const <Playlist>[])
                        .where((x) => x.id != widget.playlist.id)
                        .take(12)
                        .toList();
                    if (others.isEmpty) {
                      return const Text('More anime will appear here.',
                          style: TextStyle(fontSize: 12, color: kMuted));
                    }
                    return ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: others.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 10),
                      itemBuilder: (context, i) => PosterCard(
                        playlist: others[i],
                        width: 112,
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => PlaylistScreen(playlistId: others[i].id),
                        )),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 20),
                GestureDetector(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SupportScreen()),
                  ),
                  child: const Text('Contact support',
                      style: TextStyle(fontSize: 12, color: kBrand, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(height: 30),
              ],
            ),
          ),
        ],
      ),
    ));

    final ad = _adItem;
    if (ad == null || _adDone) return body;

    return Stack(
      children: [
        body,
        Positioned.fill(
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (_adVideo != null)
                  AspectRatio(
                    aspectRatio: _adVideo!.value.aspectRatio == 0
                        ? 16 / 9
                        : _adVideo!.value.aspectRatio,
                    child: VideoPlayer(_adVideo!),
                  )
                else if (ad.image.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: AppImage(src: ad.image, fit: BoxFit.contain, cacheWidth: 1000),
                  )
                else
                  Text(ad.name,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16, color: Colors.white)),
                Positioned(
                  top: 16,
                  left: 16,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Text('Ad',
                        style: TextStyle(fontSize: 10, color: Colors.white70)),
                  ),
                ),
                Positioned(
                  top: 12,
                  right: 12,
                  child: _adLeft > 0
                      ? Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text('Skip in ${_adLeft}s',
                              style: const TextStyle(fontSize: 11.5, color: Colors.white)),
                        )
                      : GestureDetector(
                          onTap: _closeAd,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              color: kBrand,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Skip',
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.black)),
                                SizedBox(width: 4),
                                Icon(Icons.skip_next, size: 14, color: Colors.black),
                              ],
                            ),
                          ),
                        ),
                ),
                Positioned(
                  bottom: 20,
                  left: 16,
                  right: 16,
                  child: GestureDetector(
                    onTap: () {
                      if (ad.link.isNotEmpty) {
                        launchUrl(Uri.parse(ad.link), mode: LaunchMode.externalApplication);
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: kBrand,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(ad.cta.isEmpty ? 'Visit' : ad.cta,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w900, color: Colors.black)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildVideoArea(EpSource? src) {
    if (src == null) {
      return const Center(
        child: Text('No video added for this episode yet',
            style: TextStyle(color: kMuted, fontSize: 12.5)),
      );
    }
    if (_busy) {
      return const Center(child: CircularProgressIndicator(color: kBrand));
    }
    if (_video != null && _video!.value.isInitialized) {
      return Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: _video!.value.aspectRatio,
              child: VideoPlayer(_video!),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: VideoProgressIndicator(_video!, allowScrubbing: true, colors: const VideoProgressColors(playedColor: kBrand)),
          ),
          Positioned(
            left: 6,
            bottom: 18,
            child: IconButton(
              icon: Icon(_video!.value.isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white),
              onPressed: () {
                setState(() {
                  _video!.value.isPlaying ? _video!.pause() : _video!.play();
                });
              },
            ),
          ),
        ],
      );
    }
    if (_web != null) {
      return WebViewWidget(controller: _web!);
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, color: kMuted),
          const SizedBox(height: 8),
          const Text('This video could not be loaded',
              style: TextStyle(color: kMuted, fontSize: 12.5)),
          const SizedBox(height: 10),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => WebPageScreen(url: src.url)),
            ),
            child: const Text('Open original', style: TextStyle(color: kBrand)),
          ),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------------ auth */

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  String? _error;
  bool _busy = false;

  Future<void> _google() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await FirebaseService.signInWithGoogle();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = (err == null || err == 'cancelled') ? null : err;
    });
    if (err == null && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sign in')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 40, 20, 30),
        children: [
          Center(
            child: Container(
              width: 74,
              height: 74,
              decoration: BoxDecoration(
                color: kBrand.withOpacity(0.14),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Icon(Icons.play_circle_fill, color: kBrand, size: 40),
            ),
          ),
          const SizedBox(height: 20),
          const Text('AniPix Stream',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          const Text(
            'Google se sign in karo. Coins dono apps mein same account se share hote hain.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: kMuted, height: 1.5),
          ),
          const SizedBox(height: 30),
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: kBrand,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
              ),
              icon: const Icon(Icons.account_circle, size: 20),
              label: Text(_busy ? 'Signing in…' : 'Continue with Google',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
              onPressed: _busy ? null : _google,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF3A1B1B),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: const Color(0xFF6B2A2A)),
              ),
              child: Text(_error!,
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFFFFB4B4), height: 1.45)),
            ),
          ],
          const SizedBox(height: 22),
          const Text(
            'Sign in karne se tumhare coins, watchlist aur history sab same account par save rehte hain.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: kMuted, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Map<String, dynamic> _prof = {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final p = await FirebaseService.profile();
    if (!mounted) return;
    setState(() {
      _prof = p;
      _loaded = true;
    });
  }

  Future<void> _auth() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AuthScreen()));
    await _refresh();
  }

  String get _name {
    final n = (_prof['name'] ?? '').toString().trim();
    if (n.isNotEmpty) return n;
    final d = FirebaseService.displayName;
    if (d.isNotEmpty) return d;
    return 'AniPix user';
  }

  String get _photo => (_prof['photo'] ?? '').toString();

  int get _coins => (_prof['coins'] as num?)?.toInt() ?? 0;

  Future<void> _editProfile() async {
    final nameCtrl = TextEditingController(text: _name);
    String photo = _photo;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(ctx).viewInsets.bottom + 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Edit profile', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              Center(
                child: GestureDetector(
                  onTap: () async {
                    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
                    final path = picked?.files.single.path;
                    if (path == null) return;
                    final b64 = await _shrinkToBase64(path);
                    if (b64 != null) setLocal(() => photo = b64);
                  },
                  child: Stack(
                    alignment: Alignment.bottomRight,
                    children: [
                      _avatar(photo: photo, size: 84),
                      Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                        child: const Icon(Icons.camera_alt, size: 13, color: Colors.black),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Center(
                child: Text('Photo change karne ke liye tap karo',
                    style: TextStyle(fontSize: 10.5, color: kMuted)),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: nameCtrl,
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(labelText: 'Name', isDense: true),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kBrand,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Save', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;
    final ok = await FirebaseService.updateProfileFields(
      name: nameCtrl.text.trim(),
      photo: photo,
    );
    if (!mounted) return;
    if (ok) {
      await _refresh();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile updated'), duration: Duration(seconds: 2)),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Update failed — try again'), duration: Duration(seconds: 3)),
      );
    }
  }

  Widget _avatar({String? photo, double size = 60}) {
    final src = photo ?? _photo;
    final google = FirebaseService.photoUrl;
    Widget child;
    if (src.startsWith('data:image')) {
      try {
        child = Image.memory(
          base64Decode(src.substring(src.indexOf(',') + 1)),
          fit: BoxFit.cover,
          width: size,
          height: size,
        );
      } catch (_) {
        child = Icon(Icons.person, size: size * 0.5, color: kMuted);
      }
    } else if (google.isNotEmpty) {
      child = Image.network(google, fit: BoxFit.cover, width: size, height: size,
          errorBuilder: (_, __, ___) => Icon(Icons.person, size: size * 0.5, color: kMuted));
    } else {
      child = Icon(Icons.person, size: size * 0.5, color: kMuted);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: kSurface2,
        border: Border.all(color: kBrand.withOpacity(0.6), width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = FirebaseService.signedIn;

    if (!signedIn) {
      return Scaffold(
        appBar: AppBar(title: const Text('Profile')),
        body: EmptyState(
          icon: Icons.person_outline,
          title: 'You are not signed in',
          message: 'Sign in to keep your watchlist, history and coins on this account.',
          action: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kBrand, foregroundColor: Colors.black),
            onPressed: _auth,
            child: const Text('Sign in with Google'),
          ),
        ),
      );
    }

    final history = Store.i.history;
    final watchlist = Store.i.watchlist;

    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          const SizedBox(height: 8),
          Center(
            child: GestureDetector(
              onTap: _editProfile,
              child: Stack(
                alignment: Alignment.bottomRight,
                children: [
                  _avatar(size: 84),
                  Container(
                    padding: const EdgeInsets.all(5),
                    decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                    child: const Icon(Icons.edit, size: 12, color: Colors.black),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(_name,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          const SizedBox(height: 3),
          Text(FirebaseService.email,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: kMuted)),
          const SizedBox(height: 14),

          /* coins + counts */
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                _stat('Coins', '$_coins', Icons.monetization_on_outlined),
                const SizedBox(width: 10),
                _stat('Watchlist', '${watchlist.length}', Icons.bookmark_border),
                const SizedBox(width: 10),
                _stat('History', '${history.length}', Icons.history),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: _editProfile,
              child: const Text('Edit name / photo',
                  style: TextStyle(fontSize: 11.5, color: kBrand, fontWeight: FontWeight.w700)),
            ),
          ),

          /* how to earn coins */
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: kBrand.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: kBrand.withOpacity(0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.monetization_on, size: 17, color: kBrand),
                      const SizedBox(width: 7),
                      const Text('How to earn coins',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Download our wallpaper app, watch ads there and earn coins. '
                    'The same coins are used here to open episodes.',
                    style: TextStyle(fontSize: 11.5, color: kText, height: 1.5),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Hamari wallpaper app download karo, wahan ads dekh ke coins kamao. '
                    'Wahi coins yahan episode kholne mein lagte hain.',
                    style: TextStyle(fontSize: 11.5, color: kMuted, height: 1.5),
                  ),
                  const SizedBox(height: 10),
                  GestureDetector(
                    onTap: () => launchUrl(Uri.parse('https://anipix.itch.io/anipix'),
                        mode: LaunchMode.externalApplication),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: kBrand,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: const Text('Download wallpaper app',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w800, color: Colors.black)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: () => launchUrl(Uri.parse('https://t.me/Anipix_stream'),
                        mode: LaunchMode.externalApplication),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: kBrand.withOpacity(0.6)),
                      ),
                      child: const Text('Join our Telegram channel',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w700, color: kBrand)),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          /* follow us */
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: kSurface2,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: kLine),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Follow us',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  const Text('Daily updates, edits aur naye episodes — sabse pehle.',
                      style: TextStyle(fontSize: 10.5, color: kMuted, height: 1.4)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _followBtn('Telegram', const Color(0xFF2AABEE), 'https://t.me/lovelyanime2025'),
                      const SizedBox(width: 8),
                      _followBtn('YouTube', const Color(0xFFFF0033), 'https://youtube.com/@lovelyanime_2025'),
                      const SizedBox(width: 8),
                      _followBtn('Instagram', const Color(0xFFE1306C), 'https://www.instagram.com/lovelyanime_2025'),
                    ],
                  ),
                ],
              ),
            ),
          ),

          /* advertise */
          ListTile(
            leading: const Icon(Icons.campaign_outlined, color: kMuted, size: 20),
            title: const Text('Advertise with us', style: TextStyle(fontSize: 13.5)),
            subtitle: const Text(
              'Banner/video ad pricing, UPI payment, contact @lovelyanime_admin',
              style: TextStyle(fontSize: 11, color: kMuted),
            ),
            trailing: const Icon(Icons.chevron_right, color: kMuted, size: 18),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AdvertiseScreen()),
            ),
          ),

          ListTile(
            leading: const Icon(Icons.support_agent, color: kMuted, size: 20),
            title: const Text('Contact support', style: TextStyle(fontSize: 13.5)),
            subtitle: const Text('Telegram', style: TextStyle(fontSize: 11, color: kMuted)),
            trailing: const Icon(Icons.chevron_right, color: kMuted, size: 18),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SupportScreen()),
            ),
          ),

          if (FirebaseService.isAdmin)
            ListTile(
              leading: const Icon(Icons.admin_panel_settings, color: kBrand, size: 20),
              title: const Text('Admin console',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
              subtitle: const Text('Playlists, episodes, ads, posts',
                  style: TextStyle(fontSize: 11, color: kMuted)),
              trailing: const Icon(Icons.chevron_right, color: kMuted, size: 18),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AdminScreen()),
              ),
            ),

          ListTile(
            leading: const Icon(Icons.logout, color: kMuted, size: 20),
            title: const Text('Sign out', style: TextStyle(fontSize: 13.5)),
            onTap: () async {
              await FirebaseService.signOut();
              await Store.i.signOut();
              if (mounted) setState(() => _prof = {});
            },
          ),
        ],
      ),
    );
  }

  Widget _followBtn(String label, Color color, String url) {
    return Expanded(
      child: GestureDetector(
        onTap: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withOpacity(0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withOpacity(0.55)),
          ),
          child: Text(label,
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: color)),
        ),
      ),
    );
  }

  Widget _stat(String label, String value, IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: kLine),
        ),
        child: Column(
          children: [
            Icon(icon, size: 15, color: kMuted),
            const SizedBox(height: 5),
            Text(value,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: kBrand)),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 9.5, color: kMuted)),
          ],
        ),
      ),
    );
  }
}

Future<String?> _shrinkToBase64(String path) async {
  try {
    final raw = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(raw, targetWidth: 256);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    return 'data:image/png;base64,${base64Encode(data.buffer.asUint8List())}';
  } catch (_) {
    return null;
  }
}

class MyVideosScreen extends StatefulWidget {
  const MyVideosScreen({super.key});

  @override
  State<MyVideosScreen> createState() => _MyVideosScreenState();
}

class _MyVideosScreenState extends State<MyVideosScreen> {
  List<LocalVideo> _all = [];
  bool _busy = true;
  bool _denied = false;
  String? _folder;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _denied = false;
    });
    final ok = await MediaService.ensurePermission();
    if (!ok) {
      if (mounted) {
        setState(() {
          _busy = false;
          _denied = true;
        });
      }
      return;
    }
    final list = await MediaService.listVideos();
    if (!mounted) return;
    setState(() {
      _all = list;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final folders = <String>{for (final v in _all) v.folder}.toList()..sort();
    final list = _folder == null ? _all : _all.where((v) => v.folder == _folder).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('My Videos'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: Text('${_all.length} videos',
                  style: const TextStyle(fontSize: 11, color: kMuted)),
            ),
          ),
        ],
      ),
      body: _busy
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _denied
              ? const EmptyState(
                  icon: Icons.folder_off_outlined,
                  title: 'Permission chahiye',
                  message: 'Videos dikhane ke liye "Allow" dabao — kuch upload nahi hota.',
                )
              : _all.isEmpty
                  ? const EmptyState(
                      icon: Icons.videocam_off_outlined,
                      title: 'Koi video nahi mili',
                      message: 'Phone mein video files nahi hain.',
                    )
                  : Column(
                      children: [
                        if (folders.length > 1)
                          SizedBox(
                            height: 40,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              children: [
                                _chip('All', _folder == null, () => setState(() => _folder = null)),
                                for (final f in folders)
                                  _chip(f, _folder == f,
                                      () => setState(() => _folder = _folder == f ? null : f)),
                              ],
                            ),
                          ),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                            itemCount: list.length,
                            itemBuilder: (context, i) {
                              final v = list[i];
                              return InkWell(
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => LocalPlayerScreen(video: v)),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 7),
                                  child: Row(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(8),
                                        child: SizedBox(
                                          width: 96,
                                          height: 56,
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              FutureBuilder<String?>(
                                                future: MediaService.thumbFor(v),
                                                builder: (context, snap) {
                                                  final path = snap.data;
                                                  if (path == null) {
                                                    return Container(
                                                      decoration: const BoxDecoration(
                                                        gradient: LinearGradient(colors: [
                                                          Color(0xFF2A3550),
                                                          Color(0xFF40304F)
                                                        ]),
                                                      ),
                                                    );
                                                  }
                                                  return Image.file(File(path),
                                                      fit: BoxFit.cover, cacheWidth: 220);
                                                },
                                              ),
                                              Container(color: Colors.black26),
                                              const Icon(Icons.play_circle_fill,
                                                  color: kBrand, size: 24),
                                              Positioned(
                                                right: 3,
                                                bottom: 3,
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(
                                                      horizontal: 4, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: Colors.black.withOpacity(0.7),
                                                    borderRadius: BorderRadius.circular(3),
                                                  ),
                                                  child: Text(v.durationLabel,
                                                      style: const TextStyle(
                                                          fontSize: 8, color: Colors.white)),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(v.name,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 12, fontWeight: FontWeight.w700)),
                                            const SizedBox(height: 3),
                                            Text('${v.folder} · ${v.sizeLabel} · ${v.durationLabel}',
                                                style: const TextStyle(fontSize: 9.5, color: kMuted)),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? kBrand : kSurface2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: on ? kBrand : kLine),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w700, color: on ? Colors.black : kText)),
        ),
      ),
    );
  }
}

class LocalPlayerScreen extends StatefulWidget {
  final LocalVideo video;
  const LocalPlayerScreen({super.key, required this.video});

  @override
  State<LocalPlayerScreen> createState() => _LocalPlayerScreenState();
}

class _LocalPlayerScreenState extends State<LocalPlayerScreen> {
  VideoPlayerController? _c;
  bool _busy = true;
  bool _showControls = true;
  double _speed = 1.0;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final c = VideoPlayerController.file(File(widget.video.path));
    try {
      await c.initialize();
      await c.play();
      if (!mounted) {
        await c.dispose();
        return;
      }
      c.addListener(_tick);
      setState(() {
        _c = c;
        _busy = false;
      });
      Ads.setPlaying(true);
      _armHide();
    } catch (_) {
      await c.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && (_c?.value.isPlaying ?? false)) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _armHide();
  }

  void _togglePlay() {
    final c = _c;
    if (c == null) return;
    c.value.isPlaying ? c.pause() : c.play();
    setState(() => _showControls = true);
    _armHide();
  }

  void _seekBy(int seconds) {
    final c = _c;
    if (c == null) return;
    final target = c.value.position + Duration(seconds: seconds);
    c.seekTo(target.isNegative ? Duration.zero : target);
    _armHide();
  }

  void _cycleSpeed() {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
    final i = speeds.indexOf(_speed);
    _speed = speeds[(i + 1) % speeds.length];
    _c?.setPlaybackSpeed(_speed);
    setState(() {});
    _armHide();
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    Ads.setPlaying(false);
    _c?.removeListener(_tick);
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    return ValueListenableBuilder<bool>(
      valueListenable: Ads.inPip,
      builder: (context, inPip, _) => Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        top: !inPip,
        child: Stack(
          children: [
            if (c == null)
              Center(
                child: _busy
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : const EmptyState(
                        icon: Icons.error_outline,
                        title: 'Play nahi hua',
                        message: 'Yeh format support nahi karta.',
                      ),
              )
            else
              Center(
                child: AspectRatio(
                  aspectRatio: c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
                  child: GestureDetector(
                    onTap: _toggleControls,
                    onDoubleTap: _togglePlay,
                    child: VideoPlayer(c),
                  ),
                ),
              ),

            /* top bar */
            if (!inPip) AnimatedOpacity(
              opacity: _showControls ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              child: IgnorePointer(
                ignoring: !_showControls,
                child: Container(
                  height: 54,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.black87, Colors.transparent],
                    ),
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Text(widget.video.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12.5, color: Colors.white, fontWeight: FontWeight.w700)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.picture_in_picture_alt, color: Colors.white, size: 20),
                        onPressed: () => Ads.enterPip(),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            /* centre play / skip */
            if (c != null && !inPip)
              AnimatedOpacity(
                opacity: _showControls ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: IgnorePointer(
                  ignoring: !_showControls,
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _round(Icons.replay_10, () => _seekBy(-10)),
                        const SizedBox(width: 26),
                        GestureDetector(
                          onTap: _togglePlay,
                          child: Container(
                            width: 64,
                            height: 64,
                            decoration: const BoxDecoration(color: kBrand, shape: BoxShape.circle),
                            child: Icon(
                              c.value.isPlaying ? Icons.pause : Icons.play_arrow,
                              color: Colors.black,
                              size: 32,
                            ),
                          ),
                        ),
                        const SizedBox(width: 26),
                        _round(Icons.forward_10, () => _seekBy(10)),
                      ],
                    ),
                  ),
                ),
              ),

            /* bottom controls */
            if (c != null && !inPip)
              AnimatedOpacity(
                opacity: _showControls ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: IgnorePointer(
                  ignoring: !_showControls,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 24, 12, 10),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [Colors.black87, Colors.transparent],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                              activeTrackColor: kBrand,
                              inactiveTrackColor: Colors.white24,
                              thumbColor: kBrand,
                            ),
                            child: Slider(
                              value: c.value.duration.inMilliseconds == 0
                                  ? 0
                                  : c.value.position.inMilliseconds
                                      .clamp(0, c.value.duration.inMilliseconds)
                                      .toDouble(),
                              max: c.value.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
                              onChanged: (v) => c.seekTo(Duration(milliseconds: v.toInt())),
                              onChangeEnd: (_) => _armHide(),
                            ),
                          ),
                          Row(
                            children: [
                              Text(_fmt(c.value.position),
                                  style: const TextStyle(fontSize: 10.5, color: Colors.white70)),
                              const Text(' / ', style: TextStyle(fontSize: 10.5, color: Colors.white38)),
                              Text(_fmt(c.value.duration),
                                  style: const TextStyle(fontSize: 10.5, color: Colors.white70)),
                              const Spacer(),
                              GestureDetector(
                                onTap: _cycleSpeed,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: Colors.white12,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text('${_speed}x',
                                      style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800)),
                                ),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  c.value.volume > 0 ? Icons.volume_up : Icons.volume_off,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                onPressed: () {
                                  c.setVolume(c.value.volume > 0 ? 0 : 1);
                                  setState(() {});
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ));
  }

  Widget _round(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.black45,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white24),
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }
}

class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Contact support')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Icon(Icons.support_agent, size: 46, color: kBrand),
          const SizedBox(height: 16),
          const Text('Need help?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text(
            'Report a broken episode, request an anime, or ask about your account.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: kMuted, height: 1.5),
          ),
          const SizedBox(height: 22),
          SizedBox(
            height: 46,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: kBrand,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                final uri = Uri.parse(kSupportUrl);
                final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
                if (!ok && context.mounted) {
                  await launchUrl(uri, mode: LaunchMode.platformDefault);
                }
              },
              child: const Text('Open Telegram'),
            ),
          ),
          const SizedBox(height: 10),
          const Text(kSupportUrl,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: kMuted)),
        ],
      ),
    );
  }
}

/// Simple in-app browser used for support links and "open original".
class WebPageScreen extends StatefulWidget {
  final String url;
  const WebPageScreen({super.key, required this.url});

  @override
  State<WebPageScreen> createState() => _WebPageScreenState();
}

class _WebPageScreenState extends State<WebPageScreen> {
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..loadRequest(Uri.parse(widget.url));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Support')),
      body: WebViewWidget(controller: _controller),
    );
  }
}
