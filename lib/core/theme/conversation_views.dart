import 'package:flutter/material.dart';
import 'theme_engine.dart';
import 'scene_paper.dart';

/// The owner supplies the same draft callbacks as the baseline conversation.
class ConversationCover extends StatelessWidget {
  const ConversationCover(
      {super.key, required this.starters, required this.onChoose});
  final List<(IconData, String, String, String)> starters;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final text = theme.textTheme;
    final style = ThemeLayout.of(context).style;
    final finish = style.finish;
    final title = switch (ThemeLayout.of(context).today) {
      TodayLayout.board => '墙上回信',
      TodayLayout.cabinet => '归档来函',
      TodayLayout.reel => '放映室留言',
      TodayLayout.shelf => '借阅手记',
      TodayLayout.tear => '台历便笺',
      TodayLayout.metrics => '观察日志',
      TodayLayout.month => '月末寄语',
      TodayLayout.soft => '轻声说',
      TodayLayout.neon => '深空接收站',
      TodayLayout.issue => '本期访谈',
      TodayLayout.quest => '旅店伙伴',
      TodayLayout.mini => '瓶中信',
      TodayLayout.sketch => '兔子来信',
      TodayLayout.loft => '阁楼夜话',
      _ => switch (finish) {
          Finish.press => '读者来信',
          Finish.linen => '页边随笔',
          Finish.walnut => '书桌信箱',
          Finish.wash => '寄语山间',
          Finish.bloom => '花园回信',
          Finish.orbit => '星际信号',
          Finish.pixel => 'CHAT.EXE',
          Finish.crystal => '聊点什么？',
          _ => '从哪里聊起？'
        }
    };
    Widget row(int i) {
      final (icon, label, detail, draft) = starters[i];
      final retro = finish == Finish.pixel;
      final press = finish == Finish.press;
      final paper = finish == Finish.linen || finish == Finish.wash;
      final orbit = finish == Finish.orbit;
      final color = retro || orbit ? Colors.white : c.onSurface;
      return Material(
          color: Colors.transparent,
          child: InkWell(
              onTap: () => onChoose(draft),
              child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: paper || press ? 2 : 12, vertical: 16),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (retro || press || paper)
                          Text(retro ? '[${i + 1}]' : '0${i + 1}',
                              style: text.titleLarge?.copyWith(
                                  color: retro
                                      ? Colors.lightGreenAccent
                                      : c.primary,
                                  fontFamily: retro ? 'Consolas' : null))
                        else
                          Icon(icon,
                              color: orbit ? Colors.lightBlueAccent : c.primary,
                              size: 26),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(label,
                                  style: text.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: color)),
                              const SizedBox(height: 4),
                              Text(detail,
                                  style: text.bodyMedium?.copyWith(
                                      color: retro || orbit
                                          ? Colors.white70
                                          : c.onSurfaceVariant))
                            ])),
                        if (!retro && !paper)
                          Icon(Icons.north_east, color: color, size: 18)
                      ]))));
    }

    final head = Text(title,
        style: text.headlineMedium?.copyWith(fontWeight: FontWeight.bold));
    final plate = switch (finish) {
      Finish.wash => 'ink',
      Finish.bloom => 'garden',
      Finish.walnut => 'study',
      _ => null
    };
    final body = switch (finish) {
      Finish.pixel => Container(
          decoration: BoxDecoration(
              color: const Color(0xff0c1b18),
              border: Border.all(color: c.outline, width: 3)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const ColoredBox(
                color: Color(0xff17378b),
                child: Padding(
                    padding: EdgeInsets.all(9),
                    child: Text('CHAT.EXE   /   NEW',
                        style: TextStyle(
                            color: Colors.white, fontFamily: 'Consolas')))),
            for (int i = 0; i < starters.length; i++) row(i),
            const Padding(
                padding: EdgeInsets.all(14),
                child: Text('> _',
                    style: TextStyle(
                        fontFamily: 'Consolas',
                        color: Colors.lightGreenAccent)))
          ])),
      Finish.orbit => Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(style.corner),
              gradient: const RadialGradient(
                  center: Alignment.topRight,
                  radius: 1.3,
                  colors: [Color(0xff513b84), Color(0xff111b3b)])),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Align(
                alignment: Alignment.centerRight,
                child: Icon(Icons.satellite_alt_outlined,
                    color: Colors.lightBlueAccent, size: 54)),
            Text(title,
                style: text.headlineMedium?.copyWith(color: Colors.white)),
            for (int i = 0; i < starters.length; i++) ...[
              const Divider(color: Colors.white24),
              row(i)
            ]
          ])),
      Finish.press || Finish.linen => Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: c.surface,
              border: finish == Finish.press
                  ? Border(
                      top: BorderSide(color: c.onSurface, width: 4),
                      bottom: BorderSide(color: c.onSurface, width: 2))
                  : Border(left: BorderSide(color: c.primary, width: 6))),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            head,
            const SizedBox(height: 4),
            Text(finish == Finish.press ? 'LETTERS   /   03' : '随手留一句，慢慢展开。',
                style: text.labelMedium),
            for (int i = 0; i < starters.length; i++) ...[
              Divider(color: c.outline),
              row(i)
            ]
          ])),
      _ => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (plate != null)
            Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(style.corner),
                    child: SizedBox(height: 142, child: ArtPlate(plate)))),
          head,
          const SizedBox(height: 12),
          for (int i = 0; i < starters.length; i++)
            Padding(
                padding: EdgeInsets.only(
                    bottom: 10,
                    left: finish == Finish.crystal && i == 1 ? 24 : 0,
                    right: finish == Finish.crystal && i != 1 ? 24 : 0),
                child: Material(
                    color: c.surface.withValues(alpha: .88),
                    shape: RoundedRectangleBorder(
                        side: BorderSide(color: c.outlineVariant),
                        borderRadius: BorderRadius.circular(style.corner)),
                    child: row(i)))
        ])
    };
    return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600), child: body));
  }
}
