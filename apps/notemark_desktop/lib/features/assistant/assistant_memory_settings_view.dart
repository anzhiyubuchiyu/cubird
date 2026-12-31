import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';

/// 运行时记忆与自动蒸馏设置的可嵌入视图（统一发丝线与右对齐控件）。
class AssistantMemorySettingsView extends StatelessWidget {
  const AssistantMemorySettingsView({
    super.key,
    required this.enabled,
    required this.onChanged,
    this.autoDistillEnabled = true,
    this.onAutoDistillChanged,
    this.distillProfileId = '',
    this.profileOptions = const <({String id, String label})>[],
    this.onDistillProfileChanged,
    this.onRebuildIndexes,
  });

  final bool enabled;
  final ValueChanged<bool> onChanged;
  final bool autoDistillEnabled;
  final ValueChanged<bool>? onAutoDistillChanged;
  final String distillProfileId;
  final List<({String id, String label})> profileOptions;
  final ValueChanged<String>? onDistillProfileChanged;
  final VoidCallback? onRebuildIndexes;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;

    Widget row({
      required String title,
      required String subtitle,
      required Widget trailing,
      VoidCallback? onTap,
    }) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: AppSpacing.lg,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        color: muted,
                      ),
                    ),
                  ],
                ),
              ),
              trailing,
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        row(
          title: '运行时记忆',
          subtitle: '按需保存与检索长期事实、偏好、决定与约束。',
          onTap: () => onChanged(!enabled),
          trailing: AiCompactSwitch(
            key: const ValueKey<String>('memory-runtime-switch'),
            value: enabled,
            onChanged: onChanged,
          ),
        ),
        if (onAutoDistillChanged != null) ...<Widget>[
          const AiHairlineRule(),
          row(
            title: '自动蒸馏',
            subtitle: '压缩前与空闲时异步抽取长期记忆，自动拦截敏感信息。',
            onTap: enabled
                ? () => onAutoDistillChanged!(!autoDistillEnabled)
                : null,
            trailing: AiCompactSwitch(
              key: const ValueKey<String>('memory-distill-switch'),
              value: autoDistillEnabled,
              onChanged: enabled ? onAutoDistillChanged : null,
            ),
          ),
        ],
        if (onDistillProfileChanged != null &&
            profileOptions.isNotEmpty) ...<Widget>[
          const AiHairlineRule(),
          row(
            title: '蒸馏模型',
            subtitle: '指定后台抽取记忆使用的模型。',
            trailing: SizedBox(
              width: 240,
              child: DropdownButtonFormField<String>(
                initialValue:
                    profileOptions.any((p) => p.id == distillProfileId)
                    ? distillProfileId
                    : '',
                isExpanded: true,
                icon: const LucideIcon('chevron-down', size: 14),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: context.surfaces.subtle,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: 9,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: scheme.onSurface.withValues(alpha: 0.07),
                    ),
                  ),
                ),
                items: <DropdownMenuItem<String>>[
                  const DropdownMenuItem<String>(
                    value: '',
                    child: Text('跟随当前会话模型', overflow: TextOverflow.ellipsis),
                  ),
                  for (final ({String id, String label}) item in profileOptions)
                    DropdownMenuItem<String>(
                      value: item.id,
                      child: Text(item.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: enabled && autoDistillEnabled
                    ? (String? value) => onDistillProfileChanged!(value ?? '')
                    : null,
              ),
            ),
          ),
        ],
        if (onRebuildIndexes != null) ...<Widget>[
          const AiHairlineRule(),
          row(
            title: '检索索引',
            subtitle: '索引异常或迁移后可手动重建。',
            trailing: OutlinedButton(
              onPressed: onRebuildIndexes,
              child: const Text('重建索引'),
            ),
          ),
        ],
      ],
    );
  }
}
