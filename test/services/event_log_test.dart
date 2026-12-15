import 'dart:convert';

import 'package:cocoa_supply/services/event_log.dart';
import 'package:cocoa_supply/services/flow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A server that answers with [status] and remembers each batch.
class _Server {
  _Server({this.status = 202, this.flows});
  int status;
  final Map<String, dynamic>? flows;
  final List<Map<String, dynamic>> batches = [];
  final List<Map<String, String>> headers = [];

  late final MockClient client = MockClient((request) async {
    if (request.method == 'GET') {
      return http.Response(jsonEncode({'config_version': 1, 'flows': flows ?? {}}), 200);
    }
    batches.add(jsonDecode(request.body) as Map<String, dynamic>);
    headers.add(request.headers);
    return http.Response(jsonEncode({'accepted': 1, 'config_version': 1}), status);
  });

  List<String> get sent => [
        for (final b in batches)
          for (final e in (b['events'] as List)) e['event'] as String,
      ];
}

EventLog _log(_Server server, {QueueStore? store}) => EventLog(
      client: server.client,
      store: store ?? MemoryQueueStore(),
      token: () async => 'tok',
      liveDelay: Duration.zero,
      bulkDelay: const Duration(hours: 1),
    );

void main() {
  tearDown(() {
    EventLog.instance.dispose();
    UserFlow.reset();
  });

  test('a live event goes out with the bulk ones waiting before it', () async {
    final server = _Server();
    final log = _log(server);

    log.log('field_changed', category: 'flow');
    await Future<void>.delayed(Duration.zero);
    expect(server.batches, isEmpty, reason: 'bulk waits');

    log.log('step_entered', category: 'flow');
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(server.batches, hasLength(1));
    expect(server.sent, ['field_changed', 'step_entered']);
    expect(server.headers.single['Authorization'], 'Bearer tok');
    expect(server.headers.single['X-Client'], 'mobile');
    expect(log.queued, 0);
    log.dispose();
  });

  test('someone from LINE with no account yet sends their visitor id, until signed in', () async {
    final server = _Server();
    String? token = 'of the last person on this phone';
    final log = EventLog(
      client: server.client,
      store: MemoryQueueStore(),
      token: () async => token,
      liveDelay: Duration.zero,
      bulkDelay: const Duration(hours: 1),
    );
    await log.becomeVisitor('v1');
    EventLog.instance = log;

    UserFlow.start('register');
    await log.flushNow();
    expect(server.batches.last['visitor_id'], 'v1');
    expect(server.headers.last.containsKey('Authorization'), isFalse);

    token = 'tok';
    UserFlow.start('register');
    await log.flushNow();
    expect(server.batches.last.containsKey('visitor_id'), isFalse);
  });

  test('a failed send keeps the events for the next try', () async {
    final server = _Server(status: 503);
    final log = _log(server);

    log.log('step_entered', category: 'flow');
    await log.flushNow();
    expect(log.queued, 1);

    server.status = 202;
    await log.flushNow();
    expect(log.queued, 0);
    // Same event_uuid both times, so the server keeps one.
    final uuids = [for (final b in server.batches) (b['events'] as List).single['event_uuid']];
    expect(uuids.toSet(), hasLength(1));
    log.dispose();
  });

  test('a batch the server can never take is dropped, not retried forever', () async {
    final server = _Server(status: 422);
    final log = _log(server);

    log.log('step_entered', category: 'flow');
    await log.flushNow();

    expect(log.queued, 0);
    log.dispose();
  });

  test('the queue survives a restart', () async {
    final store = MemoryQueueStore();
    final offline = _Server(status: 503);
    final first = _log(offline, store: store);
    first.log('field_changed', category: 'flow');
    await Future<void>.delayed(Duration.zero);
    first.dispose();

    final server = _Server();
    final second = _log(server, store: store);
    await second.start();
    await second.flushNow();

    expect(server.sent, ['field_changed']);
    second.dispose();
  });

  test('a flow switched off sends nothing; detail events need their tick', () async {
    final server = _Server(flows: {
      'login': {'on': false, 'detail': false},
      'fill_form': {'on': true, 'detail': false},
    });
    final log = _log(server);
    await log.loadConfig();

    expect(log.wanted('step_entered', 'login'), isFalse);
    expect(log.wanted('step_entered', 'fill_form'), isTrue);
    expect(log.wanted('field_changed', 'fill_form'), isFalse);
    expect(log.wanted('register_completed', null), isTrue, reason: 'business events');
    log.dispose();
  });

  test('a flow numbers its events and ends once', () async {
    final server = _Server();
    EventLog.instance = _log(server);

    final flow = UserFlow.start('fill_form', formId: 'f1');
    flow.enter('question:a');
    flow.enter('question:b');
    flow.abandon('closed');
    flow.abandon('closed');
    await EventLog.instance.flushNow();

    final events = [for (final b in server.batches) ...(b['events'] as List)];
    expect([for (final e in events) e['event']],
        ['flow_started', 'step_entered', 'step_completed', 'step_entered', 'flow_abandoned']);
    expect([for (final e in events) e['seq']], [0, 1, 2, 3, 4]);
    expect(events.every((e) => e['flow_id'] == flow.id && e['form_id'] == 'f1'), isTrue);
    expect(UserFlow.current, isNull);
  });

  test('typing still waiting for its pause is sent before the save, not lost', () async {
    final server = _Server(flows: {
      'fill_form': {'on': true, 'detail': true, 'until': null, 'forms': null},
    });
    EventLog.instance = _log(server);
    await EventLog.instance.loadConfig();

    final flow = UserFlow.start('fill_form');
    flow.enter('question:test_code');
    flow.fieldChanged('test_code', length: 1);
    // Save tapped at once: the request goes out before the 1 s pause ends.
    flow.flushFields();
    flow.finished();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await EventLog.instance.flushNow();

    final events = [for (final b in server.batches) ...(b['events'] as List)];
    final typed = events.where((e) => e['event'] == 'field_changed').toList();
    expect(typed, hasLength(1), reason: 'sent once, not again when the timer would have fired');
    expect(typed.single['props'], {'field': 'test_code', 'length': 1});
  });

  test('an answer resent after being saved offline carries its own attempt id', () async {
    final server = _Server();
    EventLog.instance = _log(server);
    final now = UserFlow.start('fill_form');

    expect(UserFlow.requestFlowId, now.id, reason: 'normally the open attempt');
    final inside = await UserFlow.sendingFor('queued-attempt', () async {
      await Future<void>.delayed(Duration.zero); // across an await, too
      return UserFlow.requestFlowId;
    });
    expect(inside, 'queued-attempt');
    expect(UserFlow.requestFlowId, now.id, reason: 'only inside the resend');
    expect(await UserFlow.sendingFor(null, () async => UserFlow.requestFlowId), now.id);
  });

  test('no heartbeat while something was sent recently or the app is away', () async {
    final server = _Server();
    EventLog.instance = _log(server);
    UserFlow.start('login');
    await EventLog.instance.flushNow();
    final sentAt = EventLog.instance.lastSentAt!;

    UserFlow.beat(now: sentAt.add(const Duration(seconds: 5)));
    expect(EventLog.instance.queued, 0);

    UserFlow.beat(now: sentAt.add(const Duration(seconds: 31)));
    expect(EventLog.instance.pending.last['event'], 'heartbeat');

    UserFlow.appPaused();
    await EventLog.instance.flushNow();
    UserFlow.beat(now: sentAt.add(const Duration(minutes: 5)));
    expect(server.sent.where((e) => e == 'heartbeat'), hasLength(1));
  });
}
