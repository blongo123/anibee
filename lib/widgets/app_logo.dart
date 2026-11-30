import 'package:flutter/material.dart';

/// In-app logo.
///
/// 0.2.61 used to try
/// `https://raw.githubusercontent.com/sezkc16/anibee/main/assets/logo.jpg`
/// first and fall back to the bundled asset — but the repo is private, so
/// that URL answered 404 every single time and the app paid one wasted
/// request (plus a failed decode) on each launch for a picture it already
/// ships with. The bundled asset is the logo now: zero network, instant
/// first frame.
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, required this.size, this.borderRadius = 8});

  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Image.asset(
        'assets/logo.jpg',
        width: size,
        height: size,
        fit: BoxFit.cover,
      ),
    );
  }
}
