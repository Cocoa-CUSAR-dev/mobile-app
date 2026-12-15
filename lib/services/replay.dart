// System log: PostHog session replay on the phone, for watching how a tester
// got stuck (tracking-plan.md).
//
// Off unless both are true: the app was built with
// --dart-define=POSTHOG_KEY=phc_... (the write-only project token), and the
// admin setting posthog.replay_enabled is on (test days only).
// Only recordings: no autocapture of events (the system log has those).
//
// Android / iOS: every text and image is masked.
// Web (GitHub Pages / LIFF, what farmers actually use): Flutter draws on one
// canvas, so the recording is a 2 fps video of it and NOTHING can be masked;
// names, phone numbers and answers are visible. Testers must agree to being
// recorded before replay is turned on (team decision, 2026-12-13).

import 'package:flutter/foundation.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

import 'replay_web_stub.dart' if (dart.library.js_interop) 'replay_web.dart';

const String _key = String.fromEnvironment('POSTHOG_KEY');
const String _host = String.fromEnvironment('POSTHOG_HOST', defaultValue: 'https://us.i.posthog.com');

bool _started = false;

/// Who is signed in, kept until recording starts: the sign-in check usually
/// finishes before the settings that switch recording on have arrived.
String? _userId;

/// Start recording (once). Does nothing when replay is off. Never throws.
Future<void> startReplay(bool enabled) async {
  if (!enabled || _started || _key.isEmpty) return;
  _started = true;
  if (kIsWeb) {
    startWebReplay(_key, _host);
    if (_userId != null) identifyWebReplay(_userId!);
    return;
  }
  try {
    final config = PostHogConfig(_key)
      ..host = _host
      ..captureApplicationLifecycleEvents = false
      ..sessionReplay = true
      ..sessionReplayConfig.maskAllTexts = true
      ..sessionReplayConfig.maskAllImages = true;
    await Posthog().setup(config);
    if (_userId != null) await Posthog().identify(userId: _userId!);
  } catch (_) {
    _started = false;
  }
}

/// Tie the recording to a person by user id only, never name or phone.
/// Called at every sign-in (the app's start-up check, login, sign-up).
Future<void> identifyReplay(String? userId) async {
  if (userId == null || userId.isEmpty || userId == _userId) return;
  _userId = userId;
  if (!_started) return;
  if (kIsWeb) {
    identifyWebReplay(userId);
    return;
  }
  try {
    await Posthog().identify(userId: userId);
  } catch (_) {}
}

/// Logout: the next person on this phone is someone else, so their
/// recording must not be filed under the last one.
Future<void> resetReplay() async {
  _userId = null;
  if (!_started) return;
  if (kIsWeb) {
    resetWebReplay();
    return;
  }
  try {
    await Posthog().reset();
  } catch (_) {}
}
