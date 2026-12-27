import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 账号模式：Xboard 账号登录 / 本地导入订阅
enum AccountMode { none, xboard, local }

/// 分流模式（通过 Clash API 的 mode 实时切换，不用重启内核）
enum RouteMode { rule, global, direct }

/// 本地持久化（轻量设置放 SharedPreferences，节点缓存放文件）
class Storage {
  late SharedPreferences _p;
  late Directory dataDir;

  Future<void> init() async {
    _p = await SharedPreferences.getInstance();
    dataDir = Directory('${(await getApplicationSupportDirectory()).path}/koyun');
    await dataDir.create(recursive: true);
  }

  /// 仅供自动化测试使用：不依赖系统目录
  Future<void> initForTest(Directory dir) async {
    _p = await SharedPreferences.getInstance();
    dataDir = dir;
  }

  /// 匿名设备编号（统计用，随机生成，和账号无关）
  String? get deviceId => _p.getString('device_id');
  Future<void> setDeviceId(String v) => _p.setString('device_id', v);

  /// 上次查到的本机 IP 信息（JSON），启动时先显示
  String? get lastLocalIp => _p.getString('last_local_ip');
  Future<void> setLastLocalIp(String v) => _p.setString('last_local_ip', v);

  /// 上次成功获取的引导配置原文（已签名加密的 boot.json）
  String? get bootDoc => _p.getString('boot_doc');
  Future<void> setBootDoc(String v) => _p.setString('boot_doc', v);

  // ---- 账号 ----
  AccountMode get mode =>
      AccountMode.values.firstWhere((m) => m.name == _p.getString('mode'),
          orElse: () => AccountMode.none);
  Future<void> setMode(AccountMode m) => _p.setString('mode', m.name);

  String? get authData => _p.getString('auth');
  Future<void> setAuthData(String? v) =>
      v == null ? _p.remove('auth') : _p.setString('auth', v);

  String? get lastEmail => _p.getString('last_email');
  Future<void> setLastEmail(String v) => _p.setString('last_email', v);

  String? get preferredApiHost => _p.getString('api_host');
  Future<void> setPreferredApiHost(String v) => _p.setString('api_host', v);

  /// Xboard 订阅地址（用于被墙时兜底）
  String? get subscribeUrl => _p.getString('sub_url');
  Future<void> setSubscribeUrl(String? v) =>
      v == null ? _p.remove('sub_url') : _p.setString('sub_url', v);

  /// 本地导入模式的订阅链接
  String? get localSubUrl => _p.getString('local_sub_url');
  Future<void> setLocalSubUrl(String? v) =>
      v == null ? _p.remove('local_sub_url') : _p.setString('local_sub_url', v);

  // ---- 节点 ----
  String? get selectedNode => _p.getString('selected_node');
  Future<void> setSelectedNode(String? v) =>
      v == null ? _p.remove('selected_node') : _p.setString('selected_node', v);

  int get lastRefresh => _p.getInt('last_refresh') ?? 0;
  Future<void> setLastRefresh(int v) => _p.setInt('last_refresh', v);

  File get _nodesFile => File('${dataDir.path}/nodes.json');

  Future<Map<String, dynamic>?> loadNodeCache() async {
    try {
      if (!await _nodesFile.exists()) return null;
      return jsonDecode(await _nodesFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveNodeCache(Map<String, dynamic> v) async {
    final tmp = File('${_nodesFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(v), flush: true);
    await tmp.rename(_nodesFile.path); // 原子替换，防止写一半断电损坏
  }

  Future<void> clearNodeCache() async {
    if (await _nodesFile.exists()) await _nodesFile.delete();
  }

  /// 备用订阅：上次可用的节点和订阅地址。退出账号也保留，登录不上时可以切回来用。
  File get _backupFile => File('${dataDir.path}/local_backup.json');

  Future<Map<String, dynamic>?> loadLocalBackup() async {
    try {
      if (!await _backupFile.exists()) return null;
      return jsonDecode(await _backupFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveLocalBackup(Map<String, dynamic> v) async {
    final tmp = File('${_backupFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(v), flush: true);
    await tmp.rename(_backupFile.path);
  }

  Future<void> clearLocalBackup() async {
    if (await _backupFile.exists()) await _backupFile.delete();
  }

  // ---- 设置 ----
  RouteMode get routeMode =>
      RouteMode.values.firstWhere((m) => m.name == _p.getString('route_mode'),
          orElse: () => RouteMode.rule);
  Future<void> setRouteMode(RouteMode m) => _p.setString('route_mode', m.name);

  /// 桌面端是否启用 TUN（虚拟网卡）模式；移动端始终是 VPN 模式
  bool get tunMode => _p.getBool('tun') ?? false;
  Future<void> setTunMode(bool v) => _p.setBool('tun', v);

  /// 增强模式（Fake-IP），只在 TUN / 手机 VPN 下生效
  bool get fakeIp => _p.getBool('fake_ip') ?? false;
  Future<void> setFakeIp(bool v) => _p.setBool('fake_ip', v);

  bool get ipv6 => _p.getBool('ipv6') ?? false;
  Future<void> setIpv6(bool v) => _p.setBool('ipv6', v);

  /// 安卓：已经提示过“允许后台运行”
  bool get bgHintShown => _p.getBool('bg_hint') ?? false;
  Future<void> setBgHintShown(bool v) => _p.setBool('bg_hint', v);

  bool get autoConnect => _p.getBool('auto_connect') ?? false;
  Future<void> setAutoConnect(bool v) => _p.setBool('auto_connect', v);

  /// 界面语言："" 表示跟随系统
  /// 安卓分应用代理：off 关闭 / bypass 所选应用不走代理 / only 只有所选应用走代理
  String get perAppMode => _p.getString('per_app_mode') ?? 'off';
  Future<void> setPerAppMode(String v) => _p.setString('per_app_mode', v);
  List<String> get perAppList => _p.getStringList('per_app_list') ?? const [];
  Future<void> setPerAppList(List<String> v) => _p.setStringList('per_app_list', v);

  /// 节点列表按延迟排序
  bool get sortByDelay => _p.getBool('sort_delay') ?? false;
  Future<void> setSortByDelay(bool v) => _p.setBool('sort_delay', v);

  /// 系统代理守卫：被其他软件改掉时自动恢复（默认开）
  bool get proxyGuard => _p.getBool('proxy_guard') ?? true;
  Future<void> setProxyGuard(bool v) => _p.setBool('proxy_guard', v);

  /// 主题：light 奶白（默认，和 1.1.6 一样）/ dark 深色 / system 跟随系统
  String get themeMode => _p.getString('theme_mode') ?? 'light';
  Future<void> setThemeMode(String v) => _p.setString('theme_mode', v);

  String get localeOverride => _p.getString('locale') ?? '';
  Future<void> setLocaleOverride(String v) => _p.setString('locale', v);

  Future<void> clearAccount() async {
    await setAuthData(null);
    await setSubscribeUrl(null);
    await _p.remove('sub_token'); // 旧版本存过，不再使用
    await setLocalSubUrl(null);
    await setSelectedNode(null);
    await _p.remove('last_refresh');
    await setMode(AccountMode.none);
    await clearNodeCache();
  }
}
