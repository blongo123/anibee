import 'package:flutter/material.dart';

import '../services/viewer_store.dart';
import '../theme.dart';
import 'top_notification.dart';
import 'ui_kit.dart';

/// The "you" half of the detail page (0.2.38): the account picker, the
/// like / dislike buttons and the comments block.
///
/// Likes, dislikes and comments all need an account, exactly as asked:
/// tapping any of them while logged out opens [showLoginSheet], which
/// asks whether to use AniList or MAL. Both are already connected
/// through Settings → Accounts (OAuth); this only decides which one the
/// viewer wants to be shown as. Choosing either changes nothing else —
/// lists, sync and playback are untouched.
///
/// Comments are stored on the device for now: there is no AniBee server
/// to hold a shared comment thread yet, so a comment is visible to this
/// install (and in its backup) but not to other people. The UI says so
/// once, quietly, instead of pretending otherwise.

/// Asks which account to use. Returns 'anilist' / 'mal' when the viewer
/// picked a connected one, null when they dismissed it.
Future<String?> showLoginSheet(
  BuildContext context, {
  required bool anilistConnected,
  required bool malConnected,
  String? current,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext context) {
      final UiColors c = UiColors.of(context);
      final Color accent = Theme.of(context).colorScheme.primary;
      Widget provider({
        required String id,
        required String label,
        required String badge,
        required Color badgeColor,
        required bool connected,
      }) {
        final bool selected = current == id;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: connected
                ? () => Navigator.of(context).pop(id)
                : () => TopNotification.show(
                      context,
                      'Connect $label in Settings → Accounts first.',
                    ),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: connected ? c.chip : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? accent : Theme.of(context).dividerColor,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: badgeColor,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        color: badgeColor == Colors.white
                            ? Colors.black
                            : Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          label,
                          style: TextStyle(
                            color: c.primary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          connected
                              ? (selected
                                  ? 'Logged in'
                                  : 'Connected — tap to use this profile')
                              : 'Not connected — Settings → Accounts',
                          style: TextStyle(
                            color: c.secondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    connected
                        ? Icons.chevron_right_rounded
                        : Icons.link_off_rounded,
                    size: 18,
                    color: c.secondary,
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return SafeArea(
        child: Container(
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
          decoration: BoxDecoration(
            color: isDarkOf(context) ? AppTheme.cardDark : AppTheme.cardLight,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Log in to AniBee',
                style: TextStyle(
                  color: c.primary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Pick the profile you want to appear as. Your lists, sync '
                'and playback stay exactly as they are.',
                style: TextStyle(color: c.secondary, fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 16),
              provider(
                id: 'anilist',
                label: 'AniList',
                badge: 'AL',
                badgeColor: const Color(0xFF2F6FED),
                connected: anilistConnected,
              ),
              provider(
                id: 'mal',
                label: 'MyAnimeList',
                badge: 'MAL',
                badgeColor: const Color(0xFF2E51A2),
                connected: malConnected,
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(
                    'Not now',
                    style: TextStyle(color: c.secondary, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

bool isDarkOf(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// Like / dislike pair. Needs an account; the callback decides what to
/// do when logged out.
class RatingBar extends StatelessWidget {
  const RatingBar({
    super.key,
    required this.liked,
    required this.disliked,
    required this.loggedIn,
    required this.onLike,
    required this.onDislike,
  });

  final bool liked;
  final bool disliked;
  final bool loggedIn;
  final VoidCallback onLike;
  final VoidCallback onDislike;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    Widget button({
      required IconData icon,
      required bool active,
      required VoidCallback onTap,
    }) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(30),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: active ? accent.withValues(alpha: 0.18) : c.chip,
            borderRadius: BorderRadius.circular(30),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                icon,
                size: 17,
                color: active ? accent : c.primary,
              ),
              if (active) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  '1',
                  style: TextStyle(
                    color: accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        button(
          icon: liked ? Icons.thumb_up_rounded : Icons.thumb_up_off_alt_rounded,
          active: liked,
          onTap: onLike,
        ),
        const SizedBox(width: 8),
        button(
          icon: disliked
              ? Icons.thumb_down_rounded
              : Icons.thumb_down_off_alt_rounded,
          active: disliked,
          onTap: onDislike,
        ),
        if (!loggedIn) ...<Widget>[
          const SizedBox(width: 8),
          Text(
            'Log in to rate',
            style: TextStyle(color: c.secondary, fontSize: 11.5),
          ),
        ],
      ],
    );
  }
}

/// The comments block. Logged out it is a single "Log in to comment"
/// row; logged in it is a composer plus the newest comments first.
class CommentsSection extends StatefulWidget {
  const CommentsSection({
    super.key,
    required this.animeKey,
    required this.viewer,
    required this.provider,
    required this.onLogIn,
  });

  final String animeKey;
  final ViewerStore viewer;

  /// 'anilist' / 'mal' when logged in, null otherwise.
  final String? provider;
  final VoidCallback onLogIn;

  @override
  State<CommentsSection> createState() => _CommentsSectionState();
}

class _CommentsSectionState extends State<CommentsSection> {
  final TextEditingController _controller = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _author => widget.provider == 'mal' ? 'MAL user' : 'AniList user';

  Future<void> _send() async {
    if (_sending) return;
    final String text = _controller.text.trim();
    if (text.isEmpty) return;
    setState(() => _sending = true);
    await widget.viewer.addComment(
      key: widget.animeKey,
      author: _author,
      text: text,
      provider: widget.provider ?? '',
    );
    _controller.clear();
    if (mounted) setState(() => _sending = false);
    if (mounted) {
      FocusScope.of(context).unfocus();
      TopNotification.show(context, 'Comment posted.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    final List<Comment> items = widget.viewer.commentsFor(widget.animeKey);
    final bool loggedIn = widget.provider != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 26, 16, 10),
          child: Row(
            children: <Widget>[
              Text(
                'Comments',
                style: TextStyle(
                  color: c.primary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 8),
              if (items.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: c.chip,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${items.length}',
                    style: TextStyle(
                      color: c.secondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: UiCard(
            padding: const EdgeInsets.all(14),
            child: loggedIn
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          _Avatar(label: _author, accent: accent),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              maxLines: 3,
                              minLines: 1,
                              textInputAction: TextInputAction.newline,
                              style: TextStyle(
                                color: c.primary,
                                fontSize: 13.5,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: 'Add a comment…',
                                hintStyle: TextStyle(
                                  color: c.secondary,
                                  fontSize: 13.5,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                                filled: true,
                                fillColor: c.chip,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          CircleAction(
                            icon: Icons.send_rounded,
                            size: 40,
                            onTap: _sending ? null : _send,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Comments stay on this device for now.',
                        style: TextStyle(color: c.secondary, fontSize: 11),
                      ),
                    ],
                  )
                : Row(
                    children: <Widget>[
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 18,
                        color: c.secondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Log in to comment, like and dislike.',
                          style: TextStyle(color: c.secondary, fontSize: 13),
                        ),
                      ),
                      PrimaryPill(
                        label: 'Log in',
                        icon: null,
                        dense: true,
                        onTap: widget.onLogIn,
                      ),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: 10),
        for (final Comment item in items)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: UiCard(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _Avatar(label: item.author, accent: accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                item.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c.primary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              _ago(item.createdAt),
                              style: TextStyle(
                                color: c.secondary,
                                fontSize: 11,
                              ),
                            ),
                            if (item.provider.isNotEmpty) ...<Widget>[
                              const SizedBox(width: 8),
                              Text(
                                item.provider == 'mal' ? 'MAL' : 'AL',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          item.text,
                          style: TextStyle(
                            color: c.primary,
                            fontSize: 13.5,
                            height: 1.4,
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: InkWell(
                            onTap: () => widget.viewer
                                .removeComment(widget.animeKey, item.id),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                'Delete',
                                style: TextStyle(
                                  color: c.secondary,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  static String _ago(DateTime at) {
    final Duration d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'now';
    if (d.inMinutes < 60) return '${d.inMinutes}m';
    if (d.inHours < 24) return '${d.inHours}h';
    if (d.inDays < 7) return '${d.inDays}d';
    return '${(d.inDays / 7).floor()}w';
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.label, required this.accent});

  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final String initials = label
        .split(RegExp(r'\s+'))
        .where((String w) => w.isNotEmpty)
        .take(2)
        .map((String w) => w[0])
        .join()
        .toUpperCase();
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.18),
        shape: BoxShape.circle,
      ),
      child: Text(
        initials.isEmpty ? '?' : initials,
        style: TextStyle(
          color: accent,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
