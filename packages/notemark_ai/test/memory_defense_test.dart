import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('剥离 private 块', () {
    final res = MemoryDefense.sanitize('保留这段 <private>不要保存秘密</private> 结尾');
    expect(res.blocked, isFalse);
    expect(res.privateStripped, isTrue);
    expect(res.text, '保留这段  结尾');
  });

  test('显式写入脱敏 API Key，自动蒸馏整条拦截', () {
    const sample = '使用 token ghp_1234567890abcdefghijklmno 访问仓库';
    final explicit = MemoryDefense.sanitize(sample, blockOnSensitive: false);
    expect(explicit.blocked, isFalse);
    expect(explicit.text, contains('[REDACTED:github_token]'));
    expect(explicit.text, isNot(contains('ghp_1234567890')));

    final distilled = MemoryDefense.sanitize(sample, blockOnSensitive: true);
    expect(distilled.blocked, isTrue);
    expect(distilled.text, isEmpty);
  });

  test('私钥在所有通道都直接拦截', () {
    const key = '-----BEGIN RSA PRIVATE KEY-----\nMIIE...';
    expect(MemoryDefense.sanitize(key, blockOnSensitive: false).blocked, isTrue);
    expect(MemoryDefense.sanitize(key, blockOnSensitive: true).blocked, isTrue);
  });
}
