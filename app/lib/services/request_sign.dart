import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// 订阅请求签名：证明请求来自 Koyun App 的登录账号，而不是改了 User-Agent 的其它客户端。
///
/// 密钥不写进代码，由启动引导配置（加密 + 签名的 boot.json）下发：{"sign": {"id": "k1", "key": "base64"}}，
/// 换密钥不用发版。没有密钥时不带签名，网站按旧办法（User-Agent）识别。
/// 格式：`X-Koyun-Sign: 1.密钥编号.Unix秒.HMAC-SHA256`（base64url，去掉 =）
/// 签名内容："koyun-sub\nUnix秒\n订阅token"
/// 注意：密钥最终在客户电脑上，能挡住普通伪造，挡不住专门逆向的人。
class RequestSign {
  RequestSign._();
  static const headerName = 'X-Koyun-Sign';
  static String _id = '';
  static List<int> _key = const [];

  static void configure(dynamic cfg) {
    _id = '';
    _key = const [];
    if (cfg is! Map) return;
    try {
      final id = cfg['id'].toString();
      final key = base64Decode(cfg['key'].toString());
      if (!RegExp(r'^[a-z0-9]{1,16}$').hasMatch(id) || key.length < 32) return;
      _id = id;
      _key = key;
    } catch (_) {}
  }

  /// 订阅地址里的 token：?token=xxx，或路径最后一段 /s/xxx
  static String tokenOf(String url) {
    final u = Uri.parse(url);
    return u.queryParameters['token'] ?? (u.pathSegments.isEmpty ? '' : u.pathSegments.last);
  }

  static Future<String?> header(String url, {int? now}) async {
    final token = tokenOf(url);
    if (_key.isEmpty || token.isEmpty) return null;
    final ts = now ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final mac = await Hmac.sha256()
        .calculateMac(utf8.encode('koyun-sub\n$ts\n$token'), secretKey: SecretKey(_key));
    return '1.$_id.$ts.${base64Url.encode(mac.bytes).replaceAll('=', '')}';
  }
}
