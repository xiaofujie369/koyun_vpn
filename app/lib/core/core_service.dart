import 'dart:collection';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app_config.dart';
import '../models/node.dart';
import '../services/reporter.dart';
import '../services/bootstrap.dart';
import '../services/net_route.dart';
import '../services/session.dart';
import '../services/storage.dart';
import 'clash_api.dart';
import 'delay_probe.dart';
import 'config_builder.dart';
import 'core_backend.dart';
import 'desktop_backend.dart';
import 'mobile_backend.dart';
import 'sys_proxy.dart';

/// 连接控制：生成配置 → 启动内核 → 通过 Clash API 切节点 / 测速 / 读网速。
class CoreService extends ChangeNotifier {
  CoreService(this.storage, this.session) : _workDir = storage.dataDir.path {
    backend = CoreBackend.create(_workDir);
    backend.externalStatus.listen((s) {
      if (s == CoreStatus.stopped && status == CoreStatus.starting) {
        // 启动过程中内核退出：交给 connect() 报错，这里不能清空 _api，否则 connect() 会空值崩溃
        _diedWhileStarting = true;
      } else if (s == CoreStatus.stopped && status != CoreStatus.stopped && status != CoreStatus.stopping) {
        _onStopped();
        lastError ??= 'disconnected';
        notifyListeners();
        _recoverCore();
      } else if (s == CoreStatus.running && status != CoreStatus.running) {
        // 移动端：从系统设置 / 快捷开关启动后，App 重新打开时同步状态
        status = CoreStatus.running;
        _afterStart();
      }
    });
    session.addListener(_onSessionChanged);
  }

  final Storage storage;
  final Session session;
  late final CoreBackend backend;

  CoreStatus status = CoreStatus.stopped;
  String? lastError;

  /// 失败原因分类，界面据此显示好懂的提示：nodeUnreachable 节点连不通、tunAdapter TUN 网卡创建失败
  String? errorKind;
  bool needAdmin = false;

  /// 连接后巡检发现当前节点连不通（可能被封锁），界面提示换节点
  bool nodeUnreachable = false;
  int _healthFails = 0;
  Timer? _healthTimer;
  bool _diedWhileStarting = false;

  /// 安卓：上次连接是被系统杀掉的（不是用户断开）。界面据此提示允许后台运行
  bool killedBySystem = false;

  String selected = 'auto';
  String? autoNow; // 自动选择当前实际使用的节点
  final Map<String, int> delays = {}; // tag -> ms（-1 失败）
  bool testing = false;

  int upSpeed = 0, downSpeed = 0;
  int upTotal = 0, downTotal = 0;
  DateTime? connectedAt;
  int? mixedPort; // 电脑端本地代理端口（查询代理出口 IP 用）

  ClashApi? _api;
  StreamSubscription? _trafficSub;
  Timer? _trafficRetry;
  Timer? _pollTimer;
  String _lastNodesSig = '';
  bool get isMobile => Platform.isAndroid || Platform.isIOS;
  bool get running => status == CoreStatus.running;
  bool get busy => status == CoreStatus.starting || status == CoreStatus.stopping;

  /// 内核工作目录。iOS 上必须放在 App Group 共享目录，VPN 扩展进程才能读到规则文件
  String _workDir;
  String get _ruleDir => '$_workDir/rules';

  Future<void> init() async {
    selected = storage.selectedNode ?? 'auto';
    if (Platform.isIOS) {
      final shared = await (backend as MobileBackend).sharedDir();
      if (shared != null) _workDir = shared;
    }
    await _installRuleSets();
    await backend.cleanupStale();
    _lastNodesSig = _sig(session.nodes);
    if (isMobile && await backend.isRunning()) {
      // App 被系统杀掉但 VPN 还在运行：读回上次的 Clash API 端口
      try {
        final j = jsonDecode(await File('$_workDir/api.json').readAsString());
        _api = ClashApi(j['port'], j['secret']);
        _probe = DelayProbe.fromJson(j, log: backend.addLog);
        _loaded = _snapshot(session.nodes);
        status = CoreStatus.running;
        final since = (j['since'] as num?)?.toInt();
        connectedAt = since == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(since);
        _afterStart();
      } catch (_) {}
    }
    notifyListeners();
    final b = backend;
    final interrupted = b is MobileBackend && !running && await b.wasInterrupted();
    if (interrupted) {
      killedBySystem = true;
      Reporter.instance.event('core_recover', {'reason': 'process_died'});
    }
    if ((interrupted || (storage.autoConnect && session.loggedIn)) && session.nodes.isNotEmpty && !running) {
      unawaited(connect());
    }
  }

  /// 把内置的分流规则释放到数据目录（内核需要文件路径）
  Future<void> _installRuleSets() async {
    await Directory(_ruleDir).create(recursive: true);
    for (final name in ['geosite-cn.srs', 'geoip-cn.srs', 'geosite-geolocation-notcn.srs']) {
      final f = File('$_ruleDir/$name');
      final data = await rootBundle.load('assets/rules/$name');
      final bytes = data.buffer.asUint8List();
      if (!await f.exists() || await f.length() != bytes.length) {
        await f.writeAsBytes(bytes, flush: true);
      }
    }
  }

  String _sig(List<ProxyNode> nodes) =>
      nodes.map((n) => jsonEncode(n.outbound)).join('|').hashCode.toString();

  /// 运行中内核加载的节点（tag -> 节点配置）
  Map<String, String> _loaded = const {};

  /// 订阅已更新、但还没有加载进内核。下次切换节点或重新连接时生效
  bool _pendingApply = false;

  static Map<String, String> _snapshot(List<ProxyNode> nodes) =>
      {for (final n in nodes) n.tag: jsonEncode(n.outbound)};

  /// 这个节点的配置和内核里的不一样（新增或被修改）
  bool _isStale(ProxyNode n) => _loaded[n.tag] != jsonEncode(n.outbound);

  /// 正在使用的节点已被删除或修改，继续用会连不上
  bool get _currentNodeChanged {
    final tag = selected == 'auto' ? autoNow : selected;
    if (tag == null || !_loaded.containsKey(tag)) return false;
    return session.nodes.every((n) => n.tag != tag || _isStale(n));
  }

  /// 订阅刷新后节点有变化时的"热更新"。
  /// sing-box 不能在运行中替换节点，重启内核会断开所有连接，所以：
  /// 正在用的节点没变就不重启，新节点列表等下次切换节点（反正会断开连接）或重新连接时再加载。
  void _onSessionChanged() {
    final sig = _sig(session.nodes);
    if (sig == _lastNodesSig) return;
    _lastNodesSig = sig;
    final fresh = _snapshot(session.nodes);
    final old = running ? _loaded : const <String, String>{};
    if (old.isEmpty) {
      delays.clear();
    } else {
      delays.removeWhere((tag, _) => fresh[tag] != old[tag]);
    }
    _cancelTests();
    if (running && session.nodes.isNotEmpty) {
      if (_currentNodeChanged) {
        unawaited(connect());
      } else {
        _pendingApply = true;
      }
    } else if (running && session.nodes.isEmpty) {
      unawaited(disconnect());
    }
    if (!session.loggedIn && running) unawaited(disconnect());
    notifyListeners();
  }

  Timer? _recoverTimer;
  final List<DateTime> _coreExits = [];

  /// 手机端用户可以从通知栏或系统设置关闭 VPN，其它 VPN 也会抢占，这些都不能重连，否则关不掉。
  /// 只有内核出错退出时才带错误信息；没有授权时重连也没用，还会反复弹授权窗口
  bool get _abnormalMobileStop {
    final b = backend;
    if (b is! MobileBackend || b.lastError == null) return false;
    final e = b.lastError!.toLowerCase();
    return !e.contains('permission') && !e.contains('revoked');
  }

  /// 内核意外退出时自动重连。5 分钟内最多 3 次，避免配置有问题时反复重启
  void _recoverCore() {
    if (session.nodes.isEmpty) return;
    if (isMobile && !_abnormalMobileStop) return;
    final now = DateTime.now();
    _coreExits
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 5))
      ..add(now);
    if (_coreExits.length > 3) return;
    _recoverTimer?.cancel();
    _recoverTimer = Timer(const Duration(seconds: 2), () async {
      if (status != CoreStatus.stopped) return;
      Reporter.instance.event('core_recover', {'attempt': _coreExits.length});
      await connect();
      if (status == CoreStatus.stopped) _recoverCore();
    });
  }

  static Future<int> _freePort(int from) async {
    for (var p = from; p < from + 200; p++) {
      try {
        final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, p);
        await s.close();
        return p;
      } catch (_) {}
    }
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }

  static String _randomHex(int n) {
    final r = Random.secure();
    return List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  /// 当前节点连不通时，一键换到能用的节点（优先同地区、倍率不更高的）。
  /// 不会自动触发：很多客户的账号绑定了固定出口 IP，擅自换地区可能导致封号。
  /// 返回换到的节点；没有可用节点时返回 null
  Future<ProxyNode?> rescue() async {
    if (rescuing || busy) return null;
    rescuing = true;
    notifyListeners();
    final from = currentNode?.tag ?? selected;
    try {
      final api = _api;
      if (running && api != null) {
        final next = _pickRescue(await _raceNodes(api, _rescueTags(from), grace: _rescueGrace), from);
        if (next == null) return null;
        await selectNode(next);
      } else {
        await connect(rescueFrom: from);
        if (!running || selected == from) return null;
      }
      Reporter.instance.event('node_rescue', {'from': from, 'node': selected});
      return currentNode;
    } finally {
      rescuing = false;
      notifyListeners();
    }
  }

  bool rescuing = false;
  static const _rescueGrace = Duration(milliseconds: 1500);

  List<String> _rescueTags(String from) => [
        for (final n in session.nodes)
          if (n.tag != from && _loaded.containsKey(n.tag)) n.tag
      ];

  String? _pickRescue(Map<String, int> ok, String from) => pickRescue(session.nodes, ok, from);

  /// 从测通的节点里选：同地区且倍率不更高 > 同地区 > 倍率不更高 > 其它；同一档选延迟最低的
  static String? pickRescue(List<ProxyNode> nodes, Map<String, int> ok, String from) {
    if (ok.isEmpty) return null;
    final by = {for (final n in nodes) n.tag: n};
    double rate(ProxyNode? n) => double.tryParse((n?.multiplier ?? '1x').replaceAll('x', '')) ?? 1;
    final old = by[from];
    int tier(String tag) {
      final sameRegion = old?.countryCode != null && by[tag]?.countryCode == old!.countryCode;
      final cheap = old == null || rate(by[tag]) <= rate(old);
      return sameRegion ? (cheap ? 0 : 1) : (cheap ? 2 : 3);
    }

    final tags = ok.keys.toList()
      ..sort((a, b) {
        final t = tier(a).compareTo(tier(b));
        return t != 0 ? t : ok[a]!.compareTo(ok[b]!);
      });
    return tags.first;
  }

  /// 同时测一批节点，第一个通了之后再等 [grace]，不等其余不通的节点超时。返回 节点 -> 毫秒
  Future<Map<String, int>> _raceNodes(ClashApi api, List<String> tags,
      {Duration grace = const Duration(milliseconds: 700)}) async {
    final ok = <String, int>{};
    final done = Completer<void>();
    void finish() => done.isCompleted ? null : done.complete();
    Timer? timer;
    final queue = Queue<String>.of(tags);
    Future<void> worker() async {
      while (queue.isNotEmpty && !done.isCompleted) {
        final tag = queue.removeFirst();
        final ms = await api.delay(tag, AppConfig.delayTestUrl, timeoutMs: 5000);
        if (done.isCompleted) return;
        if (ms > 0) {
          ok[tag] = ms;
          timer ??= Timer(grace, finish);
        }
      }
    }

    unawaited(Future.wait(List.generate(16, (_) => worker())).then((_) => finish()));
    await done.future;
    timer?.cancel();
    return ok;
  }

  Future<void> connect({String? rescueFrom}) async {
    if (session.nodes.isEmpty) {
      lastError = 'no nodes';
      errorKind = null;
      notifyListeners();
      return;
    }
    _cancelTests();
    _recoverTimer?.cancel();
    final wasRunning = running;
    final t0 = DateTime.now();
    status = CoreStatus.starting;
    lastError = null;
    errorKind = null;
    needAdmin = false;
    nodeUnreachable = false;
    notifyListeners();
    try {
      // 先停旧内核再选端口，否则旧内核占着端口，每次重连本地代理端口都会变。
      // 手机端不能这样：内核支持直接重载，先停会让服务刚启动就被系统销毁
      if (wasRunning && !isMobile) await backend.stop();
      final tun = isMobile || storage.tunMode;
      String? tunName;
      for (var attempt = 0;; attempt++) {
        try {
          await _startCore(tun: tun, tunName: tunName, tunSeed: attempt);
          break;
        } on CoreStartException catch (e) {
          // Windows：上次异常退出残留了 TUN 网卡（占着名字或地址），换个网卡名和地址重试一次
          if (attempt == 0 && tun && Platform.isWindows && _isTunAdapterError(e.message)) {
            backend.addLog('[连接] TUN 网卡创建失败，换网卡名和地址重试：${e.message}');
            tunName = 'Koyun-${_randomHex(4)}';
            continue;
          }
          rethrow;
        }
      }
      final api = _api!;
      if (rescueFrom != null) {
        final next = _pickRescue(await _raceNodes(api, _rescueTags(rescueFrom), grace: _rescueGrace), rescueFrom);
        if (next != null) {
          selected = next;
          await storage.setSelectedNode(next);
        }
      }
      // 内核缓存里记着上次在连接中选过的节点（可能正是被封锁的那个），启动后会优先用它而不是配置里的默认值。
      // 必须先把 App 当前的选择同步过去再检测，否则检测的一直是缓存里的旧节点 → 选什么都“连接失败”
      try {
        await api.select('proxy', selected);
      } catch (_) {}
      // 内核起来不代表节点能用：被墙的节点也能“启动成功”。先真实访问一次测试地址
      if (!await _verifyNode(api)) {
        await backend.stop();
        await _waitMobileStopped();
        throw CoreStartException('node unreachable', kind: 'nodeUnreachable');
      }
      mixedPort = isMobile ? null : _mixedPortPending;
      NetRoute.proxy = '${ConfigBuilder.appUser}:${_probe!.password}@127.0.0.1:${_probe!.port}';
      // 启动时被屏蔽读不到配置的话，连上后再读一次
      unawaited(Bootstrap.instance.refresh());
      status = CoreStatus.running;
      if (!wasRunning) connectedAt = DateTime.now();
      await _saveApiInfo();
      Reporter.instance.event('connect_ok', {
        ..._connInfo(),
        'ms': DateTime.now().difference(t0).inMilliseconds,
      });
      _afterStart();
    } on CoreStartException catch (e) {
      needAdmin = e.needAdmin;
      lastError = e.message;
      errorKind = e.kind ?? (_isTunAdapterError(e.message) ? 'tunAdapter' : null);
      _onStopped();
      if (!e.needAdmin) {
        Reporter.instance.event('connect_fail', {..._connInfo(), 'error': e.message, if (errorKind != null) 'kind': errorKind});
      }
    } catch (e) {
      lastError = e.toString();
      _onStopped();
      Reporter.instance.event('connect_fail', {..._connInfo(), 'error': lastError});
    }
    notifyListeners();
  }

  int _mixedPortPending = 0;

  /// 安卓的 VPN 服务是异步停止的，“已停止”的通知会晚一点到。必须等它到了再结束这次连接，
  /// 否则用户马上点下一次连接时，这个迟到的通知会被当成“新内核刚启动就退出”，正常节点也显示连接失败
  /// 返回是否真的停了
  Future<bool> _waitMobileStopped() async {
    final b = backend;
    if (b is! MobileBackend) return true;
    for (var i = 0; i < 80 && b.lastStatus != 'stopped'; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    // 通知经由事件流转发，再让出一次事件循环保证监听器已经处理完
    await Future.delayed(const Duration(milliseconds: 50));
    if (b.lastStatus == 'stopped') return true;
    // 没等到通知：直接问 VPN 进程的真实状态
    return !await b.isRunning().catchError((_) => false);
  }

  /// 安卓分应用代理的包名列表。“只代理所选”时把 Koyun 自己也加上（App 登录、刷新订阅要走代理）；
  /// “所选不走代理”时不能排除自己
  List<String> _perApp(String mode) {
    if (!Platform.isAndroid || storage.perAppMode != mode) return const [];
    final list = storage.perAppList.where((p) => p != AppConfig.androidPackage).toList();
    if (list.isEmpty) return const [];
    return mode == 'only' ? [...list, AppConfig.androidPackage] : list;
  }

  /// 改了分应用代理设置：连接中就重新连接生效
  Future<void> setPerApp(String mode, List<String> list) async {
    await storage.setPerAppMode(mode);
    await storage.setPerAppList(list);
    if (running) await connect();
    notifyListeners();
  }

  static bool _isTunAdapterError(String m) =>
      m.contains('configure tun interface') || m.contains('create adapter') || m.contains('open existing adapter');

  /// 生成配置、启动内核、等 Clash API 就绪（最多 15 秒）
  Map<String, dynamic> _apiInfo = const {};

  /// 安卓：App 被系统杀掉但 VPN 还在时，下次打开靠这个文件接回正在运行的内核
  Future<void> _saveApiInfo() async {
    try {
      await File('$_workDir/api.json').writeAsString(jsonEncode(
          {..._apiInfo, if (connectedAt != null) 'since': connectedAt!.millisecondsSinceEpoch}));
    } catch (_) {}
  }

  Future<void> _startCore({required bool tun, String? tunName, int tunSeed = 0}) async {
    final clashPort = await _freePort(isMobile ? 29090 : 19090);
    final secret = _randomHex(32);
    final mixedPort = isMobile ? 0 : await _freePort(AppConfig.defaultMixedPort);
    final testPort = await _freePort(isMobile ? 29290 : 19290);
    final testSecret = _randomHex(16);
    final nodes = [...session.nodes];
    final cfg = ConfigBuilder.build(CoreOptions(
      nodes: nodes,
      selected: selected,
      ruleSetDir: _ruleDir,
      workDir: _workDir,
      clashPort: clashPort,
      clashSecret: secret,
      tun: tun,
      // Windows 固定网卡名 Koyun：后台服务只清理名字以 Koyun 开头的残留网卡
      tunName: tunName ?? (Platform.isWindows ? 'Koyun' : null),
      includePackages: _perApp('only'),
      excludePackages: _perApp('bypass'),
      fakeIp: storage.fakeIp,
      tunSeed: tunSeed,
      mixedPort: isMobile ? null : mixedPort,
      routeMode: storage.routeMode,
      ipv6: storage.ipv6,
      mobile: isMobile,
      logLevel: kDebugMode || !isMobile ? 'info' : 'warn',
      testPort: testPort,
      testSecret: testSecret,
    ));
    await _stopWatchers();
    NetRoute.proxy = null;
    _diedWhileStarting = false;
    await backend.start(jsonEncode(cfg), tun: tun, mixedPort: mixedPort);
    final api = _api = ClashApi(clashPort, secret);
    _probe = DelayProbe(
        port: testPort, password: testSecret, users: ConfigBuilder.testUsers(nodes), log: backend.addLog);
    _loaded = _snapshot(nodes);
    _pendingApply = false;
    _mixedPortPending = mixedPort;
    _apiInfo = {'port': clashPort, 'secret': secret, ..._probe!.toJson()};
    await _saveApiInfo();
    for (var i = 0; i < 60; i++) {
      if (_diedWhileStarting) throw CoreStartException(_lastCoreError());
      if (await api.ping()) return;
      final b = backend;
      if (b is MobileBackend && b.lastStatus == 'stopped' && b.lastError != null) {
        throw CoreStartException(b.lastError!);
      }
      await Future.delayed(const Duration(milliseconds: 250));
    }
    final err = _lastCoreError();
    await backend.stop();
    throw CoreStartException(err);
  }

  String _lastCoreError() => pickCoreError(backend.recentLogs, fallback: 'core not responding');

  /// 通过当前选择（单个节点或自动选择）真实访问测试地址；两个地址都不通才算失败
  ///
  /// 自动选择第一次连接（[initial]）：所有节点同时测，第一个通的出现后很快就用，不等被封节点超时
  /// （以前要等全部测完，被封节点多时要十几秒）。内核的自动选择在自己测完之前，会用已测出的最快节点。
  Future<bool> _verifyNode(ClashApi api, {bool initial = true}) async {
    final auto = selected == 'auto';
    if (auto && initial) {
      final ok = await _raceNodes(api, _loaded.keys.toList());
      if (ok.isEmpty) {
        backend.addLog('[连接检测] 自动选择：所有节点都不通');
        return false;
      }
      autoNow = ok.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
    }
    for (final host in const [AppConfig.delayProbeHost, AppConfig.delayProbeFallbackHost]) {
      final url = 'http://$host/generate_204';
      if (await api.delay('proxy', url, timeoutMs: 6000) > 0) return true;
      backend.addLog('[连接检测] ${currentNode?.tag ?? selected}：$host 不通');
      // 自动选择还停在不通的节点上：让内核重新测一遍并换掉
      if (auto) await api.groupDelay('auto', url, timeoutMs: 5000);
    }
    return auto && await api.delay('proxy', AppConfig.delayTestUrl, timeoutMs: 6000) > 0;
  }

  /// 心跳（后台“实时在线”用）：连接期间每 5 分钟报一次当前节点和网速。
  /// 后台只用它更新设备状态，不存成事件；上报队列每 5 分钟发一次，所以后台最多晚 10 分钟知道
  Timer? _heartbeatTimer;
  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (status != CoreStatus.running) return;
      Reporter.instance.event('heartbeat', {
        ..._connInfo(),
        'down': downSpeed,
        'up': upSpeed,
        if (connectedAt != null) 'since': connectedAt!.millisecondsSinceEpoch ~/ 1000,
      });
    });
  }

  /// 系统代理守卫（参考 Clash Verge）：系统代理模式下每 10 秒检查一次，
  /// 被其他软件（加速器、浏览器插件等）改掉就改回来——客户看到的就是“突然掉线”
  Timer? _guardTimer;
  DateTime? _guardReportedAt;
  void _startProxyGuard() {
    _guardTimer?.cancel();
    final port = mixedPort;
    if (isMobile || storage.tunMode || port == null || !storage.proxyGuard) return;
    var busy = false;
    _guardTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (busy || status != CoreStatus.running || mixedPort != port || !storage.proxyGuard) return;
      busy = true;
      try {
        if (!await SysProxy.isOurs(port) && status == CoreStatus.running && mixedPort == port) {
          await SysProxy.enable(port);
          backend.addLog('[代理守卫] 系统代理被其他软件改掉，已恢复');
          final now = DateTime.now();
          if (_guardReportedAt == null || now.difference(_guardReportedAt!) > const Duration(minutes: 30)) {
            _guardReportedAt = now;
            Reporter.instance.event('proxy_guard', {});
          }
        }
      } catch (_) {
      } finally {
        busy = false;
      }
    });
  }

  Future<void> setProxyGuard(bool v) async {
    await storage.setProxyGuard(v);
    v && running ? _startProxyGuard() : _guardTimer?.cancel();
    notifyListeners();
  }

  /// 连接期间每分钟检查一次；连续 2 次不通就提示“节点连不上了”。
  /// 自动选择模式下顺便让它重新选节点
  void _startHealthCheck(ClashApi api) {
    _healthTimer?.cancel();
    _healthFails = 0;
    _healthTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      if (status != CoreStatus.running || _api != api) return;
      final ok = await _verifyNode(api, initial: false);
      if (status != CoreStatus.running || _api != api) return;
      _healthFails = ok ? 0 : _healthFails + 1;
      final bad = _healthFails >= 2;
      if (bad != nodeUnreachable) {
        nodeUnreachable = bad;
        if (bad) Reporter.instance.event('node_unreachable', _connInfo());
        notifyListeners();
      }
    });
  }

  void _afterStart() {
    final api = _api;
    if (api == null) return;
    // 内核缓存里可能记着旧选择，以 App 为准再同步一次
    unawaited(api.select('proxy', selected).catchError((_) {}));
    unawaited(api.setMode(ConfigBuilder.clashMode(storage.routeMode)).catchError((_) {}));
    _watchTraffic(api);
    _startHealthCheck(api);
    _startProxyGuard();
    _startHeartbeat();
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final t = await api.totals();
        if (_api != api) return; // 等待期间已断开或重连，旧结果不能写进新连接
        upTotal = t.$1;
        downTotal = t.$2;
        final now = await api.now('auto');
        if (_api != api) return;
        if (now != null && now.isNotEmpty) autoNow = now; // 内核还没选出来时是空的
        notifyListeners();
      } catch (_) {}
    });
    notifyListeners();
  }

  /// 速度数据流断了就重新连上，否则界面会一直显示 0，看起来像掉线
  void _watchTraffic(ClashApi api) {
    _trafficRetry?.cancel();
    _trafficSub?.cancel();
    void retry() {
      _trafficRetry?.cancel();
      _trafficRetry = Timer(const Duration(seconds: 2), () {
        if (identical(_api, api)) _watchTraffic(api);
      });
    }

    _trafficSub = api.traffic().listen((t) {
      upSpeed = t.$1;
      downSpeed = t.$2;
      notifyListeners();
    }, onError: (_) => retry(), onDone: retry, cancelOnError: true);
  }

  Future<void> _stopWatchers() async {
    _trafficRetry?.cancel();
    _trafficRetry = null;
    final sub = _trafficSub;
    _trafficSub = null;
    // 停止监听时的错误（内核已经停了，长连接断开）与这次连接无关，不能让它让连接失败
    try {
      await sub?.cancel();
    } catch (_) {}
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _onStopped() {
    status = CoreStatus.stopped;
    mixedPort = null;
    NetRoute.proxy = null;
    upSpeed = downSpeed = 0;
    connectedAt = null;
    unawaited(_stopWatchers());
    _healthTimer?.cancel();
    _guardTimer?.cancel();
    _heartbeatTimer?.cancel();
    nodeUnreachable = false;
    _api?.close();
    _api = null;
    _probe = null;
  }

  /// 上报用的连接信息（节点名、协议、模式）
  Map<String, dynamic> _connInfo() {
    final n = currentNode;
    return {
      'node': selected == 'auto' ? 'auto${n == null ? '' : ':${n.tag}'}' : selected,
      'protocol': n?.type,
      'tun': isMobile || storage.tunMode,
      'route': storage.routeMode.name,
      if (isMobile || storage.tunMode) 'fakeip': storage.fakeIp,
    };
  }

  Future<void> disconnect() async {
    _cancelTests();
    _recoverTimer?.cancel();
    if (running && connectedAt != null) {
      Reporter.instance.event('disconnect', {
        ..._connInfo(),
        'duration_s': max(0, DateTime.now().difference(connectedAt!).inSeconds), // 改过系统时间时可能为负,
        'up_bytes': upTotal,
        'down_bytes': downTotal,
      });
    }
    status = CoreStatus.stopping;
    notifyListeners();
    await _stopWatchers();
    try {
      await backend.stop();
    } catch (e) {
      backend.addLog('[断开] 停止内核出错：$e');
    }
    // 安卓：等“已停止”通知到了再算断开完成（状态还是 stopping，监听器会忽略它），避免断开后马上重连被误判
    if (!await _waitMobileStopped()) {
      // VPN 其实还在运行：不能显示“未连接”，恢复成已连接让用户再点一次
      backend.addLog('[断开] VPN 没有停下来，仍在运行');
      status = CoreStatus.running;
      _afterStart();
      return;
    }
    _onStopped();
    notifyListeners();
  }

  Future<void> toggle() => running ? disconnect() : connect();

  Future<void> selectNode(String tag) async {
    selected = tag;
    await storage.setSelectedNode(tag);
    notifyListeners();
    final api = _api;
    if (running && _pendingApply) {
      await connect(); // 切换节点本来就会断开连接，顺便加载新的节点列表
      return;
    }
    if (running && api != null) {
      try {
        await api.select('proxy', tag);
        await api.closeAllConnections();
      } catch (_) {}
      // 连接中换节点：马上检测一次，新节点不通就立刻提示（不用等每分钟的巡检）
      unawaited(_checkAfterSwitch(api, tag));
    }
  }

  Future<void> _checkAfterSwitch(ClashApi api, String tag) async {
    final ok = await _verifyNode(api, initial: tag == 'auto');
    if (_api != api || selected != tag || status != CoreStatus.running) return;
    _healthFails = ok ? 0 : 2;
    if (nodeUnreachable != !ok) {
      nodeUnreachable = !ok;
      if (!ok) Reporter.instance.event('node_unreachable', {..._connInfo(), 'after': 'switch'});
      notifyListeners();
    }
  }

  Future<void> setRouteMode(RouteMode m) async {
    await storage.setRouteMode(m);
    notifyListeners();
    final api = _api;
    if (running && api != null) {
      try {
        await api.setMode(ConfigBuilder.clashMode(m));
        await api.closeAllConnections();
      } catch (_) {}
    }
  }

  Future<void> setTunMode(bool v) async {
    await storage.setTunMode(v);
    notifyListeners();
    if (running) await connect();
  }

  /// 增强模式（Fake-IP）：TUN 连接中改动要重新连接才生效
  Future<void> setFakeIp(bool v) async {
    await storage.setFakeIp(v);
    notifyListeners();
    if (running && (isMobile || storage.tunMode)) await connect();
  }

  /// 测速（算法见 DelayProbe）。
  /// * 已连接：用正在运行的内核测。
  /// * 未连接（电脑端）：临时在后台启动一个只用来测速的内核，空闲几秒后关闭。
  /// * 未连接（手机端）或临时内核启动失败：退回 TCP 连接测速。
  ///
  /// 全部测速最多同时测 10 个；点单个节点不排队，立刻开始测。
  static const _testParallel = 10;

  /// 正在测速的节点（界面上对应节点显示转圈）
  final Set<String> testingTags = {};
  DelayProbe? _probe; // 正式内核的测速入口
  Process? _tester;
  Future<DelayProbe?>? _testerProbe;
  Timer? _testerIdle;
  int _activeTests = 0;
  int _testGen = 0; // 内核重启 / 节点变化时加一，作废还没出结果的测速

  Future<void> testAll() async {
    if (testing || session.nodes.isEmpty) return;
    final gen = _testGen;
    final queue = Queue<ProxyNode>.of(session.nodes.where((n) => !testingTags.contains(n.tag)));
    testing = true;
    testingTags.addAll(queue.map((n) => n.tag));
    notifyListeners();
    Future<void> worker() async {
      while (queue.isNotEmpty && gen == _testGen) {
        await _measure(queue.removeFirst(), gen);
      }
    }

    await Future.wait(List.generate(_testParallel, (_) => worker()));
    if (gen == _testGen) {
      testing = false;
      notifyListeners();
    }
  }

  /// 单独测一个节点
  Future<void> testOne(ProxyNode n) async {
    if (!testingTags.add(n.tag)) return;
    notifyListeners();
    await _measure(n, _testGen);
  }

  Future<void> _measure(ProxyNode n, int gen) async {
    _activeTests++;
    _testerIdle?.cancel();
    try {
      // 至少转圈 0.5 秒，失败得很快时也能看出确实测过了
      final results = await Future.wait<int?>([
        _measureOnce(n, gen),
        Future<int?>.delayed(const Duration(milliseconds: 500)),
      ]);
      if (gen == _testGen) delays[n.tag] = results.first!;
    } finally {
      _activeTests--;
      if (gen == _testGen) {
        testingTags.remove(n.tag);
        notifyListeners();
      }
      if (_activeTests == 0) {
        _testerIdle = Timer(const Duration(seconds: 5), _stopTester);
      }
    }
  }

  Future<int> _measureOnce(ProxyNode n, int gen) async {
    // 内核里没有的新节点不能用正式内核测，走下面的临时测速内核
    final api = running && !_isStale(n) ? _api : null;
    if (api != null) {
      final probe = _probe;
      return probe != null ? probe.measure(n.tag) : api.delay(n.tag, AppConfig.delayTestUrl);
    }
    if (!isMobile && backend is DesktopBackend && !busy) {
      final starting = _testerProbe ??= _startTester();
      final probe = await starting;
      if (probe == null && identical(_testerProbe, starting)) _testerProbe = null; // 启动失败，下次再试
      if (gen != _testGen) return -1;
      if (probe != null) return probe.measure(n.tag);
    }
    return _tcpPing(n);
  }

  Future<DelayProbe?> _startTester() async {
    try {
      final nodes = [...session.nodes];
      final port = await _freePort(19190);
      final secret = _randomHex(16);
      final testPort = await _freePort(19390);
      final testSecret = _randomHex(16);
      final cfg = ConfigBuilder.build(CoreOptions(
        nodes: nodes,
        selected: 'auto',
        ruleSetDir: _ruleDir,
        workDir: _workDir,
        clashPort: port,
        clashSecret: secret,
        routeMode: RouteMode.global,
        ipv6: storage.ipv6,
        logLevel: 'error',
        testPort: testPort,
        testSecret: testSecret,
        testerOnly: true,
      ));
      final path = '$_workDir/test_config.json';
      await File(path).writeAsString(jsonEncode(cfg));
      final bin = (backend as DesktopBackend).binaryPath;
      if (!File(bin).existsSync()) return null;
      final gen = _testGen;
      final tester = await Process.start(bin, ['run', '-c', path, '-D', _workDir],
          workingDirectory: _workDir, environment: ConfigBuilder.coreEnv);
      if (gen != _testGen) {
        tester.kill(); // 启动期间用户点了连接
        return null;
      }
      _tester = tester;
      tester.stdout.drain<void>();
      // 临时测速内核的报错（连不上节点的具体原因）也放进日志
      tester.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((l) => backend.addLog('[测速内核] ${l.replaceAll(RegExp(r'\x1b\[[0-9;]*m'), '')}'), onError: (_) {});
      final api = ClashApi(port, secret);
      try {
        for (var i = 0; i < 40; i++) {
          if (_tester != tester) return null;
          if (await api.ping()) {
            return DelayProbe(
                port: testPort, password: testSecret, users: ConfigBuilder.testUsers(nodes), log: backend.addLog);
          }
          await Future.delayed(const Duration(milliseconds: 150));
        }
      } finally {
        api.close();
      }
      _stopTester();
    } catch (_) {
      _stopTester();
    }
    return null;
  }

  void _stopTester() {
    _testerIdle?.cancel();
    _tester?.kill();
    _tester = null;
    _testerProbe = null;
  }

  /// 作废所有进行中的测速（内核要重启、节点列表变了）
  void _cancelTests() {
    _testGen++;
    testing = false;
    testingTags.clear();
    _stopTester();
  }

  static Future<int> _tcpPing(ProxyNode n) async {
    if (n.type == 'hysteria2' || n.type == 'tuic' || n.type == 'hysteria') return -2;
    final sw = Stopwatch()..start();
    try {
      final s = await Socket.connect(n.server, n.port, timeout: const Duration(seconds: 4));
      sw.stop();
      s.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return -1;
    }
  }

  ProxyNode? get currentNode {
    final tag = selected == 'auto' ? autoNow : selected;
    for (final n in session.nodes) {
      if (n.tag == tag) return n;
    }
    return null;
  }

  Future<void> relaunchElevated() async {
    await storage.setTunMode(true);
    await backend.relaunchElevated();
    exit(0);
  }

  @override
  void dispose() {
    _cancelTests();
    _recoverTimer?.cancel();
    session.removeListener(_onSessionChanged);
    super.dispose();
  }
}
