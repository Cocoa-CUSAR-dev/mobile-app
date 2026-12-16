// Web build: PostHog's browser script, started through window.cocoaReplay
// in web/index.html. See replay.dart for when it runs.
import 'dart:js_interop';

@JS('cocoaReplay.start')
external void _start(JSString key, JSString host);

@JS('cocoaReplay.identify')
external void _identify(JSString userId);

@JS('cocoaReplay.reset')
external void _reset();

void startWebReplay(String key, String host) {
  try {
    _start(key.toJS, host.toJS);
  } catch (_) {}
}

void identifyWebReplay(String userId) {
  try {
    _identify(userId.toJS);
  } catch (_) {}
}

void resetWebReplay() {
  try {
    _reset();
  } catch (_) {}
}
