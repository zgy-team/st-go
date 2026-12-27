import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:st_protocol/st_protocol.dart';

import '../../core/config.dart';
import '../../state/providers.dart';

/// 登录页：服务器地址 + 账号 + 密码（密码只用于登录，不落盘）。
///
/// 站点前面有 home-auth 统一登录（Caddy forward_auth）时，登录会报
/// GATEWAY_REQUIRED，此时多出一段「站点登录」账号密码，先过站点再登 ST。
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _server = TextEditingController(text: kDefaultServer);
  final _handle = TextEditingController();
  final _password = TextEditingController();
  final _gatewayUser = TextEditingController();
  final _gatewayPassword = TextEditingController();
  final _gatewayCode = TextEditingController();
  bool _busy = false;
  bool _gatewayRequired = false;
  bool _gatewayAuthed = false;
  String? _totpPending;
  String? _error;
  List<String> _recentServers = const [];

  @override
  void initState() {
    super.initState();
    _loadRecentServers();
  }

  Future<void> _loadRecentServers() async {
    final List<String> servers;
    try {
      servers = await ref.read(sessionStoreProvider).loadRecentServers();
    } on Object {
      return;
    }
    if (!mounted || servers.isEmpty) return;
    setState(() {
      _recentServers = servers;
      if (_server.text.trim().isEmpty) _server.text = servers.first;
    });
  }

  void _pickServer(String server) {
    if (_busy) return;
    setState(() {
      _server.text = server;
      // 站点挑战、登录会话与凭据都只属于原服务器；换地址时全部丢弃，
      // 不得把旧站点的站点账号/密码或验证码带给新服务器。
      if (_gatewayRequired ||
          _gatewayAuthed ||
          _totpPending != null ||
          _gatewayUser.text.isNotEmpty ||
          _gatewayPassword.text.isNotEmpty) {
        _forgetGatewayContext();
      }
    });
  }

  /// 站点登录状态（已认证会话或两步验证 pending/验证码）只属于发起它的
  /// 服务器与站点账号；换服务器或改站点身份后必须放弃旧挑战。
  void _resetGatewayAuthState() {
    _gatewayAuthed = false;
    _totpPending = null;
    _gatewayCode.clear();
  }

  /// 服务器或站点账号改变后，旧站点的整个登录上下文（含已输入的密码）
  /// 不再属于新的目标，不能只撤销认证标记而把密码留给下一次提交。
  void _forgetGatewayContext() {
    _resetGatewayAuthState();
    _gatewayRequired = false;
    _gatewayUser.clear();
    _gatewayPassword.clear();
  }

  void _onServerChanged(String _) {
    if (!_gatewayRequired &&
        !_gatewayAuthed &&
        _totpPending == null &&
        _gatewayUser.text.isEmpty &&
        _gatewayPassword.text.isEmpty) {
      return;
    }
    setState(_forgetGatewayContext);
  }

  void _onGatewayUserChanged(String _) {
    if (!_gatewayRequired && !_gatewayAuthed && _totpPending == null) return;
    setState(() {
      _resetGatewayAuthState();
      // 站点账号变了，旧账号的密码不能继续用于新身份。
      _gatewayPassword.clear();
    });
  }

  void _onGatewayPasswordChanged(String _) {
    if (!_gatewayRequired && !_gatewayAuthed && _totpPending == null) return;
    setState(_resetGatewayAuthState);
  }

  @override
  void dispose() {
    _server.dispose();
    _handle.dispose();
    _password.dispose();
    _gatewayUser.dispose();
    _gatewayPassword.dispose();
    _gatewayCode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final gatewayPending = _gatewayRequired && !_gatewayAuthed;
    if (gatewayPending) {
      if (_gatewayUser.text.trim().isEmpty) {
        setState(() => _error = '填站点账号');
        return;
      }
      if (_gatewayPassword.text.isEmpty) {
        setState(() => _error = '填站点密码');
        return;
      }
      if (_totpPending != null && _gatewayCode.text.trim().isEmpty) {
        setState(() => _error = '填两步验证码');
        return;
      }
    }
    // 本轮请求使用同一组输入；站点认证成功后的重试只走 ST 登录，
    // 不能把站点凭据或两步验证码再次提交给首页网关。
    final baseUrl = _server.text;
    final handle = _handle.text.trim();
    final password = _password.text;
    final gatewayUser = _gatewayUser.text.trim();
    final gatewayPassword = _gatewayPassword.text;
    final gatewayCode = _gatewayCode.text.trim();
    final pending = _totpPending;
    setState(() {
      _busy = true;
      _error = null;
    });
    final notifier = ref.read(sessionProvider.notifier);
    try {
      if (gatewayPending) {
        await notifier.loginGateway(
          baseUrl: baseUrl,
          user: gatewayUser,
          password: gatewayPassword,
          code: pending == null ? null : gatewayCode,
          pending: pending,
        );
        if (!mounted) return;
        // 站点这步已过：清掉一次性 pending，之后重试只重走 ST 登录，
        // 不会拿已消费的 pending/旧验证码再打一次 2FA 接口。
        _totpPending = null;
        _gatewayCode.clear();
        setState(() => _gatewayAuthed = true);
      }
      await notifier.login(
        baseUrl: baseUrl,
        handle: handle,
        password: password,
      );
    } on StException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.code == 'GATEWAY_REQUIRED') {
          // 已通过的站点会话被服务器拒绝：下一次确需重新过站点登录。
          _gatewayAuthed = false;
        }
        if (e.code == 'GATEWAY_REQUIRED' ||
            e.code == 'GATEWAY_INVALID_CREDENTIALS' ||
            e.code == 'GATEWAY_FORBIDDEN') {
          _gatewayRequired = true;
          if (_gatewayUser.text.isEmpty) {
            _gatewayUser.text = handle;
          }
        }
        if (e.code == 'GATEWAY_TOTP_REQUIRED') {
          _gatewayRequired = true;
          _totpPending = e.detail;
        }
        _error = e.userMessage;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = '登录失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'st-go',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '连接你的 SillyTavern 电脑端',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.outline),
                    ),
                    const SizedBox(height: 32),
                    TextFormField(
                      key: const ValueKey('login-server'),
                      controller: _server,
                      enabled: !_busy,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      onChanged: _onServerChanged,
                      decoration: const InputDecoration(
                        labelText: '服务器地址',
                        hintText: 'https://<your-host>:8443',
                        prefixIcon: Icon(Icons.dns_outlined),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '填服务器地址' : null,
                    ),
                    if (_recentServers.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        '最近使用',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final server in _recentServers)
                            ActionChip(
                              key: ValueKey('recent-server-$server'),
                              avatar: const Icon(Icons.history, size: 16),
                              label: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 160,
                                ),
                                child: Text(
                                  server,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              onPressed: _busy
                                  ? null
                                  : () => _pickServer(server),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _handle,
                      enabled: !_busy,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: '账号（SillyTavern）',
                        prefixIcon: Icon(Icons.person_outline),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? '填账号' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      enabled: !_busy,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: '密码（SillyTavern）',
                        prefixIcon: Icon(Icons.lock_outline),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => (v == null || v.isEmpty) ? '填密码' : null,
                      onFieldSubmitted: (_) => _busy ? null : _submit(),
                    ),
                    if (_gatewayRequired) ...[
                      const SizedBox(height: 20),
                      Text(
                        '站点统一登录（home-auth）',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _gatewayAuthed
                            ? '站点登录已完成；修正 SillyTavern 账号密码后可直接重试，无需重新验证站点。'
                            : '这个地址前面还有一层站点登录，先填它的账号密码，再登 SillyTavern。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        controller: _gatewayUser,
                        enabled: !_busy,
                        autocorrect: false,
                        onChanged: _onGatewayUserChanged,
                        decoration: const InputDecoration(
                          labelText: '站点账号',
                          prefixIcon: Icon(Icons.badge_outlined),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _gatewayPassword,
                        enabled: !_busy,
                        obscureText: true,
                        onChanged: _onGatewayPasswordChanged,
                        decoration: const InputDecoration(
                          labelText: '站点密码',
                          prefixIcon: Icon(Icons.key_outlined),
                          border: OutlineInputBorder(),
                        ),
                        onFieldSubmitted: (_) => _busy ? null : _submit(),
                      ),
                      if (_totpPending != null) ...[
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _gatewayCode,
                          enabled: !_busy,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '两步验证码（6 位）',
                            prefixIcon: Icon(Icons.timer_outlined),
                            border: OutlineInputBorder(),
                          ),
                          onFieldSubmitted: (_) => _busy ? null : _submit(),
                        ),
                      ],
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(
                                _gatewayRequired
                                    ? (_gatewayAuthed
                                          ? '登录 SillyTavern'
                                          : '登录站点并继续')
                                    : '登录',
                              ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '密码只用于换取登录会话，不会保存在手机上；会话凭据存在系统安全存储里。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
