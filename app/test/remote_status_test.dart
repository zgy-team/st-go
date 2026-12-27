import 'package:flutter_test/flutter_test.dart';
import 'package:st_go/features/remote/remote_status.dart';
import 'package:st_protocol/st_protocol.dart';

RemoteObserve _observe({
  bool online = true,
  String presence = 'fresh',
  bool ready = true,
  String blocker = '',
}) => RemoteObserve(
  epoch: 'e-1',
  serverVersion: '0.1.22',
  online: online,
  workerPresence: presence,
  ready: ready,
  workerBlocker: blocker,
);

void main() {
  group('describeRemoteStatus 对应设计稿 §6.1', () {
    test('页面没接单（offline + absent / expired）', () {
      for (final presence in ['absent', 'expired']) {
        final v = describeRemoteStatus(
          _observe(online: false, presence: presence, ready: false),
        );
        expect(v.title, '电脑页面没接单');
        expect(v.tone, RemoteTone.offline);
        expect(v.canSend, isFalse);
        expect(v.hint, isNotEmpty);
      }
    });

    test('电脑在另一条聊天 / 页面后台', () {
      final other = describeRemoteStatus(
        _observe(online: false, presence: 'other-chat', ready: false),
      );
      expect(other.title, '电脑在另一条聊天');
      expect(other.canSend, isFalse);

      // delayed 即使 ready=true 也不让发。
      final delayed = describeRemoteStatus(
        _observe(presence: 'delayed', ready: true),
      );
      expect(delayed.title, '电脑页面后台响应较慢');
      expect(delayed.tone, RemoteTone.waiting);
      expect(delayed.canSend, isFalse);
    });

    test('workerBlocker 各原因有中文标题与建议', () {
      final expected = <String, String>{
        'BUSY': '电脑正在处理请求',
        'GENERATING': '电脑正在生成回复',
        'ATTACHMENT': '电脑输入框有待发送的附件',
        'MODEL_OFFLINE': '电脑的模型未连接',
        'EDITING': '电脑正在编辑楼层',
        'DRAFT': '电脑输入框有草稿',
        'INPUT_MISSING': '电脑输入框还没就绪',
      };
      for (final e in expected.entries) {
        final v = describeRemoteStatus(_observe(ready: false, blocker: e.key));
        expect(v.title, e.value, reason: e.key);
        expect(v.canSend, isFalse, reason: e.key);
        expect(v.hint, isNotEmpty, reason: e.key);
      }
      final unknown = describeRemoteStatus(
        _observe(ready: false, blocker: 'SOMETHING_NEW'),
      );
      expect(unknown.title, '电脑未就绪');
      expect(unknown.hint, contains('SOMETHING_NEW'));
      expect(unknown.canSend, isFalse);
    });

    test('ready=true 且无阻塞才可发送', () {
      final v = describeRemoteStatus(_observe());
      expect(v.title, '电脑已就绪');
      expect(v.tone, RemoteTone.ready);
      expect(v.canSend, isTrue);
      expect(v.hint, isEmpty);
    });

    test('online 但未就绪且无阻塞：等待', () {
      final v = describeRemoteStatus(_observe(ready: false));
      expect(v.title, '电脑还没就绪');
      expect(v.tone, RemoteTone.waiting);
      expect(v.canSend, isFalse);
    });
  });

  test('任务状态与动作中文名，未知值原样显示', () {
    expect(remoteJobStateLabel(RemoteJobStates.queued), '排队中');
    expect(remoteJobStateLabel(RemoteJobStates.claimed), '电脑已接单');
    expect(remoteJobStateLabel(RemoteJobStates.replied), '电脑已回复');
    expect(remoteJobStateLabel(RemoteJobStates.done), '已完成');
    expect(remoteJobStateLabel(RemoteJobStates.blocked), '被阻塞');
    expect(remoteJobStateLabel('future_state'), 'future_state');

    expect(remoteActionLabel(RemoteActions.send), '发送');
    expect(remoteActionLabel(RemoteActions.roll), '重 roll');
    expect(remoteActionLabel(RemoteActions.switchChat), '切换聊天');
    expect(remoteActionLabel('new_action'), 'new_action');
  });

  test('自适应轮询间隔：空闲 5 秒、排队/接单 1 秒、等回复 2 秒', () {
    RemoteJob job(String state) => RemoteJob(
      id: '00000000000000000000000000000000',
      action: RemoteActions.send,
      state: state,
      created: 1,
      updated: 1,
    );
    RemoteObserve obs(List<RemoteJob> jobs) => RemoteObserve(
      epoch: 'e-1',
      serverVersion: '0.1.22',
      online: true,
      workerPresence: 'fresh',
      ready: true,
      jobs: jobs,
    );
    expect(remotePollInterval(null), const Duration(seconds: 5));
    expect(remotePollInterval(obs(const [])), const Duration(seconds: 5));
    expect(
      remotePollInterval(obs([job(RemoteJobStates.done)])),
      const Duration(seconds: 5),
    );
    expect(
      remotePollInterval(obs([job(RemoteJobStates.queued)])),
      const Duration(seconds: 1),
    );
    expect(
      remotePollInterval(obs([job(RemoteJobStates.claimed)])),
      const Duration(seconds: 1),
    );
    expect(
      remotePollInterval(obs([job(RemoteJobStates.replied)])),
      const Duration(seconds: 2),
    );
    // 有排队就不管顺序都按 1 秒问。
    expect(
      remotePollInterval(
        obs([job(RemoteJobStates.replied), job(RemoteJobStates.queued)]),
      ),
      const Duration(seconds: 1),
    );
  });

  _pendingStatusTests();

  test('柏宝绘手动 tag：协议门、插件状态与错误文案', () {
    RemoteObserve tagObs({int protocol = 2, String? status = 'ready'}) =>
        RemoteObserve(
          epoch: 'e-1',
          serverVersion: '0.1.22',
          online: true,
          workerPresence: 'fresh',
          ready: true,
          tagProtocol: protocol,
          tagStatus: status,
        );
    expect(remoteTagProtocol, 2);
    expect(tagBlockReason(tagObs()), isNull);
    expect(tagBlockReason(tagObs(protocol: 1)), contains('协议版本'));
    expect(tagBlockReason(tagObs(protocol: 3)), contains('协议版本'));
    expect(tagBlockReason(tagObs(status: null)), isNotEmpty);
    expect(
      tagBlockReason(tagObs(status: 'TAG_PLUGIN_MISSING')),
      '电脑没有加载柏宝绘，先在电脑启用它',
    );
    expect(
      tagBlockReason(tagObs(status: 'TAG_PLUGIN_VERSION')),
      '此功能仅兼容柏宝绘 v0.3.9，请核对电脑版本',
    );
    expect(tagBlockReason(tagObs(status: 'TAG_PLUGIN_DISABLED')), '请先在电脑启用柏宝绘');
    expect(
      tagBlockReason(tagObs(status: 'TAG_AUTO_SETTINGS')),
      '请在电脑柏宝绘关闭「自动生成 tag」和「自动生成图片」后再试',
    );
    expect(tagBlockReason(tagObs(status: 'FUTURE')), contains('FUTURE'));
    expect(remoteActionLabel(RemoteActions.tag), '柏宝绘 tag');
    expect(
      StException(StChannel.protocol, 'TAG_PLUGIN_VERSION').userMessage,
      contains('0.3.9'),
    );
    expect(
      StException(StChannel.protocol, 'TAG_SAVED').userMessage,
      contains('已保存'),
    );
  });

  test('待定的手动 tag 请求：失败/未知文案带动作名，不冒充发送', () {
    PendingRequest tagReq(String state, {String error = ''}) => PendingRequest(
      requestId: '00000000000000000000000000000000',
      target: const RemoteTarget(avatar: 'a.png', chat: 'c'),
      action: RemoteActions.tag,
      epoch: 'e1',
      state: state,
      error: error,
      createdAt: 0,
      updatedAt: 0,
    );
    final failed = describePendingRequest(
      tagReq(PendingRequestState.failed, error: 'TAG_PLUGIN_MISSING'),
    );
    expect(failed, contains('柏宝绘 tag失败'));
    expect(failed, contains('电脑没有加载柏宝绘'));
    final unknown = describePendingRequest(
      tagReq(PendingRequestState.unknown, error: 'RECEIPT_TIMEOUT'),
    );
    expect(unknown, contains('柏宝绘 tag'));
    expect(unknown, contains('不会自动重发'));

    PendingRequest tagJob(String state) => PendingRequest(
      requestId: '00000000000000000000000000000000',
      target: const RemoteTarget(avatar: 'a.png', chat: 'c'),
      action: RemoteActions.tag,
      epoch: 'e1',
      state: PendingRequestState.sent,
      job: RemoteJob(
        id: '00000000000000000000000000000000',
        action: RemoteActions.tag,
        state: state,
        created: 1,
        updated: 2,
      ),
      createdAt: 0,
      updatedAt: 0,
    );
    expect(
      describePendingRequest(tagJob(RemoteJobStates.queued)),
      '柏宝绘 tag：已排队，等待电脑接单',
    );
    expect(
      describePendingRequest(tagJob(RemoteJobStates.claimed)),
      '柏宝绘 tag：电脑正在为该楼生成 tag',
    );
    expect(
      describePendingRequest(tagJob(RemoteJobStates.done)),
      '柏宝绘 tag：电脑已保存该楼 tag',
    );
    expect(
      describePendingRequest(tagJob(RemoteJobStates.noTags)),
      contains('未写入新 tag'),
    );
    expect(pendingSettled(tagJob(RemoteJobStates.noTags)), isTrue);
    expect(pendingSettled(tagJob(RemoteJobStates.done)), isTrue);
  });

  test('待确认请求：哪些要展示、哪些能再核对', () {
    PendingRequest req(String s, {RemoteJob? job}) => PendingRequest(
      requestId: generateRequestId(),
      target: const RemoteTarget(avatar: 'a.png', chat: 'c'),
      action: RemoteActions.send,
      epoch: 'e-1',
      state: s,
      job: job,
      createdAt: 1,
      updatedAt: 1,
    );
    const queuedJob = RemoteJob(
      id: '00000000000000000000000000000000',
      action: RemoteActions.send,
      state: RemoteJobStates.queued,
      created: 1,
      updated: 1,
    );
    const doneJob = RemoteJob(
      id: '00000000000000000000000000000000',
      action: RemoteActions.send,
      state: RemoteJobStates.done,
      created: 1,
      updated: 2,
    );

    expect(pendingNeedsReconcile(req(PendingRequestState.queued)), isTrue);
    expect(
      pendingNeedsReconcile(req(PendingRequestState.sent)),
      isTrue,
      reason: 'sent 但没有任务快照，得再问一次',
    );
    expect(
      pendingNeedsReconcile(req(PendingRequestState.sent, job: queuedJob)),
      isTrue,
    );
    expect(
      pendingNeedsReconcile(req(PendingRequestState.sent, job: doneJob)),
      isFalse,
    );
    expect(pendingNeedsReconcile(req(PendingRequestState.failed)), isFalse);
    expect(pendingNeedsReconcile(req(PendingRequestState.unknown)), isFalse);

    expect(pendingNeedsAttention(req(PendingRequestState.queued)), isTrue);
    expect(
      pendingNeedsAttention(req(PendingRequestState.failed)),
      isTrue,
      reason: '失败记录也要让人看见',
    );
    expect(pendingNeedsAttention(req(PendingRequestState.unknown)), isTrue);
    expect(
      pendingNeedsAttention(req(PendingRequestState.sent, job: doneJob)),
      isFalse,
    );

    expect(pendingSettled(req(PendingRequestState.queued)), isFalse);
    expect(
      pendingSettled(req(PendingRequestState.sent, job: queuedJob)),
      isFalse,
    );
    expect(pendingSettled(req(PendingRequestState.sent, job: doneJob)), isTrue);
    expect(pendingSettled(req(PendingRequestState.sent)), isFalse);
    expect(pendingSettled(req(PendingRequestState.failed)), isTrue);
    expect(pendingSettled(req(PendingRequestState.unknown)), isTrue);
    expect(
      pendingNeedsReconcile(req(PendingRequestState.acknowledged)),
      isFalse,
    );
    expect(
      pendingNeedsAttention(req(PendingRequestState.acknowledged)),
      isFalse,
    );
    expect(pendingSettled(req(PendingRequestState.acknowledged)), isTrue);
  });
}

void _pendingStatusTests() {
  test('待定请求：排队中→发送中→失败→未知 文案', () {
    PendingRequest p(String state, {RemoteJob? job, String error = ''}) =>
        PendingRequest(
          requestId: '00000000000000000000000000000000',
          target: const RemoteTarget(avatar: 'a.png', chat: 'c'),
          action: RemoteActions.send,
          epoch: 'e1',
          state: state,
          text: 'hi',
          job: job,
          error: error,
          createdAt: 0,
          updatedAt: 0,
        );
    expect(
      describePendingRequest(p(PendingRequestState.queued)),
      '已发送，等待电脑接单…',
    );
    expect(
      describePendingRequest(
        p(
          PendingRequestState.sent,
          job: const RemoteJob(
            id: '00000000000000000000000000000000',
            action: RemoteActions.send,
            state: RemoteJobStates.claimed,
            created: 1,
            updated: 2,
          ),
        ),
      ),
      '发送：电脑已接单',
    );
    expect(
      describePendingRequest(
        p(PendingRequestState.failed, error: 'WORKER_OFFLINE'),
      ),
      contains('电脑页面没接单'),
    );
    expect(
      describePendingRequest(
        p(PendingRequestState.unknown, error: 'QUEUE_RESET'),
      ),
      contains('不会自动重发'),
    );
    expect(
      describePendingRequest(
        p(PendingRequestState.unknown, error: 'RECOVERY_UNSUPPORTED'),
      ),
      contains('无法核对'),
    );
    expect(
      describePendingRequest(p(PendingRequestState.acknowledged)),
      contains('本地占用已解除'),
    );
  });

  test('后台待回复轮询固定 2 秒（设计稿 §8.5）', () {
    expect(remoteBackgroundPollInterval, const Duration(seconds: 2));
  });
}
