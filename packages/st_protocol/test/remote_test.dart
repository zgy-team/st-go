import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('RemoteObserve.fromJson 解析插件 observe 返回', () {
    final o = RemoteObserve.fromJson({
      'epoch': 'e-1',
      'serverVersion': '0.1.22',
      'recoveryProtocol': 2,
      'tagProtocol': 2,
      'tagStatus': 'ready',
      'online': true,
      'workerPresence': 'fresh',
      'ready': true,
      'canSwitch': true,
      'workerBlocker': '',
      'chatVersion': 'v1:10:20:30',
      'draftScope': 'd1',
      'readerScope': 'r1',
      'jobs': [
        {
          'id': 'a' * 32,
          'action': 'send',
          'state': 'replied',
          'created': 100,
          'updated': 200,
          'reason': '',
          'steps': [
            {'state': 'queued', 'time': 100, 'reason': ''},
            {'state': 'replied', 'time': 200, 'reason': ''},
          ],
        },
        {'id': 'b' * 32, 'action': 'tag', 'state': 'done'},
      ],
    });
    expect(o.epoch, 'e-1');
    expect(o.serverVersion, '0.1.22');
    expect(o.recoveryProtocol, 2);
    expect(o.tagStatus, 'ready');
    expect(o.online, isTrue);
    expect(o.workerPresence, 'fresh');
    expect(o.ready, isTrue);
    expect(o.canSwitch, isTrue);
    expect(o.chatVersion, 'v1:10:20:30');
    expect(o.jobs, hasLength(2));
    expect(o.jobs.first.steps, hasLength(2));
    expect(o.activeJob?.id, 'a' * 32);
  });

  test('RemoteObserve.fromJson 缺省值与离线', () {
    final o = RemoteObserve.fromJson({
      'epoch': 'e-2',
      'serverVersion': '0.1.22',
      'online': false,
      'workerPresence': 'absent',
      'tagStatus': null,
      'jobs': [],
    });
    expect(o.ready, isFalse);
    expect(o.canSwitch, isFalse);
    expect(o.tagStatus, isNull);
    expect(o.chatVersion, isNull);
    expect(o.jobs, isEmpty);
    expect(o.activeJob, isNull);
  });

  test('RemoteJobStates 终态与活跃判断', () {
    expect(RemoteJobStates.isActive('queued'), isTrue);
    expect(RemoteJobStates.isActive('claimed'), isTrue);
    expect(RemoteJobStates.isActive('replied'), isTrue);
    expect(RemoteJobStates.isActive('done'), isFalse);
    expect(RemoteJobStates.terminal.contains('text_done'), isTrue);
    expect(RemoteJobStates.terminal.contains('queued'), isFalse);
  });

  test('RemoteTarget / FloorRef 序列化', () {
    expect(const RemoteTarget(avatar: 'a.png', chat: 'c').toJson(), {
      'avatar': 'a.png',
      'chat': 'c',
    });
    const ref = FloorRef(
      index: 3,
      sendDate: 'Thu, 25 Dec 2025 09:00:00 GMT',
      swipeId: 0,
      isUser: false,
      contentVersion: '0123456789abcd',
    );
    expect(ref.toJson()['index'], 3);
    expect(ref.toJson()['contentVersion'], '0123456789abcd');
    expect(ref.toJson().containsKey('sendDate'), isTrue);
    expect(remoteErrorCodes.contains('WORKER_OFFLINE'), isTrue);
  });
}
