import 'app_theme.dart';
import 'theme_engine.dart';

/// Explain observable behavior, keeping data milestones distinct from ambient art.
extension ThemeGuide on ThemeManifest {
  String get discovery => switch (layout.today) {
        TodayLayout.feed => switch (effectivePalette.scene) {
            ThemeScene.garden => '留意页眉的桂花枝。风起时叶片轻摆，偶尔有一片落下。',
            ThemeScene.frost => '银杏叶随风翻动，偶尔从页眉飘落。',
            ThemeScene.dawn => '太阳随本地时间沿山脊升落，黄昏渐暖，入夜后换成月亮和星光。',
            ThemeScene.rain => '月亮留在原地，细雨沿着页眉落下。',
            ThemeScene.film => '页眉两侧的齿孔缓慢走片，像一卷放映中的旧胶片。',
            ThemeScene.blueprint => '看页眉的制图圆规，细线沿着刻度缓缓旋转。',
            ThemeScene.letter => '信封上的印记轻轻起伏，日记沿着信纸向下展开。',
            ThemeScene.journal => '页眉的书签会轻轻起伏。换一种经典配色，页眉的景物也会改变。',
          },
        TodayLayout.galaxy => '每个记录日点亮一颗星，点星星可重读当天。累计写满 3 天，第一组金色星座就会出现。',
        TodayLayout.garden => '每个记录日开一朵花。累计写满 3 天，枝头会长出第一簇藤花，颜色随翻到的季节变化。',
        TodayLayout.rings => '每多一个有记录的年份，就添一圈年轮。点年轮上的日期，重读那一天。',
        TodayLayout.quest => '累计记录 7 天升一级，不必连续。写下今天的日记，迎风的小旗会变成金色。',
        TodayLayout.shelf => '一个月装订成一册。记录的日子越多，书脊越宽，最多计入 28 天。',
        TodayLayout.metrics => '近七天的柱高随每天的篇数变化。点一根柱子，回看那天的记录。',
        TodayLayout.month => '圆点标出写过日记的日期。点选一天，就能展开当天的记录。',
        TodayLayout.reel => '每格底片标着当天的篇数。横向拖动胶片，选一格重看那一天。',
        TodayLayout.tear => '翻到某一天，台历会告诉你当天写了几篇，下面就能读到原文。',
        TodayLayout.newspaper => '报头有细微的油墨明暗变化。进入时光，按月翻阅往期报刊。',
        TodayLayout.book => '书签轻轻摇动。今天写了多篇时，可以前后翻页，时光里还有章节目录。',
        TodayLayout.dashboard => '把常用模块拖到前面，调整栏宽。拾年会记住你排好的桌面。',
        TodayLayout.retro => '留意桌面上跳动的像素。打开文件看日记，去时光按月份找旧文件。',
        TodayLayout.study => '每个写过日记的月份装订成一册。点书脊重读那个月，或轻点台灯看光里的微尘。',
        TodayLayout.ink => '山间有飞鸟缓缓掠过。到时光展开横卷，沿着山水回看旧日。',
        TodayLayout.glass => '页眉的透明气泡缓缓浮动，切换内容时，底下的光影仍然可见。',
        TodayLayout.board => '拖动图钉，可以微调便签在这面墙上的位置。',
        TodayLayout.cabinet => '点抽屉标签展开内容。想查旧记录，可以在时光里按月份翻找文件。',
        TodayLayout.soft => '两朵小云在页眉轻轻飘动。轻触浮雕开关，在日记、回忆和进度间切换。',
        TodayLayout.neon => '波形缓慢流动。调到回声频道，波峰的疏密也会改变。',
        TodayLayout.issue => '封面的太阳轻轻浮动。从导读选择专栏，或去时光按章节翻阅。',
        TodayLayout.mini => '窗边的盆栽在风里轻摆。试着点点玻璃瓶、叶片和相框。',
        TodayLayout.sketch => '云朵慢慢漂过，小兔偶尔眨眼。翻到下一页，它会换个表情。',
        TodayLayout.loft => '小楼里有一盏明暗起伏的暖灯。轻点房间里的物件，可以写日记、回看时光或去树洞。',
      };
}
