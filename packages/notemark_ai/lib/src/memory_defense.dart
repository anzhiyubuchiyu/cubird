/// 入库前隐私与敏感凭据防线：剥离 `<private>` 块，拦截或脱敏密钥与凭据。
class MemoryDefenseResult {
  const MemoryDefenseResult({
    required this.text,
    this.blocked = false,
    this.privateStripped = false,
    this.redactedTypes = const <String>[],
  });

  final String text;
  final bool blocked;
  final bool privateStripped;
  final List<String> redactedTypes;

  bool get modified => privateStripped || redactedTypes.isNotEmpty;
}

abstract final class MemoryDefense {
  static final RegExp _privateBlock = RegExp(
    r'<private>[\s\S]*?</private>',
    caseSensitive: false,
  );

  static final RegExp _privateKeyHeader = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----',
  );

  static final List<({String type, RegExp pattern})> _secretPatterns =
      <({String type, RegExp pattern})>[
        (type: 'openai_key', pattern: RegExp(r'\bsk-[A-Za-z0-9_-]{20,}\b')),
        (type: 'anthropic_key', pattern: RegExp(r'\bsk-ant-[A-Za-z0-9_-]{20,}\b')),
        (
          type: 'github_token',
          pattern: RegExp(r'\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b'),
        ),
        (type: 'github_pat', pattern: RegExp(r'\bgithub_pat_[A-Za-z0-9_]{22,}\b')),
        (type: 'aws_access_key', pattern: RegExp(r'\bAKIA[0-9A-Z]{16}\b')),
        (type: 'slack_token', pattern: RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{10,}\b')),
        (
          type: 'google_api_key',
          pattern: RegExp(r'\bAIza[0-9A-Za-z_-]{30,}\b'),
        ),
        (
          type: 'jwt',
          pattern: RegExp(
            r'\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b',
          ),
        ),
        (
          type: 'bearer_token',
          pattern: RegExp(r'Bearer\s+[A-Za-z0-9._~+/-]{20,}=*', caseSensitive: false),
        ),
        (
          type: 'credential_url',
          pattern: RegExp(
            r'\b(?:postgres|postgresql|mysql|mongodb|redis|amqp)://[^:\s]+:[^@\s]+@[^\s]+',
            caseSensitive: false,
          ),
        ),
      ];

  /// 清理文本中的隐私区间与凭据。
  ///
  /// - 私钥块在所有通道都直接拦截（`blocked = true`）。
  /// - [blockOnSensitive] 为 true 时（自动蒸馏），命中任意凭据即整条丢弃。
  /// - [blockOnSensitive] 为 false 时（显式写入），命中凭据替换为 `[REDACTED:<type>]`。
  static MemoryDefenseResult sanitize(
    String raw, {
    bool blockOnSensitive = false,
  }) {
    var text = raw;
    var privateStripped = false;
    if (_privateBlock.hasMatch(text)) {
      privateStripped = true;
      text = text.replaceAll(_privateBlock, '').trim();
    }
    if (_privateKeyHeader.hasMatch(text)) {
      return const MemoryDefenseResult(
        text: '',
        blocked: true,
        redactedTypes: <String>['private_key'],
      );
    }
    final List<String> redacted = <String>[];
    for (final ({String type, RegExp pattern}) rule in _secretPatterns) {
      if (!rule.pattern.hasMatch(text)) continue;
      redacted.add(rule.type);
      if (blockOnSensitive) {
        return MemoryDefenseResult(
          text: '',
          blocked: true,
          privateStripped: privateStripped,
          redactedTypes: List<String>.unmodifiable(redacted),
        );
      }
      text = text.replaceAll(rule.pattern, '[REDACTED:${rule.type}]');
    }
    return MemoryDefenseResult(
      text: text.trim(),
      privateStripped: privateStripped,
      redactedTypes: List<String>.unmodifiable(redacted),
    );
  }
}
