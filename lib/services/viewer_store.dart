import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the viewer chose for themselves (0.2.38): which account they are
/// "logged in" as, the titles they liked / disliked, their comments, and
/// how they want the detail page to look.
///
/// This is the local half of the feature. The login itself already
/// lives in Settings → Accounts (AniList or MAL, both OAuth); this store
/// only records WHICH of the two the viewer picked to be their profile,
/// plus everything that hangs off being logged in:
///
///  * a like / dislike per title (+1 / -1), which feeds "For You";
///  * comments per title, newest first;
///  * the detail page's display options.
///
/// Stored in SharedPreferences, so it survives restarts and is included
/// in the app's backup.
class Comment {
  const Comment({
    required this.id,
    required this.author,
    required this.text,
    required this.createdAt,
    this.provider = '',
  });

  final String id;
  final String author;
  final String text;
  final DateTime createdAt;

  /// 'anilist' / 'mal' — shown as a small badge, so a comment says where
  /// the profile came from.
  final String provider;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'author': author,
        'text': text,
        'at': createdAt.toIso8601String(),
        'provider': provider,
      };

  static Comment? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final String? id = raw['id'] as String?;
    final String? text = raw['text'] as String?;
    if (id == null || text == null) return null;
    return Comment(
      id: id,
      author: raw['author'] as String? ?? 'You',
      text: text,
      createdAt:
          DateTime.tryParse(raw['at'] as String? ?? '') ?? DateTime.now(),
      provider: raw['provider'] as String? ?? '',
    );
  }
}

/// Display options for the detail page — the "make it yours" switches.
class DetailOptions {
  const DetailOptions({
    this.banner = true,
    this.people = true,
    this.trailer = true,
    this.comments = true,
    this.compact = false,
  });

  /// Wide banner art above the poster. Off = poster head only.
  final bool banner;

  /// Characters + Staff blocks in the overview tab.
  final bool people;

  /// Trailer card in the overview tab.
  final bool trailer;

  /// Comments block in the overview tab.
  final bool comments;

  /// Tighter cards (smaller posters in the Related / More like this
  /// lists) — for people who want more on screen at once.
  final bool compact;

  DetailOptions copyWith({
    bool? banner,
    bool? people,
    bool? trailer,
    bool? comments,
    bool? compact,
  }) {
    return DetailOptions(
      banner: banner ?? this.banner,
      people: people ?? this.people,
      trailer: trailer ?? this.trailer,
      comments: comments ?? this.comments,
      compact: compact ?? this.compact,
    );
  }
}

class ViewerStore extends ChangeNotifier {
  ViewerStore._();

  /// One store for the whole app (the detail page and, later, For You).
  static final ViewerStore instance = ViewerStore._();

  static const String _kProvider = 'viewer_provider';
  static const String _kRatings = 'viewer_ratings';
  static const String _kComments = 'viewer_comments';
  static const String _kOptBanner = 'detail_banner';
  static const String _kOptPeople = 'detail_people';
  static const String _kOptTrailer = 'detail_trailer';
  static const String _kOptComments = 'detail_comments';
  static const String _kOptCompact = 'detail_compact';

  /// 'anilist' or 'mal' — null until the viewer picks one.
  String? provider;

  /// Keyed by the anime key (AniList id when known, else the app id).
  Map<String, int> ratings = <String, int>{};
  Map<String, List<Comment>> comments = <String, List<Comment>>{};
  DetailOptions options = const DetailOptions();

  bool _loaded = false;
  bool get loaded => _loaded;

  bool get isLoggedIn => provider != null;

  /// True when the provider the viewer picked is actually connected in
  /// Settings → Accounts.
  bool isConnected({required bool anilist, required bool mal}) {
    if (provider == null) return false;
    return provider == 'anilist' ? anilist : mal;
  }

  Future<void> load() async {
    if (_loaded) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    provider = prefs.getString(_kProvider);
    ratings = _decodeRatings(prefs.getString(_kRatings));
    comments = _decodeComments(prefs.getString(_kComments));
    options = DetailOptions(
      banner: prefs.getBool(_kOptBanner) ?? true,
      people: prefs.getBool(_kOptPeople) ?? true,
      trailer: prefs.getBool(_kOptTrailer) ?? true,
      comments: prefs.getBool(_kOptComments) ?? true,
      compact: prefs.getBool(_kOptCompact) ?? false,
    );
    _loaded = true;
    notifyListeners();
  }

  Future<void> setProvider(String? value) async {
    provider = value;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (value == null) {
      await prefs.remove(_kProvider);
    } else {
      await prefs.setString(_kProvider, value);
    }
    notifyListeners();
  }

  /// +1 = liked, -1 = disliked, 0 = cleared. Tapping the same button
  /// again clears it, so a mis-tap is one more tap away from fixed.
  Future<void> toggleRating(String key, int value) async {
    final int current = ratings[key] ?? 0;
    if (current == value) {
      ratings.remove(key);
    } else {
      ratings[key] = value;
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRatings, jsonEncode(ratings));
    notifyListeners();
  }

  int ratingFor(String key) => ratings[key] ?? 0;

  /// Titles the viewer liked — the positive signal for For You.
  Set<String> get likedKeys => <String>{
        for (final MapEntry<String, int> e in ratings.entries)
          if (e.value > 0) e.key,
      };

  /// Titles the viewer disliked — For You hides these and their
  /// neighbours.
  Set<String> get dislikedKeys => <String>{
        for (final MapEntry<String, int> e in ratings.entries)
          if (e.value < 0) e.key,
      };

  List<Comment> commentsFor(String key) =>
      List<Comment>.unmodifiable(comments[key] ?? const <Comment>[]);

  Future<void> addComment({
    required String key,
    required String author,
    required String text,
    String provider = '',
  }) async {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final List<Comment> list = <Comment>[
      Comment(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        author: author,
        text: trimmed,
        createdAt: DateTime.now(),
        provider: provider,
      ),
      ...commentsFor(key),
    ];
    comments[key] = list;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kComments, _encodeComments());
    notifyListeners();
  }

  Future<void> removeComment(String key, String id) async {
    final List<Comment> list = commentsFor(key)
        .where((Comment c) => c.id != id)
        .toList();
    if (list.isEmpty) {
      comments.remove(key);
    } else {
      comments[key] = list;
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kComments, _encodeComments());
    notifyListeners();
  }

  Future<void> setOption(String name, bool value) async {
    switch (name) {
      case 'banner':
        options = options.copyWith(banner: value);
      case 'people':
        options = options.copyWith(people: value);
      case 'trailer':
        options = options.copyWith(trailer: value);
      case 'comments':
        options = options.copyWith(comments: value);
      case 'compact':
        options = options.copyWith(compact: value);
    }
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool('detail_$name', value);
    notifyListeners();
  }

  static Map<String, int> _decodeRatings(String? raw) {
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final Map<String, dynamic> map =
          jsonDecode(raw) as Map<String, dynamic>;
      return <String, int>{
        for (final MapEntry<String, dynamic> e in map.entries)
          if (e.value is num) e.key: (e.value as num).toInt(),
      };
    } catch (_) {
      return <String, int>{};
    }
  }

  static Map<String, List<Comment>> _decodeComments(String? raw) {
    if (raw == null || raw.isEmpty) return <String, List<Comment>>{};
    try {
      final Map<String, dynamic> map =
          jsonDecode(raw) as Map<String, dynamic>;
      return <String, List<Comment>>{
        for (final MapEntry<String, dynamic> e in map.entries)
          if (e.value is List)
            e.key: <Comment>[
              for (final Object? c in e.value as List<dynamic>)
                if (Comment.fromJson(c) != null) Comment.fromJson(c)!,
            ],
      };
    } catch (_) {
      return <String, List<Comment>>{};
    }
  }

  String _encodeComments() {
    return jsonEncode(<String, Object?>{
      for (final MapEntry<String, List<Comment>> e in comments.entries)
        e.key: e.value.map((Comment c) => c.toJson()).toList(),
    });
  }
}
