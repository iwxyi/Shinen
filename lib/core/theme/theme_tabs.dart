import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'app_theme.dart';
import 'scene_paper.dart';
import 'theme_engine.dart';

const homeLabels = ['今日', '时光', '树洞', '我'];

/// The same controls are used in the gallery and in the live app.
class ThemeTabs extends StatelessWidget {
  const ThemeTabs({super.key, required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;

  static double height(BuildContext context) =>
      32 + MediaQuery.textScalerOf(context).scale(16);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final book = ThemeLayout.of(context).navigation == HomeNavigation.bookmarks;
    final ink = theme.colorScheme.onSurface;
    final primary = theme.colorScheme.primary;
    return Material(
        color: theme.scaffoldBackgroundColor,
        child: SafeArea(
            bottom: false,
            child: Container(
              height: height(context),
              decoration: BoxDecoration(
                  border: Border(
                      bottom: BorderSide(
                          color: book ? theme.colorScheme.outline : ink))),
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: book ? 520 : 840),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (int i = 0; i < homeLabels.length; i++)
                          Expanded(
                              child: Semantics(
                            selected: i == selected,
                            button: true,
                            child: InkWell(
                                onTap: () => onSelect(i),
                                child: Center(
                                  child: AnimatedContainer(
                                    key: ValueKey(book),
                                    duration: ThemeLayout.of(context).motion ==
                                            MotionStyle.still
                                        ? Duration.zero
                                        : AppMotion.duration(
                                            context, AppMotion.response),
                                    margin: EdgeInsets.fromLTRB(
                                        4, 0, 4, book && selected != i ? 9 : 0),
                                    width: book ? 76 : double.infinity,
                                    decoration: BoxDecoration(
                                      color: book
                                          ? (i == selected
                                              ? primary
                                              : primary.withValues(alpha: .09))
                                          : null,
                                      borderRadius: book
                                          ? const BorderRadius.vertical(
                                              bottom: Radius.circular(12))
                                          : null,
                                      border: !book && i == selected
                                          ? Border(
                                              bottom: BorderSide(
                                                  color:
                                                      theme.shinenColors.accent,
                                                  width: 4))
                                          : null,
                                    ),
                                    alignment: Alignment.center,
                                    child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(homeLabels[i],
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                    fontWeight: i == selected
                                                        ? FontWeight.w800
                                                        : FontWeight.w400,
                                                    letterSpacing: book ? 2 : 4,
                                                    color: book && i == selected
                                                        ? theme.colorScheme
                                                            .onPrimary
                                                        : ink))),
                                  ),
                                )),
                          )),
                      ])),
            )));
  }
}

class SceneActions extends InheritedWidget {
  const SceneActions({super.key, required this.select, required super.child});
  final ValueChanged<int> select;
  static void go(BuildContext context, int i) =>
      context.getInheritedWidgetOfExactType<SceneActions>()?.select(i);
  @override
  bool updateShouldNotify(SceneActions old) => old.select != select;
}

/// Navigation may change position without replacing the active page host.
class ThemeShell extends StatelessWidget {
  const ThemeShell(
      {super.key,
      required this.selectedIndex,
      required this.onSelect,
      required this.child});
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final theme = Theme.of(context);
      final style = ThemeLayout.of(context).style;
      void change(int i) {
        if (i != selectedIndex) style.feedback();
        onSelect(i);
      }

      final scene = ThemeLayout.of(context).icons ?? theme.shinenColors.scene;
      final icons = scene.icons;
      const labels = homeLabels;
      final nav = ThemeLayout.of(context).navigation;
      final top =
          nav == HomeNavigation.columns || nav == HomeNavigation.bookmarks;
      const selected = [
        Icons.today,
        Icons.history,
        Icons.auto_awesome,
        Icons.person
      ];
      final rail =
          nav == HomeNavigation.adaptiveRail && constraints.maxWidth >= 900;
      final floating = nav == HomeNavigation.floating;
      final radius = style.radius != null || style.finish != Finish.original
          ? style.corner
          : scene.radius;
      final shape =
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
      final colors = theme.colorScheme;
      final bar = NavigationBarTheme(
          data: theme.navigationBarTheme.copyWith(
              backgroundColor: colors.surfaceContainer,
              indicatorShape: shape,
              indicatorColor: colors.primary.withValues(
                  alpha: theme.brightness == Brightness.dark ? .28 : .15),
              iconTheme: WidgetStateProperty.resolveWith((states) =>
                  IconThemeData(
                      color: states.contains(WidgetState.selected)
                          ? colors.primary
                          : colors.onSurfaceVariant)),
              labelTextStyle: WidgetStateProperty.resolveWith((states) =>
                  TextStyle(
                      fontSize: 12,
                      fontWeight:
                          states.contains(WidgetState.selected)
                              ? FontWeight.bold
                              : FontWeight.normal,
                      color: states.contains(WidgetState.selected)
                          ? colors.primary
                          : colors.onSurfaceVariant))),
          child: NavigationBar(
            selectedIndex: selectedIndex,
            onDestinationSelected: change,
            height: 64 +
                (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(0, 18),
            elevation: 0,
            destinations: [
              for (int i = 0; i < labels.length; i++)
                NavigationDestination(
                    icon:
                        Builder(builder: (ctx) => style.icon(ctx, i, icons[i])),
                    label: labels[i],
                    selectedIcon:
                        scene == ThemeScene.journal && style.assets.isEmpty
                            ? Icon(selected[i])
                            : null),
            ],
          ));
      return Scaffold(
        appBar: top
            ? PreferredSize(
                preferredSize: Size.fromHeight(ThemeTabs.height(context)),
                child: ThemeTabs(selected: selectedIndex, onSelect: change),
              )
            : null,
        body: Row(children: [
          if (rail)
            NavigationRail(
              selectedIndex: selectedIndex,
              onDestinationSelected: change,
              labelType: NavigationRailLabelType.all,
              indicatorShape: shape,
              indicatorColor: colors.primaryContainer,
              destinations: [
                for (int i = 0; i < labels.length; i++)
                  NavigationRailDestination(
                      icon: Builder(
                          builder: (ctx) => style.icon(ctx, i, icons[i])),
                      label: Text(labels[i]))
              ],
            ),
          // Keep the tab overlay mounted when switching navigation layouts.
          Expanded(child: SceneActions(select: change, child: child)),
        ]),
        bottomNavigationBar: rail || top
            ? null
            : nav == HomeNavigation.taskbar
                ? SafeArea(
                    top: false,
                    child: Material(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: Row(children: [
                          for (int i = 0; i < labels.length; i++)
                            Expanded(
                                child: Padding(
                                    padding: const EdgeInsets.all(3),
                                    child: Semantics(
                                        selected: i == selectedIndex,
                                        child: TextButton(
                                            onPressed: () => change(i),
                                            style: TextButton.styleFrom(
                                                shape: RoundedRectangleBorder(
                                                    side: BorderSide(
                                                        color: theme.colorScheme
                                                            .outline)),
                                                backgroundColor: i ==
                                                        selectedIndex
                                                    ? theme.colorScheme.surface
                                                    : theme.colorScheme
                                                        .surfaceContainerHigh,
                                                minimumSize: const Size(0, 48),
                                                padding:
                                                    const EdgeInsets.all(4)),
                                            child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                child: Row(children: [
                                                  style.icon(
                                                      context, i, icons[i],
                                                      size: 18),
                                                  const SizedBox(width: 4),
                                                  Text(labels[i])
                                                ])))))),
                        ])))
                : floating || radius >= 16
                    ? SafeArea(
                        top: false,
                        minimum: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                        child: Material(
                            elevation: 0,
                            shape: shape.copyWith(
                                side: BorderSide(
                                    color: colors.outlineVariant
                                        .withValues(alpha: .65))),
                            clipBehavior: Clip.antiAlias,
                            child: bar),
                      )
                    : bar,
      );
    });
  }
}
