import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koyun_vpn/services/request_sign.dart';
import 'package:koyun_vpn/services/updater.dart';

void main() {
  final key = base64Encode(List.filled(32, 'k'.codeUnitAt(0)));
  tearDown(() => RequestSign.configure(null));

  test('订阅签名：格式固定，两种订阅地址都能取到 token', () async {
    RequestSign.configure({'id': 'k1', 'key': key});
    final a = await RequestSign.header('https://x.test/s/tokabc?flag=sing-box', now: 1790000000);
    final b = await RequestSign.header('https://x.test/api/v1/client/subscribe?token=tokabc', now: 1790000000);
    expect(a, matches(RegExp(r'^1\.k1\.1790000000\.[A-Za-z0-9_-]{43}$')));
    expect(a, b);
    // ignore: avoid_print
    print('SIGN=$a'); // 给 PHP 插件测试用，确认两边算法一致
  });

  test('没有密钥或密钥不合格：不带签名', () async {
    for (final c in [null, 'x', <String, dynamic>{}, {'id': 'k1', 'key': 'YWJj'}, {'id': 'K 1', 'key': key}]) {
      RequestSign.configure(c);
      expect(await RequestSign.header('https://x.test/s/tok'), isNull);
    }
  });

  group('更新包校验', () {
    final sha = List<int>.generate(32, (i) => i);
    final hex = sha.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    late List<int> pub;
    late Map<String, dynamic> good;
    setUp(() async {
      final kp = await Ed25519().newKeyPair();
      pub = (await kp.extractPublicKey()).bytes;
      final sig = await Ed25519().sign(utf8.encode('koyun-update-v1\n1.1.11\nwindows\n$hex'), keyPair: kp);
      good = {
        'version': '1.1.11',
        'files': {
          'windows': {'sha256': hex, 'sig': base64Encode(sig.bytes)}
        }
      };
    });
    Future<bool> check(Map<String, dynamic>? m, {String v = '1.1.11', String p = 'windows', List<int>? h}) =>
        Updater.verifyPackage(manifest: m, version: v, platform: p, sha256: h ?? sha, publicKey: pub);

    test('正确的安装包通过', () async => expect(await check(good), isTrue));
    test('文件被改、版本不符、平台不符、没有清单、签名被改：全部拒绝', () async {
      expect(await check(good, h: List.filled(32, 0)), isFalse);
      expect(await check(good, v: '1.1.12'), isFalse);
      expect(await check(good, p: 'macos'), isFalse);
      expect(await check(null), isFalse);
      expect(await check({}), isFalse);
      final bad = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
      bad['files']['windows']['sig'] = base64Encode(List.filled(64, 1));
      expect(await check(bad), isFalse);
      // 降级攻击：把旧版清单的版本号改成新的
      final renamed = {...good, 'version': '1.1.12'};
      expect(await check(renamed, v: '1.1.12'), isFalse);
    });
  });
}
