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
        TodayLayout.garden => '每个记录日都有自己的花形和颜色。点花重读当天，累计写满 3 天后枝头也会开花。',
        TodayLayout.rings => '每多一个有记录的年份，就添一圈年轮。点年轮上的日期，重读那一天。',
        TodayLayout.quest => '累计记录 7 天升一级，不必连续。写下今天的日记，迎风的小旗会变成金色。',
        TodayLayout.shelf => '一个月装订成一册。记录的日子越多，书脊越宽，最多计入 28 天。',
        TodayLayout.metrics => '近七天的柱高随每天的篇数变化。点一根柱子，回看那天的记录。',
        TodayLayout.month => '圈注与圆点标出写过日记的日期。点选一天，就能展开当天的记录。',
        TodayLayout.reel => '放映机的光扫过底片，每格标着当天的篇数。横向拖动胶片，选一格重看那一天。',
        TodayLayout.tear => '翻到某一天，台历会告诉你当天写了几篇，下面就能读到原文。',
        TodayLayout.newspaper => '报头的日出纹样有细微的油墨明暗变化。有记录的日子计入期号，周年当天有特别标记。',
        TodayLayout.book => '书签轻轻摇动。今天写了多篇时，可以前后翻页，时光里还有章节目录。',
        TodayLayout.dashboard => '把常用模块拖到前面，调整栏宽。拾年会记住你排好的桌面。',
        TodayLayout.retro => '水光随波跳动，偶尔有小猫经过。年度目录可以按月查阅。打开文件看日记，去时光按月份找旧文件。',
        TodayLayout.study => '每个写过日记的月份装订成一册。点书脊重读那个月，或轻点台灯看光里的微尘。',
        TodayLayout.ink => '江上小舟随水远去。画角的「积墨」记下写过日记的天数，每满 365 天添一枚印记，最多十枚。',
        TodayLayout.glass => '大气泡在玻璃下舒展漂移，小气泡从底部升起。翻页时，水光仍在流动。',
        TodayLayout.board => '拖动图钉微调便签。今天最新一篇日记里的首张照片也会出现在墙上。',
        TodayLayout.cabinet => '点抽屉标签展开内容。想查旧记录，可以在时光里按月份翻找文件。',
        TodayLayout.soft => '云层交错飘过，浅色模式下露出太阳，深色模式下露出弯月。轻触浮雕开关，在日记、回忆和进度间切换。',
        TodayLayout.neon => '波形缓慢流动。调到回声频道，波峰的疏密也会改变。',
        TodayLayout.issue => '封面有飞鸟越过雪峰，河面闪着金光。从导读选择专栏，或去时光按章节翻阅。',
        TodayLayout.mini => '叶片随风摇摆，记录满 3 天开出第一朵花。试着点点玻璃瓶、叶片和相框。',
        TodayLayout.sketch => '云朵慢慢漂过，写满 3 天时小兔戴上围巾，7 天后还有帽子。翻到下一页，它会换个表情。',
        TodayLayout.loft => '小楼里有一盏明暗起伏的暖灯。轻点房间里的物件，可以写日记、回看时光或去树洞。',
      };
}
