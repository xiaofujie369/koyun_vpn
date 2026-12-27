// 安卓保活测试用的小程序（不是正式 App 入口）：打开就连接，并在日志里打印状态。
// 测试脚本用 adb 强杀界面进程 / VPN 进程，检查：界面没了 VPN 还在、重新打开能接回、VPN 进程死了会自动重连。
import 'package:flutter/material.dart';
import 'package:koyun_vpn/api/xboard_api.dart';
import 'package:koyun_vpn/core/core_service.dart';
import 'package:koyun_vpn/models/node.dart';
import 'package:koyun_vpn/services/session.dart';
import 'package:koyun_vpn/services/storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final storage = Storage();
  await storage.init();
  final session = Session(storage, XboardApi(storage))..mode = AccountMode.xboard;
  session.nodes = [
    ProxyNode({'tag': '正常节点', 'type': 'socks', 'server': '10.0.2.2', 'server_port': 18611}),
  ];
  final core = CoreService(storage, session);
  await core.init();
  // ignore: avoid_print
  void log(String s) => print('KVKEEP $s');
  log('init status=${core.status.name} since=${core.connectedAt?.millisecondsSinceEpoch}');
  var last = core.status;
  core.addListener(() {
    if (core.status != last) log('status=${(last = core.status).name} err=${core.lastError}');
  });
  if (!core.running) {
    await core.selectNode('正常节点');
    await core.connect();
    log('connected status=${core.status.name} since=${core.connectedAt?.millisecondsSinceEpoch}');
  }
}
