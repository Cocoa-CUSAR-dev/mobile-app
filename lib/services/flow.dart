// One attempt at a task (tracking-plan.md §3): register, login, or filling a
// form. A screen starts a Flow, reports its steps, and lets it go.
//
// The backend records the end (`flow_completed`) itself when the save
// arrives, because ServiceProvider sends the open attempt's id as X-Flow-Id.
// So a screen only calls [UserFlow.finished] after a successful save, to stop
// the heartbeat, and [UserFlow.abandon] when the person leaves without saving.

import 'dart:async';

import 'package:cocoa_supply/services/event_log.dart';
import 'package:uuid/uuid.dart';

class UserFlow {
  UserFlow._(this.name, this.id, {this.formId});

  /// The attempt in front of the person now; its id goes out as X-Flow-Id.
  static UserFlow? current;

  /// Sent every [heartbeatEvery] while an attempt is open, the app is in
  /// front and nothing else was sent, so the live page can tell "stuck on
  /// this screen" from "phone in a pocket" (tracking-plan.md §5.3).
  static const Duration heartbeatEvery = Duration(seconds: 30);
  static Timer? _heartbeat;
  static bool _inFront = true;

  final String name;
  final String id;
  String? formId;
  int _seq = 0;
  String? _step;
  bool _ended = false;
  final Map<String, Timer> _fieldTimers = {};
  final Map<String, int?> _fieldLengths = {};

  /// Start an attempt; ends the one before it, if any, as abandoned.
  static UserFlow start(String name, {String? formId, Map<String, dynamic>? props}) {
    final previous = current;
    if (previous != null && !previous._ended) previous.abandon('replaced');
    final flow = UserFlow._(name, const Uuid().v4(), formId: formId);
    current = flow;
    flow._log('flow_started', props: props);
    _startHeartbeat();
    return flow;
  }

  bool get isOpen => !_ended;

  static const Symbol _flowIdKey = #systemLogFlowId;

  /// The attempt id a request should carry: one set by [sendingFor] (an
  /// answer queued offline, resent later), else the open attempt's.
  static String? get requestFlowId {
    final queued = Zone.current[_flowIdKey];
    if (queued is String) return queued;
    final open = current?.isOpen == true ? current : null;
    open?.flushFields();
    return open?.id;
  }

  /// Run [send] with requests carrying [flowId], so an answer saved offline
  /// closes the attempt it came from when it finally reaches the backend.
  static Future<T> sendingFor<T>(String? flowId, Future<T> Function() send) =>
      flowId == null ? send() : runZoned(send, zoneValues: {_flowIdKey: flowId});
  String? get step => _step;

  void _log(String event, {String? step, String severity = 'info', Map<String, dynamic>? props}) {
    if (_ended) return;
    EventLog.instance.log(
      event,
      category: 'flow',
      flow: name,
      flowId: id,
      step: step ?? _step,
      seq: _seq++,
      formId: formId,
      severity: severity,
      props: props,
    );
  }

  /// A new step on screen. The one before it counts as completed.
  void enter(String step) {
    if (_step == step) return;
    if (_step != null) _log('step_completed', step: _step);
    _step = step;
    _log('step_entered', step: step);
  }

  /// A value changed. Only the field's name and how long the value is are
  /// sent, never what was typed; one event per field per second at most.
  void fieldChanged(String field, {int? length}) {
    if (_ended || !EventLog.instance.enabled) return;
    _fieldTimers[field]?.cancel();
    _fieldLengths[field] = length;
    _fieldTimers[field] = Timer(const Duration(seconds: 1), () => _sendField(field));
  }

  void _sendField(String field) {
    _fieldTimers.remove(field)?.cancel();
    final length = _fieldLengths.remove(field);
    _log('field_changed', props: {'field': field, if (length != null) 'length': length});
  }

  /// Send typing still waiting for its 1 s pause now. Called before a request
  /// goes out (the save among them) and before giving up, so the last field
  /// typed is not lost when the person taps Save within that second.
  void flushFields() {
    for (final field in _fieldTimers.keys.toList()) {
      _sendField(field);
    }
  }

  /// The app refused what was entered. `fields` names the fields; `rule`
  /// says which check, when there is one.
  void invalid(List<String> fields, {String? rule}) => _log(
        'validation_failed',
        severity: 'warn',
        props: {'fields': fields, if (rule != null) 'rule': rule},
      );

  /// An error was shown. `kind` is a short code, not the message text.
  void error(String kind, {int? status}) =>
      _log('error_shown', severity: 'warn', props: {'kind': kind, if (status != null) 'status': status});

  void back() => _log('back_pressed');

  /// Left without saving. `reason`: cancel, back, draft, replaced...
  void abandon(String reason) {
    if (_ended) return;
    flushFields();
    _log('flow_abandoned', props: {'reason': reason});
    _end();
  }

  /// Saved: the backend wrote flow_completed. Stop the heartbeat.
  void finished() => _end();

  void _end() {
    _ended = true;
    for (final timer in _fieldTimers.values) {
      timer.cancel();
    }
    _fieldTimers.clear();
    _fieldLengths.clear();
    if (identical(current, this)) {
      current = null;
      _stopHeartbeat();
    }
  }

  // ---- app in front / behind (called from the lifecycle listener in main.dart)

  static void appPaused() {
    _inFront = false;
    current?._log('app_paused');
    unawaited(EventLog.instance.flushNow());
  }

  static void appResumed() {
    _inFront = true;
    current?._log('app_resumed');
  }

  static void _startHeartbeat() {
    _heartbeat?.cancel();
    if (!EventLog.instance.enabled) return;
    _heartbeat = Timer.periodic(heartbeatEvery, (_) => beat());
  }

  static void _stopHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  /// One heartbeat, if one is due. Public for tests.
  static void beat({DateTime? now}) {
    final flow = current;
    if (flow == null || !_inFront) return;
    final last = EventLog.instance.lastSentAt;
    final at = now ?? DateTime.now();
    if (last != null && at.difference(last) < heartbeatEvery) return;
    flow._log('heartbeat');
  }

  /// For tests.
  static void reset() {
    current = null;
    _inFront = true;
    _stopHeartbeat();
  }
}
