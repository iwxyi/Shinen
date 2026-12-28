import 'package:flutter/material.dart';

import '../../../core/routing/app_routes.dart';
import '../../../data/models/ai_analysis_job.dart';
import '../../../data/repositories/ai_analysis_queue_bus.dart';
import '../../../data/repositories/ai_analysis_queue_repository.dart';
import '../../../data/services/shinen_mcp_bridge.dart';

class DiaryQueueTile extends StatefulWidget {
  const DiaryQueueTile({super.key});

  static const title = '日记整理进度';

  @override
  State<DiaryQueueTile> createState() => _DiaryQueueTileState();
}

class _DiaryQueueTileState extends State<DiaryQueueTile> {
  late Future<String> _progress;

  @override
  void initState() {
    super.initState();
    _progress = _loadProgress();
    AiAnalysisQueueBus.version.addListener(_refresh);
  }

  @override
  void dispose() {
    AiAnalysisQueueBus.version.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    final progress = _loadProgress();
    setState(() {
      _progress = progress;
    });
  }

  Future<String> _loadProgress() async {
    final jobs = await const AiAnalysisQueueRepository().listJobs();
    final completed =
        jobs.where((job) => job.state == AiAnalysisJobState.completed).length;
    final included = jobs.where((job) => job.state != AiAnalysisJobState.ignored).length;
    return '$completed/$included';
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
        future: _progress,
        builder: (context, snapshot) => SettingsStatusTile(
          icon: Icons.auto_awesome_motion_outlined,
          title: DiaryQueueTile.title,
          status: snapshot.data,
          adaptive: true,
          route: AppRoutes.aiTaskQueue,
        ),
      );
}

class McpStatusTile extends StatelessWidget {
  const McpStatusTile({super.key, this.onlyWhenEnabled = false});

  final bool onlyWhenEnabled;

  @override
  Widget build(BuildContext context) {
    final bridge = ShinenMcpBridge.instance;
    return ValueListenableBuilder<String>(
      valueListenable: bridge,
      builder: (context, status, _) {
        if (onlyWhenEnabled && !bridge.connected && !bridge.hasSavedPairing) {
          return const SizedBox.shrink();
        }
        final tile = SettingsStatusTile(
          icon: Icons.cable_outlined,
          title: 'MCP',
          status: status,
          route: AppRoutes.mcp,
        );
        return onlyWhenEnabled
            ? Column(children: [
                const Divider(height: 1, indent: 56, endIndent: 16),
                tile,
              ])
            : tile;
      },
    );
  }
}

class SettingsStatusTile extends StatelessWidget {
  const SettingsStatusTile({
    super.key,
    required this.icon,
    required this.title,
    required this.status,
    required this.route,
    this.adaptive = false,
  });

  final IconData icon;
  final String title;
  final String? status;
  final String route;
  final bool adaptive;

  @override
  Widget build(BuildContext context) {
    final label = status;
    return ListTile(
      leading: Icon(icon),
      title: label == null
          ? Text(title)
          : LayoutBuilder(builder: (context, constraints) {
              const gap = 12.0;
              final titleStyle = DefaultTextStyle.of(context).style;
              final theme = Theme.of(context);
              final statusStyle = theme.textTheme.bodySmall!.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              );
              final direction = Directionality.of(context);
              final scaler = MediaQuery.textScalerOf(context);
              if (adaptive &&
                  TextPainter.computeWidth(
                            text: TextSpan(text: title, style: titleStyle),
                            textDirection: direction,
                            textScaler: scaler,
                          ) +
                          gap +
                          TextPainter.computeWidth(
                            text: TextSpan(text: label, style: statusStyle),
                            textDirection: direction,
                            textScaler: scaler,
                          ) >
                      constraints.maxWidth) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title),
                    const SizedBox(height: 2),
                    Text(label, style: statusStyle),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: Text(title)),
                  const SizedBox(width: gap),
                  if (adaptive)
                    Text(label, style: statusStyle)
                  else
                    Flexible(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Text(label,
                            style: statusStyle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ),
                    ),
                ],
              );
            }),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).pushNamed(route),
    );
  }
}
