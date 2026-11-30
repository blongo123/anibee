import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 0.2.61 — THE PICTURE THAT MOVES, NOT THE PAGE.
///
/// The episode video is one mpv texture shown by two screens: the watch
/// page's inline slot (16:9, full width, right under the status bar) and
/// the full-screen player. Going full screen used to be a page slide —
/// the video "teleported" — and coming back was an instant cut. Flutter's
/// [Hero] is exactly the tool for the opposite: both ends carry the same
/// tag, and while the route animates the SAME texture is drawn once, in
/// an overlay, in a rect interpolated between the two slots. So the
/// picture grows out of its slot into the whole screen, and shrinks back
/// into it, while everything around it fades.
///
/// Both widgets must use this one tag — a second hero with the same tag
/// on the same route throws.
const String kVideoHeroTag = 'anibee-video';

/// The shuttle both ends of the flight share: black behind the picture
/// (so the letterbox bars are always black, never the page), square-ish
/// corners that straighten out as the picture reaches the full screen.
HeroFlightShuttleBuilder videoHeroFlightBuilder(VideoController controller) {
  return (
    BuildContext flightContext,
    Animation<double> animation,
    HeroFlightDirection direction,
    BuildContext fromHeroContext,
    BuildContext toHeroContext,
  ) {
    return AnimatedBuilder(
      animation: animation,
      builder: (BuildContext context, Widget? _) {
        final double t = Curves.easeOutCubic.transform(
          animation.value.clamp(0.0, 1.0),
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(12 * (1 - t)),
          child: ColoredBox(
            color: Colors.black,
            child: Video(
              controller: controller,
              fit: BoxFit.contain,
              controls: NoVideoControls,
              subtitleViewConfiguration: const SubtitleViewConfiguration(
                visible: false,
              ),
            ),
          ),
        );
      },
    );
  };
}
