import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/core_backend.dart';
import '../../core/core_service.dart';
import '../../core/mobile_backend.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../services/ip_info.dart';
import '../../services/session.dart';
import '../../services/storage.dart';
import '../theme.dart';
import '../util.dart';
import '../widgets/power_button.dart';
import 'home_shell.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && context.read<CoreService>().running) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    final core = context.read<CoreService>();
    final s = context.read<Session>();
    final t = context.t;
    if (!core.running && s.nodes.isEmpty) {
      toast(context, s.subscriptionUnavailable ? t.subUnavailable : t.noNodes);
      return;
    }
    await core.toggle();
    if (!mounted) return;
    if (core.needAdmin) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(t.needAdminTitle),
          content: Text(t.needAdminBody),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t.cancel)),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: () => Navigator.pop(c, true),
              child: Text(t.relaunchAsAdmin),
            ),
          ],
        ),
      );
      if (ok == true) {
        await core.relaunchElevated();
      } else {
        await core.setTunMode(false);
      }
    } else if (core.lastError != null && !core.running) {
      _showError(core);
    } else if (core.running) {
      await _maybeAskBackground(core);
    }
  }

  /// 安卓：国产系统切到后台不久就会杀掉 VPN。连接成功后请用户允许后台运行；
  /// 只提示一次，被系统杀过之后再提示一次
  Future<void> _maybeAskBackground(CoreService core) async {
    final b = core.backend;
    if (!Platform.isAndroid || b is! MobileBackend) return;
    final storage = core.storage;
    if (storage.bgHintShown && !core.killedBySystem) return;
    final exempt = await b.batteryExempt();
    final brand = await b.brand();
    const strict = ['xiaomi', 'redmi', 'huawei', 'honor', 'oppo', 'oneplus', 'realme', 'vivo', 'iqoo', 'meizu'];
    final strictRom = strict.any(brand.contains);
    if (exempt && !(strictRom && core.killedBySystem)) return;
    core.killedBySystem = false;
    await storage.setBgHintShown(true);
    if (!mounted) return;
    final t = context.t;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t.bgTitle),
        content: Text(exempt ? t.bgBodyRom : (strictRom ? '${t.bgBody}\n\n${t.bgBodyRom}' : t.bgBody),
            style: const TextStyle(fontSize: 14, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t.later)),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => Navigator.pop(c, true),
            child: Text(t.bgAllow),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!exempt) {
      await b.requestBatteryExempt();
    } else {
      await b.openAppSettings();
    }
  }

  /// 一键换到能用的节点（同地区优先）
  Future<void> _rescue(CoreService core) async {
    final t = context.t;
    final n = await core.rescue();
    if (!mounted) return;
    toast(context, n == null ? t.rescueNone : t.rescueDone(n.plainName));
  }

  void _showError(CoreService core) {
    final t = context.t;
    final friendly = switch (core.errorKind) {
      'nodeUnreachable' => t.errNodeUnreachable,
      'tunAdapter' => t.errTunAdapter,
      'macNotAdmin' => t.errMacNotAdmin,
      _ => null,
    };
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t.connectFailed),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (friendly != null) ...[
              Text(friendly, style: const TextStyle(fontSize: 14, height: 1.5)),
              const SizedBox(height: 12),
              Text(t.errorDetails, style: TextStyle(fontSize: 12, color: KColors.sub)),
              const SizedBox(height: 4),
            ],
            SelectableText(core.lastError ?? '',
                style: TextStyle(fontSize: friendly != null ? 12 : 13, color: friendly != null ? KColors.sub : null)),
          ]),
        ),
        actions: [
          if (core.errorKind == 'nodeUnreachable')
            TextButton(
              onPressed: () {
                Navigator.pop(c);
                context.findAncestorStateOfType<HomeShellState>()?.goTo('nodes');
              },
              child: Text(t.changeNode),
            ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () {
              Navigator.pop(c);
              if (core.errorKind == 'nodeUnreachable') _rescue(core);
            },
            child: Text(core.errorKind == 'nodeUnreachable' ? t.rescueNode : t.ok),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final core = context.watch<CoreService>();
    final s = context.watch<Session>();
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final statusText = switch (core.status) {
      CoreStatus.running => core.nodeUnreachable ? t.nodeDown : t.connected,
      CoreStatus.starting => t.connecting,
      CoreStatus.stopping => t.disconnecting,
      CoreStatus.stopped => core.errorKind == 'nodeUnreachable' ? t.connectFailed : t.notConnected,
    };
    final node = core.currentNode;
    final desktop = !(Platform.isAndroid || Platform.isIOS);
    // 电脑版标准窗口（1024x576）首屏要能看到 TUN 和分流模式，间距收紧一些
    final tight = wide && desktop;

    return RefreshIndicator(
      color: KColors.lavender,
      onRefresh: () => s.refresh(),
      child: ListView(
        padding: EdgeInsets.only(top: tight ? 14 : (wide ? 32 : 16), bottom: 28),
        children: [
          KPage(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (s.notices.isNotEmpty) _NoticeBar(notices: s.notices),
              if (s.subscriptionUnavailable) ...[
                const SizedBox(height: 12),
                _WarnCard(
                  text: t.subUnavailable,
                  action: Platform.isIOS ? null : t.renewNow,
                  onAction: () => context.findAncestorStateOfType<HomeShellState>()?.goTo('store'),
                ),
              ],
              if (core.running && core.nodeUnreachable) ...[
                const SizedBox(height: 12),
                _WarnCard(
                  text: t.warnNodeUnreachable,
                  action: core.rescuing ? t.connecting : t.rescueNode,
                  onAction: () => _rescue(core),
                ),
              ],
              SizedBox(height: tight ? 16 : (wide ? 28 : 20)),
              Center(child: PowerButton(status: core.status, onTap: _toggle, size: tight ? 124 : (wide ? 150 : 140), warn: core.nodeUnreachable)),
              SizedBox(height: tight ? 10 : 14),
              Center(
                child: Text(statusText,
                    style: TextStyle(
                        fontSize: tight ? 24 : 26,
                        fontWeight: FontWeight.w700,
                        color: core.running && core.nodeUnreachable ? KColors.warn : null)),
              ),
              SizedBox(height: tight ? 2 : 6),
              Center(
                child: Text(
                  core.running && core.connectedAt != null
                      ? fmtDuration(DateTime.now().difference(core.connectedAt!))
                      : t.tapToConnect,
                  style: TextStyle(color: KColors.sub, letterSpacing: 1.5, fontSize: 13),
                ),
              ),
              SizedBox(height: tight ? 12 : 22),
              _SpeedRow(core: core, tight: tight),
              SizedBox(height: tight ? 14 : 22),
              _NodeCard(
                node: node == null
                    ? (core.selected == 'auto' ? t.autoSelect : core.selected)
                    : node.plainName,
                code: node?.countryCode,
                tight: tight,
                sub: core.selected == 'auto' ? t.autoSelectDesc : node?.protocolLabel ?? '',
                onTap: () => context.findAncestorStateOfType<HomeShellState>()?.goTo('nodes'),
              ),
              SizedBox(height: tight ? 12 : 16),
              // 修复：以前这里用 Flex + stretch 放在滚动列表里，宽窗口时报错导致整页空白
              if (wide && desktop)
                IntrinsicHeight(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Expanded(child: _TunCard(core: core, tight: true)),
                    const SizedBox(width: 12),
                    Expanded(child: _ModeCard(core: core, tight: true)),
                  ]),
                )
              else ...[
                if (desktop) ...[_TunCard(core: core), const SizedBox(height: 16)],
                _ModeCard(core: core),
              ],
              const SizedBox(height: 22),
              const _NetworkPanel(),
              const SizedBox(height: 22),
              _Footer(session: s),
            ]),
          ),
        ],
      ),
    );
  }
}

/// 面板公告带“滚动”标签的做成滚动字幕：多条公告的标题首尾相接一直循环滚动，点开看正文；
/// 一条都没有就和以前一样显示第一条公告的标题
bool _isMarquee(Map<String, dynamic> n) => n['tags'] is List && (n['tags'] as List).contains('滚动');

String _plain(Map<String, dynamic> n) => stripHtml((n['content'] ?? '').toString());

class _NoticeBar extends StatelessWidget {
  const _NoticeBar({required this.notices});
  final List<Map<String, dynamic>> notices;
  @override
  Widget build(BuildContext context) {
    final rolling = notices.where(_isMarquee).toList();
    final marquee = rolling.isNotEmpty;
    final title = marquee
        ? rolling
            .map((n) => (n['title'] ?? '').toString().trim())
            .where((l) => l.isNotEmpty)
            .join('　　◆　　')
        : (notices.first['title'] ?? '').toString();
    // 点开：一条就是它本身；多条合在一个弹窗里，每条前面带标题
    final detail = !marquee
        ? notices.first
        : rolling.length == 1
            ? rolling.first
            : {
                'title': rolling.first['title'],
                'content': rolling.map((n) => '【${n['title'] ?? ''}】\n${_plain(n)}').join('\n\n'),
              };
    const style = TextStyle(fontWeight: FontWeight.w500);
    return KCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onTap: () => showNotice(context, detail),
      child: Row(children: [
        Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(gradient: KColors.gradient, borderRadius: BorderRadius.circular(10)),
          child: const Icon(Icons.campaign_rounded, color: Colors.white, size: 18),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: marquee
              ? _Marquee(text: title, style: style)
              : Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
        Icon(Icons.chevron_right_rounded, color: KColors.faint),
      ]),
    );
  }
}

/// 单行滚动字幕：放得下就静止显示，放不下从右往左循环滚动（约 40 像素/秒）
class _Marquee extends StatefulWidget {
  const _Marquee({required this.text, required this.style});
  final String text;
  final TextStyle style;
  @override
  State<_Marquee> createState() => _MarqueeState();
}

class _MarqueeState extends State<_Marquee> with SingleTickerProviderStateMixin {
  static const _gap = 64.0;
  late final _ctrl = AnimationController(vsync: this);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    return LayoutBuilder(builder: (context, box) {
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final textW = tp.width;
      final textH = tp.height;
      tp.dispose();
      if (textW <= box.maxWidth) {
        if (_ctrl.isAnimating) _ctrl.stop();
        return Text(widget.text, maxLines: 1, style: widget.style);
      }
      final cycle = textW + _gap;
      final d = Duration(milliseconds: (cycle / 40 * 1000).round());
      if (_ctrl.duration != d || !_ctrl.isAnimating) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _ctrl.duration = d;
          _ctrl.repeat();
        });
      }
      final line = Text(widget.text, maxLines: 1, softWrap: false, style: widget.style);
      return ClipRect(
        child: SizedBox(
          height: textH,
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (_, child) => Transform.translate(offset: Offset(-_ctrl.value * cycle, 0), child: child),
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              maxWidth: double.infinity,
              child: Row(mainAxisSize: MainAxisSize.min, children: [line, const SizedBox(width: _gap), line]),
            ),
          ),
        ),
      );
    });
  }
}

class _WarnCard extends StatelessWidget {
  const _WarnCard({required this.text, this.action, this.onAction});
  final String text;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: KColors.warnSoft,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: KColors.warn.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(Icons.warning_amber_rounded, color: KColors.warn),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
          if (action != null)
            TextButton(
              onPressed: onAction,
              child: Text(action!, style: TextStyle(color: KColors.warn, fontWeight: FontWeight.w700)),
            ),
        ]),
      );
}

class _SpeedRow extends StatelessWidget {
  const _SpeedRow({required this.core, this.tight = false});
  final CoreService core;
  final bool tight; // 一行显示：↓ 下载 3.3 MB/s 共 1.2 GB
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    Widget item(IconData i, String label, String v, String total) => Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(i, color: KColors.sub, size: 22),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(color: KColors.sub, fontSize: 12)),
              Text(v, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              Text(total, style: TextStyle(color: KColors.faint, fontSize: 11)),
            ]),
          ]),
        );
    if (tight) {
      Widget line(IconData i, String label, String v, String total) => Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(i, color: KColors.sub, size: 18),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(color: KColors.sub, fontSize: 12)),
              const SizedBox(width: 8),
              Text(v, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(total,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: KColors.faint, fontSize: 12))),
            ]),
          );
      return Row(children: [
        line(Icons.south_rounded, t.download, fmtSpeed(core.downSpeed), fmtBytes(core.downTotal)),
        line(Icons.north_rounded, t.upload, fmtSpeed(core.upSpeed), fmtBytes(core.upTotal)),
      ]);
    }
    return Row(children: [
      item(Icons.south_rounded, t.download, fmtSpeed(core.downSpeed), fmtBytes(core.downTotal)),
      item(Icons.north_rounded, t.upload, fmtSpeed(core.upSpeed), fmtBytes(core.upTotal)),
    ]);
  }
}

class _NodeCard extends StatelessWidget {
  const _NodeCard({required this.node, required this.sub, required this.onTap, this.code, this.tight = false});
  final String node, sub;
  final String? code; // 地区代码：显示国旗图片
  final VoidCallback onTap;
  final bool tight;
  @override
  Widget build(BuildContext context) => KCard(
        padding: tight ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10) : const EdgeInsets.all(16),
        onTap: onTap,
        child: Row(children: [
          code != null
              ? Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: KColors.field, borderRadius: BorderRadius.circular(8.4)),
                  child: CountryFlag(code, width: 20),
                )
              : const IconBox(Icons.public_rounded),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.t.currentNode, style: TextStyle(color: KColors.sub, fontSize: 12)),
              SizedBox(height: tight ? 1 : 4),
              Text(node, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              if (sub.isNotEmpty)
                Text(sub, style: TextStyle(color: KColors.faint, fontSize: 12)),
            ]),
          ),
          Text(context.t.switchNode, style: TextStyle(color: KColors.faint)),
          Icon(Icons.chevron_right_rounded, color: KColors.faint),
        ]),
      );
}

class _TunCard extends StatelessWidget {
  const _TunCard({required this.core, this.tight = false});
  final CoreService core;
  final bool tight;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return KCard(
      padding: tight ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10) : const EdgeInsets.all(16),
      child: Row(children: [
        const IconBox(Icons.desktop_windows_outlined),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t.tunMode, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 2),
            Text(t.tunModeDesc, style: TextStyle(color: KColors.sub, fontSize: 12)),
          ]),
        ),
        Switch(
          value: core.storage.tunMode,
          onChanged: core.busy ? null : (v) => core.setTunMode(v),
        ),
      ]),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({required this.core, this.tight = false});
  final CoreService core;
  final bool tight; // 只留三个按钮，说明放到鼠标悬停提示里
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final mode = core.storage.routeMode;
    if (tight) {
      return Tooltip(
        message: '${t.routeMode}：${t.routeModeDesc}',
        child: KCard(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Center(child: _segments(t, mode)),
        ),
      );
    }
    return KCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBox(Icons.alt_route_rounded),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.routeMode, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              Text(t.routeModeDesc, style: TextStyle(color: KColors.sub, fontSize: 12)),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        _segments(t, mode),
      ]),
    );
  }

  Widget _segments(AppLocalizations t, RouteMode mode) => Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: KColors.field, borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            for (final m in RouteMode.values)
              Expanded(
                child: GestureDetector(
                  onTap: () => core.setRouteMode(m),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: mode == m ? KColors.surface : Colors.transparent,
                      borderRadius: BorderRadius.circular(11),
                      boxShadow: mode == m
                          ? [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 6)]
                          : null,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      switch (m) {
                        RouteMode.rule => t.modeRule,
                        RouteMode.global => t.modeGlobal,
                        RouteMode.direct => t.modeDirect,
                      },
                      style: TextStyle(
                        fontWeight: mode == m ? FontWeight.w700 : FontWeight.w500,
                        color: mode == m ? KColors.ink : KColors.sub,
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        );
}

class _Footer extends StatelessWidget {
  const _Footer({required this.session});
  final Session session;
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final exp = session.expireAt;
    final days = exp == 0
        ? null
        : (DateTime.fromMillisecondsSinceEpoch(exp * 1000).difference(DateTime.now()).inHours / 24).ceil();
    final remain = session.totalBytes - session.usedBytes;
    final style = TextStyle(color: KColors.sub, fontSize: 13);
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 22,
      runSpacing: 8,
      children: [
        if (session.mode == AccountMode.xboard || exp > 0)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.schedule_rounded, size: 16, color: KColors.sub),
            const SizedBox(width: 6),
            Text(days == null ? t.longTerm : t.daysLeft(days < 0 ? 0 : days), style: style),
          ]),
        if (session.totalBytes > 0)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.bolt_rounded, size: 16, color: KColors.sub),
            const SizedBox(width: 6),
            Text(t.trafficLeft(fmtBytes(remain)), style: style),
          ]),
      ],
    );
  }
}
/// 网络信息：本机 IP 和代理出口 IP 并排（窄屏上下排列）
class _NetworkPanel extends StatelessWidget {
  const _NetworkPanel();
  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final ip = context.watch<IpService>();
    final core = context.watch<CoreService>();
    final local = _IpCard(
      icon: Icons.computer_rounded,
      title: t.localNetwork,
      info: ip.local,
      loading: ip.loadingLocal,
      failed: ip.localFailed,
      onRefresh: ip.refreshLocal,
    );
    final proxy = _IpCard(
      icon: Icons.shield_outlined,
      title: t.proxyExit,
      info: ip.proxy,
      loading: ip.loadingProxy,
      failed: ip.proxyFailed,
      placeholder: core.running ? null : t.showAfterConnect,
      highlight: core.running && ip.proxy != null,
      onRefresh: ip.refreshProxy,
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 8),
        child: Row(children: [
          Text(t.networkInfo,
              style: TextStyle(fontSize: KSize.small, color: KColors.faint, fontWeight: FontWeight.w500)),
          const Spacer(),
          Tooltip(
            message: t.showIp,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: ip.toggleShowFull,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(ip.showFull ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    size: 15, color: KColors.faint),
              ),
            ),
          ),
        ]),
      ),
      LayoutBuilder(
        builder: (context, c) => c.maxWidth >= 500
            ? IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: local),
                  const SizedBox(width: 12),
                  Expanded(child: proxy),
                ]),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [local, const SizedBox(height: 10), proxy]),
      ),
    ]);
  }
}

class _IpCard extends StatelessWidget {
  const _IpCard({
    required this.icon,
    required this.title,
    required this.info,
    required this.loading,
    required this.failed,
    required this.onRefresh,
    this.placeholder,
    this.highlight = false,
  });
  final IconData icon;
  final String title;
  final IpInfo? info;
  final bool loading, failed, highlight;
  final String? placeholder;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final ip = context.read<IpService>();
    final locale = Localizations.localeOf(context);
    final i = info;

    Widget body;
    if (placeholder != null) {
      body = Text(placeholder!, style: TextStyle(fontSize: KSize.small + 0.5, color: KColors.faint));
    } else if (loading && i == null) {
      body = Align(alignment: Alignment.centerLeft, child: BtnSpinner(color: KColors.faint));
    } else if (i == null) {
      body = InkWell(
        onTap: onRefresh,
        child: Text(failed ? t.ipFetchFailed : '—',
            style: TextStyle(fontSize: KSize.small + 0.5, color: KColors.faint)),
      );
    } else {
      final place = [
        countryName(i, locale.languageCode, hant: locale.scriptCode == 'Hant'),
        if (i.city.isNotEmpty) i.city,
      ].join(' · ');
      final score = i.fraudScore;
      final (riskText, riskColor, riskBg) = score == null
          ? ('', KColors.sub, KColors.field)
          : score <= 30
              ? (t.riskLow, KColors.ok, KColors.okSoft)
              : score <= 70
                  ? (t.riskMid, KColors.warn, KColors.warnSoft)
                  : (t.riskHigh, KColors.danger, KColors.dangerSoft);
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (i.countryCode.isNotEmpty) ...[CountryFlag(i.countryCode, width: 20), const SizedBox(width: 8)],
          Flexible(
            child: SelectableText(ip.showFull ? i.ip : i.masked,
                maxLines: 1,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ]),
        const SizedBox(height: 3),
        Text(place,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: KSize.small + 0.5, color: KColors.sub)),
        const SizedBox(height: 9),
        Wrap(spacing: 5, runSpacing: 5, children: [
          if (i.residential != null)
            i.residential!
                ? KTag(t.residentialIp, color: KColors.ok, bg: KColors.okSoft)
                : KTag(t.datacenterIp),
          if (i.broadcast != null)
            i.broadcast!
                ? KTag(t.broadcastIp, color: KColors.warn, bg: KColors.warnSoft)
                : KTag(t.nativeIp, color: KColors.ok, bg: KColors.okSoft),
          if (score != null) KTag('${t.riskScore(score)} · $riskText', color: riskColor, bg: riskBg),
        ]),
        if (i.org.isNotEmpty || i.asn > 0) ...[
          const SizedBox(height: 7),
          Text([if (i.asn > 0) 'AS${i.asn}', if (i.org.isNotEmpty) i.org].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: KColors.faint)),
        ],
      ]);
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 11, 8, 13),
      decoration: BoxDecoration(
        color: KColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: highlight ? KColors.accent.withValues(alpha: 0.35) : KColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 14, color: highlight ? KColors.accent : KColors.faint),
          const SizedBox(width: 6),
          Expanded(
            child: Text(title,
                style: TextStyle(
                    fontSize: KSize.small,
                    color: highlight ? KColors.accent : KColors.sub,
                    fontWeight: FontWeight.w500)),
          ),
          if (placeholder == null)
            Tooltip(
              message: t.refresh,
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: loading ? null : onRefresh,
                child: SizedBox(
                  width: 24,
                  height: 22,
                  child: Center(
                    child: loading && i != null
                        ? const SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.5))
                        : Icon(Icons.refresh_rounded, size: 14, color: KColors.faint),
                  ),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 9),
        body,
      ]),
    );
  }
}
