class EpSource {
  final String q;
  final String url;
  final String kind; // 'file' | 'embed'
  const EpSource({required this.q, required this.url, required this.kind});

  factory EpSource.fromJson(Map<String, dynamic> j) => EpSource(
        q: (j['q'] ?? 'HD').toString(),
        url: (j['url'] ?? '').toString(),
        kind: (j['kind'] ?? 'embed').toString(),
      );

  bool get isFile => kind == 'file';
}

class Episode {
  final String id;
  final String playlistId;
  final String title;
  final int season;
  final int n;
  final List<EpSource> sources;
  final List<EpSource> downloads;
  final String extraText;
  final String extraLink;

  const Episode({
    required this.id,
    required this.playlistId,
    required this.title,
    required this.season,
    required this.n,
    required this.sources,
    required this.downloads,
    this.extraText = '',
    this.extraLink = '',
  });

  factory Episode.fromJson(Map<String, dynamic> j) => Episode(
        id: (j['id'] ?? '').toString(),
        playlistId: (j['playlistId'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        season: (j['season'] as num?)?.toInt() ?? 1,
        n: (j['n'] as num?)?.toInt() ?? 1,
        sources: ((j['sources'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => EpSource.fromJson(Map<String, dynamic>.from(e)))
            .where((s) => s.url.isNotEmpty)
            .toList(),
        extraText: (j['extraText'] ?? '').toString(),
        extraLink: (j['extraLink'] ?? '').toString(),
        downloads: ((j['downloads'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => EpSource.fromJson(Map<String, dynamic>.from(e)))
            .where((s) => s.url.isNotEmpty)
            .toList(),
      );

  String get label => title.isNotEmpty ? title : 'Episode $n';
}

class Playlist {
  final String id;
  final String title;
  final String desc;
  final String type;
  final String studio;
  final String status;
  final String dub; // sub | official | fan
  final int year;
  final double rating;
  final List<String> genres;
  final List<String> audio;
  final String thumb;
  final String banner;
  final bool featured;
  final int order;

  const Playlist({
    required this.id,
    required this.title,
    required this.desc,
    required this.type,
    required this.studio,
    this.status = '',
    required this.dub,
    required this.year,
    required this.rating,
    required this.genres,
    required this.audio,
    required this.thumb,
    required this.banner,
    required this.featured,
    this.order = -1,
  });

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? 'Untitled').toString(),
        desc: (j['desc'] ?? '').toString(),
        type: (j['type'] ?? 'TV').toString(),
        studio: (j['studio'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        dub: (j['dub'] ?? 'sub').toString(),
        year: (j['year'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
        genres: ((j['genres'] as List?) ?? const []).map((e) => e.toString()).toList(),
        audio: ((j['audio'] as List?) ?? const []).map((e) => e.toString()).toList(),
        thumb: (j['thumb'] ?? '').toString(),
        banner: (j['banner'] ?? '').toString(),
        featured: j['featured'] == true,
        order: (j['order'] as num?)?.toInt() ?? -1,
      );

  String get dubLabel {
    if (dub == 'official') return 'DUB';
    if (dub == 'fan') return 'FANDUB';
    return 'SUB';
  }
}

class SeasonInfo {
  final String id;
  final String playlistId;
  final int number;
  final String name;
  final int year;
  final double rating;

  const SeasonInfo({
    required this.id,
    required this.playlistId,
    required this.number,
    this.name = '',
    this.year = 0,
    this.rating = 0,
  });

  factory SeasonInfo.fromJson(Map<String, dynamic> j) => SeasonInfo(
        id: (j['id'] ?? '').toString(),
        playlistId: (j['playlistId'] ?? '').toString(),
        number: (j['number'] as num?)?.toInt() ?? 1,
        name: (j['name'] ?? '').toString(),
        year: (j['year'] as num?)?.toInt() ?? 0,
        rating: (j['rating'] as num?)?.toDouble() ?? 0,
      );
}

class HomeSection {
  final String title;
  final String source;
  final int limit;
  const HomeSection({required this.title, required this.source, required this.limit});

  factory HomeSection.fromJson(Map<String, dynamic> j) => HomeSection(
        title: (j['title'] ?? 'More').toString(),
        source: (j['source'] ?? 'recent').toString(),
        limit: (j['limit'] as num?)?.toInt() ?? 10,
      );
}

class HomeCollection {
  final String title;
  final List<String> ids;
  const HomeCollection({required this.title, required this.ids});

  factory HomeCollection.fromJson(Map<String, dynamic> j) => HomeCollection(
        title: (j['title'] ?? 'Collection').toString(),
        ids: ((j['ids'] as List?) ?? const []).map((e) => e.toString()).toList(),
      );

  Map<String, dynamic> toJson() => {'title': title, 'ids': ids};
}

class AdItem {
  final String id;
  final String name;
  final String type;      // banner | video | rewarded
  final String image;
  final String videoUrl;
  final String link;
  final String cta;
  final int purchased;
  final int served;
  final int skipAfter;
  final int startAt;
  final int endAt;
  final bool active;
  final String slot;   // small | large

  const AdItem({
    required this.id,
    required this.name,
    this.type = 'banner',
    this.image = '',
    this.videoUrl = '',
    this.link = '',
    this.cta = 'Visit',
    this.purchased = 0,
    this.served = 0,
    this.skipAfter = 0,
    this.startAt = 0,
    this.endAt = 0,
    this.active = true,
    this.slot = 'large',
  });

  bool get isVideo => type == 'video' || type == 'rewarded';

  /// Live right now: active, inside its date window, and views left.
  bool get isLive {
    if (!active) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (startAt > 0 && now < startAt) return false;
    if (endAt > 0 && now > endAt) return false;
    if (purchased > 0 && served >= purchased) return false;
    return true;
  }

  int get left => purchased <= 0 ? -1 : (purchased - served).clamp(0, purchased);

  factory AdItem.fromJson(Map<String, dynamic> j) => AdItem(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        type: (j['type'] ?? 'banner').toString(),
        image: (j['image'] ?? '').toString(),
        videoUrl: (j['videoUrl'] ?? '').toString(),
        link: (j['link'] ?? '').toString(),
        cta: (j['cta'] ?? 'Visit').toString(),
        purchased: (j['impressionsPurchased'] as num?)?.toInt() ?? 0,
        served: (j['impressionsServed'] as num?)?.toInt() ?? 0,
        skipAfter: (j['skipAfter'] as num?)?.toInt() ?? 0,
        startAt: (j['startAt'] as num?)?.toInt() ?? 0,
        endAt: (j['endAt'] as num?)?.toInt() ?? 0,
        active: j['active'] != false,
        slot: (j['slot'] ?? 'large').toString(),
      );
}

class HeroSlide {
  final String id;
  final String type;      // playlist | custom
  final String playlistId;
  final String image;
  final String title;
  final String subtitle;
  final String url;

  const HeroSlide({
    required this.id,
    required this.type,
    this.playlistId = '',
    this.image = '',
    this.title = '',
    this.subtitle = '',
    this.url = '',
  });

  factory HeroSlide.fromJson(Map<String, dynamic> j) => HeroSlide(
        id: (j['id'] ?? '').toString(),
        type: (j['type'] ?? 'playlist').toString(),
        playlistId: (j['playlistId'] ?? '').toString(),
        image: (j['image'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        subtitle: (j['subtitle'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
      );
}

class HomeLayout {
  final List<String> tabs;
  final List<String> categories;
  final List<HomeSection> sections;
  final String announcement;
  final String heroId;
  final List<HeroSlide> heroSlides;
  final bool heroEnabled;
  final List<String> heroHidden;
  final List<HomeCollection> collections;

  const HomeLayout({
    required this.tabs,
    required this.categories,
    required this.sections,
    this.announcement = '',
    this.heroId = '',
    this.heroSlides = const [],
    this.heroEnabled = true,
    this.heroHidden = const [],
    this.collections = const [],
  });

  static const HomeLayout fallback = HomeLayout(
    tabs: ['All', 'Trending', 'Movie', 'Anime', 'TV', 'Kids'],
    categories: ['All', 'Japan', 'India', 'China', 'Korea'],
    sections: [
      HomeSection(title: 'Trending Now 🔥', source: 'recent', limit: 12),
      HomeSection(title: 'Top rated ⚡', source: 'rating', limit: 12),
    ],
  );

  factory HomeLayout.fromJson(Map<String, dynamic> j) {
    final tabs = ((j['tabs'] as List?) ?? const []).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    final cats = ((j['categories'] as List?) ?? const []).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
    final secs = ((j['sections'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => HomeSection.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.title.isNotEmpty)
        .toList();
    return HomeLayout(
      tabs: tabs.isEmpty ? fallback.tabs : tabs,
      categories: cats.isEmpty ? fallback.categories : cats,
      sections: secs.isEmpty ? fallback.sections : secs,
      announcement: (j['announcement'] ?? '').toString(),
      heroId: (j['heroId'] ?? '').toString(),
      heroEnabled: j['heroEnabled'] != false,
      heroHidden: ((j['heroHidden'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      collections: ((j['collections'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => HomeCollection.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      heroSlides: ((j['heroSlides'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => HeroSlide.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

class Library {
  final int version;
  final List<Playlist> playlists;
  final List<Episode> episodes;
  final List<SeasonInfo> seasons;
  final HomeLayout home;

  const Library({
    required this.version,
    required this.playlists,
    required this.episodes,
    this.seasons = const [],
    this.home = HomeLayout.fallback,
  });

  factory Library.fromJson(Map<String, dynamic> j) => Library(
        version: (j['version'] as num?)?.toInt() ?? 0,
        playlists: ((j['playlists'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        seasons: ((j['seasons'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => SeasonInfo.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      episodes: ((j['episodes'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Episode.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        home: (j['home'] is Map)
            ? HomeLayout.fromJson(Map<String, dynamic>.from(j['home'] as Map))
            : HomeLayout.fallback,
      );

  SeasonInfo? seasonInfo(String playlistId, int number) {
    for (final s in seasons) {
      if (s.playlistId == playlistId && s.number == number) return s;
    }
    return null;
  }

  List<Episode> episodesOf(String playlistId) {
    final list = episodes.where((e) => e.playlistId == playlistId).toList()
      ..sort((a, b) {
        final s = a.season.compareTo(b.season);
        return s != 0 ? s : a.n.compareTo(b.n);
      });
    return list;
  }

  Playlist? byId(String id) {
    for (final p in playlists) {
      if (p.id == id) return p;
    }
    return null;
  }
}
