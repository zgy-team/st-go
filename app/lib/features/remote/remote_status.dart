import 'package:st_protocol/st_protocol.dart';

/// 状态卡的语义色调（界面据此选图标与颜色）。
enum RemoteTone { ready, waiting, blocked, offline }

/// `observe` 到界面的映射结果（设计稿 §6.1）。
class RemoteStatusView {
  const RemoteStatusView({
    required this.tone,
    required this.title,
    this.hint = '',
  });

  final RemoteTone tone;
  final String title;

  /// 下一步建议；就绪时为空串。
  final String hint;

  bool get canSend => tone == RemoteTone.ready;
}

/// 柏宝绘手动 tag 的能力门（设计稿 §12.3）。
///
/// 返回 `null` 才能显示/发起；否则是只禁用 tag 入口的中文原因。
/// 对应插件 `manual-tag.js:manualTagStatus` 与 `server/st-remote-poc.mjs`：
/// - `tagProtocol` 必须是 [remoteTagProtocol]（当前为 2）；
/// - `tagStatus` 必须是 `ready`（柏宝绘版本、启用状态、关闭自动生成全部满足）。
String? tagBlockReason(RemoteObserve o) {
  if (o.tagProtocol != remoteTagProtocol) {
    return '电脑端 tag 协议版本不匹配（需要 tagProtocol=$remoteTagProtocol），请更新 st-remote 插件';
  }
  switch (o.tagStatus) {
    case 'ready':
      return null;
    case 'TAG_PLUGIN_MISSING':
      return '电脑没有加载柏宝绘，先在电脑启用它';
    case 'TAG_PLUGIN_VERSION':
      return '此功能仅兼容柏宝绘 v0.3.9，请核对电脑版本';
    case 'TAG_PLUGIN_DISABLED':
      return '请先在电脑启用柏宝绘';
    case 'TAG_AUTO_SETTINGS':
      return '请在电脑柏宝绘关闭「自动生成 tag」和「自动生成图片」后再试';
    case null:
      return '电脑端未上报柏宝绘状态，请更新 st-remote 插件';
    default:
      return '电脑端柏宝绘未就绪（${o.tagStatus}）';
  }
}

/// 把插件原始状态翻成中文文案与「能不能发」。
RemoteStatusView describeRemoteStatus(RemoteObserve o) {
  if (o.workerPresence == 'other-chat') {
    return const RemoteStatusView(
      tone: RemoteTone.blocked,
      title: '电脑在另一条聊天',
      hint: '让电脑页面切到这条聊天后再发',
    );
  }
  if (o.workerPresence == 'delayed') {
    return const RemoteStatusView(
      tone: RemoteTone.waiting,
      title: '电脑页面后台响应较慢',
      hint: '把酒馆标签页切到前台，等几秒自动恢复',
    );
  }
  if (!o.online) {
    return const RemoteStatusView(
      tone: RemoteTone.offline,
      title: '电脑页面没接单',
      hint: '先在电脑上打开酒馆页面并打开 st-remote 面板',
    );
  }
  final blocker = o.workerBlocker;
  if (blocker.isNotEmpty) {
    switch (blocker) {
      case 'BUSY':
        return const RemoteStatusView(
          tone: RemoteTone.waiting,
          title: '电脑正在处理请求',
          hint: '等这条处理完，状态会自动恢复',
        );
      case 'GENERATING':
        return const RemoteStatusView(
          tone: RemoteTone.waiting,
          title: '电脑正在生成回复',
          hint: '生成结束后会自动恢复接单',
        );
      case 'ATTACHMENT':
        return const RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑输入框有待发送的附件',
          hint: '先在电脑处理或移除附件',
        );
      case 'MODEL_OFFLINE':
        return const RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑的模型未连接',
          hint: '先在电脑连接模型',
        );
      case 'EDITING':
        return const RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑正在编辑楼层',
          hint: '先在电脑保存或取消编辑',
        );
      case 'DRAFT':
        return const RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑输入框有草稿',
          hint: '先在电脑发送或清空草稿',
        );
      case 'INPUT_MISSING':
        return const RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑输入框还没就绪',
          hint: '确认电脑打开的是已保存的单人聊天',
        );
      default:
        return RemoteStatusView(
          tone: RemoteTone.blocked,
          title: '电脑未就绪',
          hint: '阻塞原因：$blocker',
        );
    }
  }
  if (o.ready) {
    return const RemoteStatusView(tone: RemoteTone.ready, title: '电脑已就绪');
  }
  return const RemoteStatusView(
    tone: RemoteTone.waiting,
    title: '电脑还没就绪',
    hint: '稍等几秒，状态会自动刷新',
  );
}

/// 任务状态中文名（未知值原样显示）。
String remoteJobStateLabel(String state) {
  switch (state) {
    case RemoteJobStates.queued:
      return '排队中';
    case RemoteJobStates.claimed:
      return '电脑已接单';
    case RemoteJobStates.replied:
      return '电脑已回复';
    case RemoteJobStates.done:
      return '已完成';
    case RemoteJobStates.blocked:
      return '被阻塞';
    case RemoteJobStates.unknown:
      return '结果未知（去电脑核对）';
    case RemoteJobStates.textDone:
      return '文字已完成';
    case RemoteJobStates.imageTimeout:
      return '图片生成超时';
    case RemoteJobStates.noTags:
      return '未写入新 tag';
    default:
      return state;
  }
}

/// 任务动作中文名（未知值原样显示）。
String remoteActionLabel(String action) {
  switch (action) {
    case RemoteActions.send:
      return '发送';
    case RemoteActions.delete:
      return '删除楼层';
    case RemoteActions.roll:
      return '重 roll';
    case RemoteActions.edit:
      return '编辑楼层';
    case RemoteActions.switchChat:
      return '切换聊天';
    case RemoteActions.tag:
      return '柏宝绘 tag';
    default:
      return action;
  }
}

/// 待定请求在界面上的状态文案（阅读器输入条、电脑页恢复提示共用）。
String describePendingRequest(PendingRequest p) {
  if (p.state == PendingRequestState.unknown) {
    final why = p.error.isEmpty
        ? ''
        : '（${StException(StChannel.protocol, p.error).userMessage}）';
    return '无法确认这次${remoteActionLabel(p.action)}的结果$why，请到电脑上核对；不会自动重发';
  }
  if (p.state == PendingRequestState.failed) {
    final why = p.error.isEmpty
        ? ''
        : '（${StException(StChannel.protocol, p.error).userMessage}）';
    return '${remoteActionLabel(p.action)}失败$why；需要时请手动重发';
  }
  if (p.state == PendingRequestState.unconfirmed) {
    return '已发出，但没拿到回执，正在用原请求编号向电脑核对；不会重复发送';
  }
  final job = p.job;
  if (job == null) return '已发送，等待电脑接单…';
  if (job.action == RemoteActions.tag) {
    final label = switch (job.state) {
      RemoteJobStates.queued => '已排队，等待电脑接单',
      RemoteJobStates.claimed => '电脑正在为该楼生成 tag',
      RemoteJobStates.done => '电脑已保存该楼 tag',
      RemoteJobStates.noTags => '柏宝绘已结束，未写入新 tag，可查看电脑端提示',
      RemoteJobStates.blocked => '没有生成 tag',
      RemoteJobStates.unknown => '未确认 tag 已保存',
      _ => remoteJobStateLabel(job.state),
    };
    return '${remoteActionLabel(job.action)}：$label';
  }
  return '${remoteActionLabel(job.action)}：${remoteJobStateLabel(job.state)}';
}

/// 这条待定请求还要再 observe 核对：queued，或 sent 且任务还没有终态。
bool pendingNeedsReconcile(PendingRequest p) {
  if (p.state == PendingRequestState.queued ||
      p.state == PendingRequestState.unconfirmed) {
    return true;
  }
  if (p.state != PendingRequestState.sent) return false;
  final job = p.job;
  return job == null || !RemoteJobStates.isTerminal(job.state);
}

/// 电脑页「待确认请求」要不要列出来：需核对，或者 failed / unknown 等用户去核对。
bool pendingNeedsAttention(PendingRequest p) =>
    pendingNeedsReconcile(p) ||
    p.state == PendingRequestState.failed ||
    p.state == PendingRequestState.unknown;

/// 请求已经有定论（终态、failed 或 unknown），不用再等回执。
bool pendingSettled(PendingRequest p) {
  if (p.state == PendingRequestState.failed ||
      p.state == PendingRequestState.unknown) {
    return true;
  }
  if (p.state != PendingRequestState.sent) return false;
  final job = p.job;
  return job != null && RemoteJobStates.isTerminal(job.state);
}

/// 自适应轮询间隔（设计稿 §8.5）：有排队/已接单任务 1 秒；只有等回复 2 秒；空闲 5 秒。
/// 后台只在「待回复」时由前台服务轮询：固定 2 秒（设计稿 §8.5）。
const remoteBackgroundPollInterval = Duration(seconds: 2);

Duration remotePollInterval(RemoteObserve? observe) {
  var anyReplied = false;
  for (final job in observe?.jobs ?? const <RemoteJob>[]) {
    if (job.state == RemoteJobStates.queued ||
        job.state == RemoteJobStates.claimed) {
      return const Duration(seconds: 1);
    }
    if (job.state == RemoteJobStates.replied) anyReplied = true;
  }
  return anyReplied ? const Duration(seconds: 2) : const Duration(seconds: 5);
}
