# AI 队列执行与构建

Web 上的 AI 队列采用主线程异步调度 + 独立 Web Worker 计算。主线程只协调网络、IndexedDB 和进度通知；日记分段、本地摘要、本地向量、预计剩余时间的历史日志统计在 `ai_cpu_worker.dart` 中执行。历史向量扫描、分词与余弦计算使用另一个 Worker。存储读取链有 4ms 的协作让步预算，避免连续微任务占满浏览器事件循环。

继续/暂停是控制指令，按钮不等待整条队列结束。暂停阻止领取下一项任务；当前网络请求及任务收尾仍会完成。切换页面不会取消已经启动的执行器。关闭标签页、浏览器休眠后不保证继续执行，重新打开后从持久化队列恢复。

清理 AI 资料或恢复备份后，可在「AI 整理进度 → ⋯ → 重建整理队列」按当前日记和现有资料重新排队。它替换旧任务和进度记录，保留日记与已经生成的资料，完成后等待手动继续。只需补排漏掉的单篇日记时，使用同一菜单中的「补齐缺失日记」。

待整理日记和待重建的向量索引都按日记日期从早到晚显示与领取，同一天按日记创建顺序。多个线程可以提前准备后续日记的分段、摘要和向量，洞察和记忆仍按日记顺序生成。

日记移入回收站时会移除这篇的分析与向量任务。月度、年度总结按该周期剩余的日记整理；整个周期没有可整理的日记时，移除对应任务。生成中来源有变化时，作废旧请求的结果，再根据最新资料整理。

修改 `ai_cpu_tasks.dart`、`entry_summary_service.dart`、`local_embedding_service.dart`、相关数据模型后，先重新生成 Worker：

```powershell
dart run tool/build_ai_worker.dart
flutter build web --release
```

或者执行 `tool/build_web.ps1`，它依次执行这两个步骤。`assets/workers/ai_cpu_worker.js` 是由纯 Dart 源码生成的构建资产，禁止手工修改。Worker 加载或运行失败会返回可见错误，不会偷偷在 UI 线程执行整段重计算。

回归验证：

```powershell
flutter test test/ai_cpu_tasks_test.dart test/ai_queue_performance_test.dart test/ai_services_test.dart
dart compile js -O2 tool/verify_ai_cpu_worker.dart -o .dart_tool/verify_ai_cpu_worker.js
dart compile js -O2 tool/verify_diary_worker.dart -o .dart_tool/verify_diary_worker.js
node tool/verify_ai_queue_web.mjs
```

浏览器验证使用独立临时配置和独立本机地址，不读写用户正在使用的数据库。它检查 Worker 的计算一致性、故障恢复，并创建 387 项队列、8000 条历史日志和 128 条 1536 维向量，通过真实页面按钮执行继续/暂停/继续/暂停，同时检查主线程心跳与任务持久化进度。Windows 默认使用 Edge，可通过 `CHROME_EXECUTABLE` 指定浏览器。
