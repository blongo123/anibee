import '../models.dart';
import '../settings_store.dart';
import 'anilist_service.dart';

/// Rank For You candidates — pure, unit-tested.
///
/// Rules (the viewer's own signals, all local):
/// * never the titles already in Continue Watching ([watchedIds]);
/// * never a title the viewer disliked ([excludeIds]);
/// * never a title sharing a genre with something they disliked
///   ([avoidGenres]) — that is the "stuff similar to it" part;
/// * earlier seeds (most recently watched, liked first) win ties, and
///   the list is interleaved so one show cannot fill the whole row.
List<Anime> rankForYou({
  required List<List<Anime>> perSeed,
  required Set<int> watchedIds,
  required Set<int> excludeIds,
  required Set<String> avoidGenres,
  int limit = 18,
}) {
  final List<Anime> out = <Anime>[];
  final Set<String> seenTitles = <String>{};
  final Set<int> seenIds = <int>{};
  int longest = 0;
  for (final List<Anime> bucket in perSeed) {
    if (bucket.length > longest) longest = bucket.length;
  }
  // Round-robin across the seeds: index 0 of each seed, then index 1…
  // A skipped candidate never ends the pass — later indices still run.
  for (int round = 0; round < longest; round++) {
    for (final List<Anime> bucket in perSeed) {
      if (round >= bucket.length) continue;
      final Anime anime = bucket[round];
      final int? id = anime.anilistId;
      if (id != null && (watchedIds.contains(id) || excludeIds.contains(id))) {
        continue;
      }
      if (!seenIds.add(id ?? -anime.id.hashCode)) continue;
      if (!seenTitles.add(anime.title.toLowerCase().trim())) continue;
      final bool banned = anime.genres.any(
        (String g) => avoidGenres.contains(g.toLowerCase()),
      );
      if (banned) continue;
      out.add(anime);
      if (out.length >= limit) return out;
    }
  }
  return out;
}

/// The "For You" feed (0.2.39): built from what the viewer watched,
/// finished and liked, and steered AWAY from what they disliked.
///
/// Signals, in order: liked titles (ViewerStore), then Continue
/// Watching (SettingsStore.watchHistory), newest first. For each seed
/// AniList recommendations are pulled, topped up by genre-similar
/// titles when recommendations are thin. Empty on any failure — the
/// Home section hides itself.
class ForYouService {
  ForYouService({AniListService? anilist})
    : anilist = anilist ?? AniListService();

  final AniListService anilist;

  Future<List<Anime>> build({
    required List<WatchEntry> history,
    required Set<String> liked,
    required Set<String> disliked,
    int limit = 18,
  }) async {
    // Seeds: liked titles first (strong signal), then recent history.
    final List<({int id, List<String> genres})> seeds =
        <({int id, List<String> genres})>[];
    final Set<int> seedIds = <int>{};
    for (final WatchEntry e in history) {
      final int? id = e.anilistId;
      if (id == null || disliked.contains(e.key)) continue;
      if (!seedIds.add(id)) continue;
      seeds.add((id: id, genres: e.genres));
      if (seeds.length >= 3) break;
    }
    // A liked title that is not in history still counts — it is the
    // clearest "more like this" the viewer has given.
    for (final String key in liked) {
      final int? id = int.tryParse(key);
      if (id == null || !seedIds.add(id)) continue;
      seeds.insert(0, (id: id, genres: const <String>[]));
      if (seeds.length >= 3) break;
    }
    if (seeds.isEmpty) return <Anime>[];

    final Set<String> avoidGenres = <String>{};
    for (final WatchEntry e in history) {
      if (!disliked.contains(e.key)) continue;
      for (final String g in e.genres) {
        avoidGenres.add(g.toLowerCase());
      }
    }
    final Set<int> watchedIds = <int>{
      for (final WatchEntry e in history)
        if (e.anilistId != null) e.anilistId!,
    };
    final Set<int> excludeIds = <int>{
      for (final String key in disliked) ?int.tryParse(key),
    };

    // 0.2.72: three seeds at most, all asked AT THE SAME TIME. This used
    // to walk up to five seeds one after another, and each seed could
    // ask AniList twice — ten requests in a row, at every launch, on the
    // same 30-a-minute allowance the page the user was opening needed.
    // That is why the rows and the tabs felt like they took a minute.
    final List<List<Anime>> buckets = await Future.wait<List<Anime>>(
      <Future<List<Anime>>>[for (final seed in seeds) _bucketFor(seed)],
    );
    final List<List<Anime>> perSeed = <List<Anime>>[];
    for (final List<Anime> bucket in buckets) {
      if (bucket.isNotEmpty) perSeed.add(bucket);
    }
    if (perSeed.isEmpty) return <Anime>[];

    return rankForYou(
      perSeed: perSeed,
      watchedIds: watchedIds,
      excludeIds: excludeIds,
      avoidGenres: avoidGenres,
      limit: limit,
    );
  }

  /// One seed's candidates: AniList's own recommendations, topped up by
  /// genre — the genre call only when the first came back thin.
  Future<List<Anime>> _bucketFor(({int id, List<String> genres}) seed) async {
    List<Anime> bucket = await anilist.recommendationsFor(seed.id, limit: 10);
    if (bucket.length < 4 && seed.genres.isNotEmpty) {
      final List<Anime> byGenre = await anilist.similarByGenre(
        seed.genres,
        excludeId: seed.id,
        limit: 10,
      );
      bucket = <Anime>[...bucket, ...byGenre];
    }
    return bucket;
  }
}
