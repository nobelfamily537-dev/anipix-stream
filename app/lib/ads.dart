import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Ads master switch. Set to true to turn Start.io ads back on.
const bool kAdsEnabled = false;

/// Start.io ads — the Android side implements the channel.
class Ads {
  /// true while the app is in picture-in-picture (UI should be bare).
  static final ValueNotifier<bool> inPip = ValueNotifier<bool>(false);
  static bool _hooked = false;

  static void _hookPip() {
    if (_hooked) return;
    _hooked = true;
    try {
      _ch.setMethodCallHandler((call) async {
        if (call.method == 'pipOn') inPip.value = true;
        if (call.method == 'pipOff') inPip.value = false;
        return null;
      });
    } catch (_) {}
  }

  static const MethodChannel _ch = MethodChannel('anipix/ads');

  /// Full screen ad when opening a playlist.
  static Future<bool> interstitial() async {
    if (!kAdsEnabled) return false;
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('interstitial') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Tells Android a video is on screen, so leaving the app drops into PiP.
  static Future<void> setPlaying(bool playing) async {
    _hookPip();
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('setPlaying', {'playing': playing});
    } catch (_) {}
  }

  /// Shares a generated PNG from the app cache.
  static Future<bool> shareImage(String path, String text) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('shareImage', {'path': path, 'text': text}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Shrinks the app into a floating window (Android 8+).
  static Future<bool> enterPip() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('pip') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Rewarded video when an episode is opened.
  static Future<bool> rewarded() async {
    if (!kAdsEnabled) return false;
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('rewarded') ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// Start.io banner, hosted by a native view.
class StartioBanner extends StatelessWidget {
  final double height;
  const StartioBanner({super.key, this.height = 50});

  @override
  Widget build(BuildContext context) {
    if (!kAdsEnabled) return const SizedBox.shrink();
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return Container(
      height: height,
      alignment: Alignment.center,
      color: Colors.transparent,
      child: const AndroidView(
        viewType: 'anipix/banner',
        creationParams: <String, dynamic>{},
        creationParamsCodec: StandardMessageCodec(),
      ),
    );
  }
}
