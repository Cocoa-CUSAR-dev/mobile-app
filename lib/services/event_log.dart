// System log: what people do in the app, sent to backend-hub in batches.
//
// Design: cocoa-docs docs/plans/tracking-plan.md §5. In short:
//
// * One queue, kept on the phone, so closing the app or losing signal loses
//   nothing. Each event has an event_uuid made here; the server ignores one
//   it already has, so sending the same batch twice is harmless.
// * "Live" events (a step entered, a wrong answer, leaving the app...) are
//   sent within [liveDelay], so the live page can tell who is stuck. The rest
//   ("bulk": field changes and the like) wait for the next live send, for
//   [bulkDelay], or for [bulkBatch] of them, whichever comes first.
// * Every send takes the whole queue (at most [maxBatch] per request), so
//   bulk events ride along with live ones for free.
// * Leaving the app sends at once ([flushNow] from the lifecycle listener).
// * A failed send is retried after 5 s, 15 s, 60 s, then every 5 minutes.
// * Past [maxQueued] events (days offline), debug events go first.
//
// Logging never gets in the way of the real work: nothing here throws, and
// a failure only means the events wait for the next try.

import 'dart:async';
import 'dart:convert';

import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// Events the live page needs soon (tracking-plan.md §5.1).
const Set<String> liveEvents = {
  'flow_started',
  'step_entered',
  'step_completed',
  'flow_completed',
  'flow_abandoned',
  'validation_failed',
  'error_shown',
  'app_paused',
  'app_resumed',
  'heartbeat',
};

/// Only recorded when the flow's "detail" tick is on.
const Set<String> detailEvents = {'field_focused', 'field_changed', 'screen_viewed', 'button_clicked'};

/// Where the queue is kept between app runs.
abstract class QueueStore {
  Future<String?> read();
  Future<void> write(String value);
}

class SecureQueueStore implements QueueStore {
  static const _key = 'system_log_queue';
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
}

class MemoryQueueStore implements QueueStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async => this.value = value;
}

/// One flow's ticks, from GET /api/v1/system-log/config.
class FlowTick {
  final bool on;
  final bool detail;
  const FlowTick({required this.on, required this.detail});
}

class EventLog {
  EventLog({
    http.Client? client,
    QueueStore? store,
    Future<String?> Function()? token,
    DateTime Function()? now,
    this.liveDelay = const Duration(seconds: 2),
    this.bulkDelay = const Duration(seconds: 30),
    this.appVersion,
    this.enabled = true,
  })  : _client = client ?? http.Client(),
        _store = store ?? SecureQueueStore(),
        _token = token ?? _noToken,
        _now = now ?? DateTime.now;

  /// The one the app uses. Replaced in tests with [EventLog.instance] = ...
  static EventLog instance = EventLog();

  static Future<String?> _noToken() async => null;

  static const int bulkBatch = 30;
  static const int maxBatch = 100;
  static const int maxQueued = 2000;
  static const List<Duration> retryDelays = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 60),
    Duration(minutes: 5),
  ];

  /// Off: nothing is queued or sent. Widget tests run with it off, so the
  /// log's timers never outlive a test.
  final bool enabled;
  final Duration liveDelay;
  final Duration bulkDelay;
  final String? appVersion;
  final http.Client _client;
  final QueueStore _store;
  final Future<String?> Function() _token;
  final DateTime Function() _now;
  final Uuid _uuid = const Uuid();

  final List<Map<String, dynamic>> _queue = [];
  bool _loaded = false;
  Future<void>? _inFlight;
  int _failures = 0;
  Timer? _timer;
  DateTime? _timerDue;
  DateTime? lastSentAt;

  /// Settings from the server; null until the first successful read, and
  /// then nothing is dropped here (the server still checks).
  Map<String, FlowTick>? flows;
  int? configVersion;

  /// posthog.replay_enabled, from the last settings read.
  bool replayEnabled = false;

  /// Signed in or not, the token is read when sending: the same queue
  /// carries the login screen's events and the ones after.
  void useToken(Future<String?> Function() token) => _tokenOverride = token;
  Future<String?> Function()? _tokenOverride;

  /// Opened from LINE with no account yet: the id the server gave this LINE
  /// account, so signing up is logged as the person who added the bot.
  String? get visitorId => _visitorId;
  String? _visitorId;

  /// The sign-in left on this phone by whoever used it before, if any.
  String? _earlierToken;

  /// Opened from LINE by someone with no account. A sign-in still on the
  /// phone is not theirs, so it is left out until they get their own.
  Future<void> becomeVisitor(String id) async {
    _earlierToken = await (_tokenOverride ?? _token)();
    _visitorId = id;
  }

  int get queued => _queue.length;
  List<Map<String, dynamic>> get pending => List.unmodifiable(_queue);

  Uri get _eventsUri => Uri.parse('${apiBaseUrlFor(ApiGroup.systemLog)}${ApiEndpoints.systemLogEvents}');
  Uri get _configUri => Uri.parse('${apiBaseUrlFor(ApiGroup.systemLog)}${ApiEndpoints.systemLogConfig}');

  /// Read the queue left from the last run and the settings. Safe to call
  /// more than once.
  Future<void> start() async {
    if (!enabled) return;
    await _load();
    await loadConfig();
    if (_queue.isNotEmpty) _schedule(liveDelay);
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final saved = await _store.read();
      if (saved != null && saved.isNotEmpty) {
        // Events logged before this read are saved too: skip those.
        final have = {for (final e in _queue) e['event_uuid']};
        final list = (jsonDecode(saved) as List)
            .cast<Map<String, dynamic>>()
            .where((e) => !have.contains(e['event_uuid']));
        _queue.insertAll(0, list);
      }
    } catch (_) {
      // A broken saved queue is dropped; it only ever held log events.
    }
  }

  Future<void> _save() async {
    try {
      await _store.write(jsonEncode(_queue));
    } catch (_) {}
  }

  Future<void> loadConfig() async {
    try {
      final response = await _client.get(_configUri).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      configVersion = body['config_version'] as int?;
      replayEnabled = body['posthog_replay'] == true;
      flows = {
        for (final entry in ((body['flows'] as Map?) ?? {}).entries)
          entry.key as String: FlowTick(
            on: entry.value['on'] == true,
            detail: entry.value['detail'] == true,
          ),
      };
    } catch (_) {}
  }

  /// Whether the settings let this event through. Unknown settings: yes.
  bool wanted(String event, String? flow) {
    final ticks = flows;
    if (ticks == null || flow == null) return true;
    final tick = ticks[flow];
    if (tick == null || !tick.on) return false;
    return !detailEvents.contains(event) || tick.detail;
  }

  /// Queue one event. Never throws.
  void log(
    String event, {
    required String category,
    String? flow,
    String? flowId,
    String? step,
    int? seq,
    String? formId,
    String severity = 'info',
    Map<String, dynamic>? props,
  }) {
    if (!enabled || !wanted(event, flow)) return;
    _queue.add({
      'event_uuid': _uuid.v4(),
      'client_ts': _now().toUtc().toIso8601String(),
      'severity': severity,
      'category': category,
      'event': event,
      'channel': 'mobile',
      if (flow != null && flowId != null) 'flow': flow,
      if (flow != null && flowId != null) 'flow_id': flowId,
      if (step != null) 'step': step,
      if (seq != null) 'seq': seq,
      if (formId != null) 'form_id': formId,
      if (appVersion != null) 'app_version': appVersion,
      'props': props ?? const {},
    });
    _trim();
    unawaited(_save());
    if (liveEvents.contains(event)) {
      _schedule(liveDelay);
    } else if (_queue.length >= bulkBatch) {
      _schedule(Duration.zero);
    } else {
      _schedule(bulkDelay);
    }
  }

  void _trim() {
    if (_queue.length <= maxQueued) return;
    _queue.removeWhere((e) => e['severity'] == 'debug');
    if (_queue.length > maxQueued) _queue.removeRange(0, _queue.length - maxQueued);
  }

  /// Send sooner than planned, never later: a live event arriving while a
  /// bulk timer is set brings the send forward.
  void _schedule(Duration delay) {
    final due = _now().add(delay);
    if (_timer != null && _timerDue != null && !due.isBefore(_timerDue!)) return;
    _timer?.cancel();
    _timerDue = due;
    _timer = Timer(delay, () {
      _timer = null;
      _timerDue = null;
      unawaited(flushNow());
    });
  }

  /// Send everything now (leaving the app, or a test). Returns when done.
  Future<void> flushNow() {
    if (!enabled) return Future.value();
    // One send at a time; a second caller waits for the one running.
    return _inFlight ??= _flush().whenComplete(() => _inFlight = null);
  }

  Future<void> _flush() async {
    await _load();
    {
      while (_queue.isNotEmpty) {
        final batch = _queue.take(maxBatch).toList();
        final ok = await _send(batch, _queue.length - batch.length);
        if (!ok) {
          final wait = retryDelays[_failures.clamp(0, retryDelays.length - 1)];
          _failures++;
          _schedule(wait);
          return;
        }
        _failures = 0;
        _queue.removeRange(0, batch.length);
        await _save();
      }
    }
  }

  Future<bool> _send(List<Map<String, dynamic>> batch, int stillQueued) async {
    try {
      var token = await (_tokenOverride ?? _token)();
      if (_visitorId != null && token == _earlierToken) token = null;
      final response = await _client
          .post(
            _eventsUri,
            headers: {
              'Content-Type': 'application/json',
              'X-Client': 'mobile',
              if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'events': batch,
              'queued': stillQueued,
              if (visitorId != null && (token == null || token.isEmpty)) 'visitor_id': visitorId,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 202 || response.statusCode == 200) {
        lastSentAt = _now();
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final version = body['config_version'] as int?;
        if (version != null && version != configVersion) unawaited(loadConfig());
        return true;
      }
      // 422: this batch can never be taken as it is; drop it rather than
      // block every later event behind it. 401: an expired token, sent
      // again once the app has refreshed it.
      if (response.statusCode == 422) {
        lastSentAt = _now();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// For tests: stop the timer.
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _timerDue = null;
  }
}
