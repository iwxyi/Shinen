import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../data/models/app_user_profile.dart';

class MembershipStatusRow extends StatelessWidget {
  const MembershipStatusRow({
    super.key,
    required this.status,
    this.openingShop = false,
    this.onTap,
  });

  final AppMemberStatus? status;
  final bool openingShop;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = status?.active == true;
    final expiry = status?.expireAt;
    final permanent = status?.permanent == true;
    final gold = theme.brightness == Brightness.dark
        ? const Color(0xFFFFD275)
        : const Color(0xFF946300);
    final statusColor = status == null
        ? colors.onSurfaceVariant
        : (active ? gold : colors.error);
    return ListTile(
      leading: const Icon(Icons.star_outline_rounded),
      onTap: openingShop ? null : onTap,
      title: Row(
        children: [
          const Expanded(child: Text('会员状态')),
          const SizedBox(width: 8),
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3),
                      child: Text(
                        status == null ? '待确认' : (active ? '会员' : '免费用户'),
                        textAlign: TextAlign.end,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: statusColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (active && (expiry != null || permanent)) ...[
                    const SizedBox(height: 4),
                    Text(
                      permanent
                          ? '永久有效'
                          : '${DateFormat('yyyy-MM-dd').format(expiry!.toLocal())} 到期',
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
      trailing: openingShop
          ? const SizedBox.square(
              dimension: 24,
              child: Padding(
                padding: EdgeInsets.all(4),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : (onTap != null ? const Icon(Icons.chevron_right) : null),
    );
  }
}
