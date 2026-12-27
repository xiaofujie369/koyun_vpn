import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../api/xboard_api.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../services/session.dart';
import '../../services/storage.dart';
import '../theme.dart';
import '../util.dart';
import '../widgets/window_caption.dart';
import 'import_page.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.message, this.keepConnection = false});

  /// 从本地模式进入：保留当前节点和连接，登录成功后才换成账号的节点
  final bool keepConnection;

  /// 进入登录页时要提示的信息（如"登录已过期"）
  final String? message;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _invite = TextEditingController();
  final _codeFocus = FocusNode();
  bool _loading = false;
  bool _sending = false;
  bool _sent = false;
  bool _showInvite = false;
  int _countdown = 0;
  int _failCount = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final s = context.read<Session>();
    _email.text = s.storage.lastEmail ?? '';
    if (widget.message != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => toast(context, widget.message!));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _code.dispose();
    _invite.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _emailOk => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_email.text.trim());

  Future<void> _sendCode() async {
    final t = context.t;
    if (!_emailOk) return toast(context, t.invalidEmail);
    setState(() => _sending = true);
    try {
      await context.read<Session>().api.sendEmailCode(_email.text.trim());
      if (!mounted) return;
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (tm) {
        if (!mounted) return tm.cancel();
        setState(() => _countdown--);
        if (_countdown <= 0) tm.cancel();
      });
      setState(() {
        _sent = true;
        _countdown = 60;
      });
      _codeFocus.requestFocus();
    } on ApiError catch (e) {
      if (mounted) await _onError(e, t);
    } catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _login() async {
    final t = context.t;
    if (_loading) return;
    if (!_emailOk) return toast(context, t.invalidEmail);
    if (!RegExp(r'^\d{6}$').hasMatch(_code.text.trim())) return toast(context, t.codeInvalid);
    setState(() => _loading = true);
    try {
      final s = context.read<Session>();
      final isNew = await s.login(_email.text, _code.text, inviteCode: _invite.text);
      if (!mounted) return;
      if (isNew) toast(context, t.registerDone);
      if (!widget.keepConnection) return;
      if (s.mode == AccountMode.xboard) {
        Navigator.of(context).popUntil((r) => r.isFirst);
      } else {
        toast(context, t.subUnavailable);
      }
    } on ApiError catch (e) {
      if (!mounted) return;
      if (!e.isNetwork) _code.clear();
      await _onError(e, t);
    } catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _onError(ApiError e, AppLocalizations t) async {
    _failCount++;
    if (widget.keepConnection) {
      toast(context, e.isNetwork ? t.loginNoRoute : e.message);
    } else if (e.isNetwork) {
      await _offerImport(t.networkErrorTitle, '${t.networkErrorBody}\n\n(${e.message})');
    } else if (_failCount >= 3) {
      await _offerImport(t.loginFailed, '${e.message}\n\n${t.loginFailedImportHint}');
    } else {
      toast(context, e.message);
    }
  }

  /// 登录失败时引导切换到本地导入订阅模式
  Future<void> _offerImport(String title, String body) async {
    final t = context.t;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t.retry)),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => Navigator.pop(c, true),
            child: Text(t.switchToImport),
          ),
        ],
      ),
    );
    if (go == true && mounted) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ImportPage()));
    }
  }

  Widget _prefix(IconData i) =>
      Padding(padding: const EdgeInsets.only(left: 16, right: 8), child: Icon(i));

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return DecoratedBox(
      decoration: BoxDecoration(gradient: KColors.bgGradient),
      child: Scaffold(
      backgroundColor: Colors.transparent,
      // Windows 没有系统标题栏：登录页也要有一条能拖动窗口的顶栏
      appBar: widget.keepConnection || useWindowsChrome
          ? AppBar(
              backgroundColor: Colors.transparent,
              automaticallyImplyLeading: widget.keepConnection, flexibleSpace: windowDragArea)
          : null,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: KPage(
              maxWidth: 460,
              child: AutofillGroup(
                child: Column(
                  children: [
                    const KLogo(size: 72),
                    const SizedBox(height: 14),
                    Text(t.welcomeBack,
                        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 10),
                    Text(t.loginSubtitle,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: KColors.sub, fontSize: 14)),
                    const SizedBox(height: 26),
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email, AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => _countdown > 0 ? _codeFocus.requestFocus() : _sendCode(),
                      decoration: InputDecoration(
                        hintText: t.emailHint,
                        prefixIcon: _prefix(Icons.mail_outline_rounded),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _code,
                      focusNode: _codeFocus,
                      keyboardType: TextInputType.number,
                      autofillHints: const [AutofillHints.oneTimeCode],
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      onChanged: (v) => v.length == 6 ? _login() : null, // 填满 6 位自动登录
                      onSubmitted: (_) => _login(),
                      decoration: InputDecoration(
                        hintText: t.emailCodeHint,
                        prefixIcon: _prefix(Icons.verified_user_outlined),
                        suffixIcon: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: TextButton(
                            onPressed: _countdown > 0 || _sending ? null : _sendCode,
                            child: Text(
                                _sending ? '…' : (_countdown > 0 ? '${_countdown}s' : (_sent ? t.resendCode : t.sendCode)),
                                style: TextStyle(
                                    color: _countdown > 0 ? KColors.faint : KColors.lavender,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ),
                    ),
                    if (_sent) ...[
                      const SizedBox(height: 10),
                      Text(t.codeSentTip,
                          textAlign: TextAlign.center, style: TextStyle(color: KColors.sub, fontSize: 12.5, height: 1.5)),
                    ],
                    if (_showInvite) ...[
                      const SizedBox(height: 14),
                      TextField(
                        controller: _invite,
                        decoration: InputDecoration(
                          hintText: t.inviteCodeOptional,
                          prefixIcon: _prefix(Icons.card_giftcard_rounded),
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _loading ? null : _login,
                      child: _loading
                          ? SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2.4, color: KColors.onInk))
                          : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Text(t.loginButton),
                              const SizedBox(width: 8),
                              const Icon(Icons.arrow_forward_rounded, size: 20),
                            ]),
                    ),
                    const SizedBox(height: 14),
                    if (!_showInvite)
                      TextButton(
                        onPressed: () => setState(() => _showInvite = true),
                        child: Text(t.haveInvite, style: TextStyle(color: KColors.sub)),
                      ),
                    Text(t.loginCodeOnly, textAlign: TextAlign.center, style: TextStyle(color: KColors.faint, fontSize: 12)),
                    if (!widget.keepConnection) ...[
                      const SizedBox(height: 14),
                      TextButton.icon(
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => const ImportPage())),
                        icon: const Icon(Icons.upload_file_rounded, size: 18),
                        label: Text(t.importSubscription),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ));
  }
}
