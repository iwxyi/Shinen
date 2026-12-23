# 本机 MCP 调试

MCP 让 Agent 从运行中的拾年读写数据。网页接入同一浏览器配置、同一网址的 IndexedDB，桌面版接入当前运行实例的数据。桥接进程只在本机中转请求，不另建日记库。

## 启动和配对

1. 运行 `python tool/shinen_mcp.py --port 8765 --origin http://127.0.0.1:8080`。更换端口时同时改下面两处。网页版地址若使用 `localhost`、其他端口或浏览器配置，使用打开拾年时的实际地址；`--origin` 只填协议、主机和端口。
2. 在拾年打开「设置 → 开发者模式 → MCP」，输入同一端口和桥接进程的 `Shinen pairing token`。配对后，在任意拾年页面都能调用，关闭这个标签页、锁定应用或关闭开发者模式会停止处理工具请求。允许修改默认关，需要时在配对前打开。
3. Agent 配置 **Streamable HTTP**，地址为 `http://127.0.0.1:8765/mcp`，请求头为 `Authorization: Bearer <MCP bearer token>`。Agent 应在配对成功后连接或重新列出工具。

例如 Codex 可以这样配置。环境变量内使用桥接进程的 MCP bearer token，由启动 Codex 的环境提供。

```toml
[mcp_servers.shinen]
url = "http://127.0.0.1:8765/mcp"
bearer_token_env_var = "SHINEN_MCP_TOKEN"
```

未指定 `--credentials` 时，桥接进程每次启动都会生成新令牌。监听地址固定为 127.0.0.1。网页桥接只接受指定来源，MCP 接口不接受网页 Origin。程序、浏览器和 Agent 需要在同一台机器上；Agent 在容器或远程设备中时，容器内的 127.0.0.1 指向它自己。

## 跨 Codex 会话使用

桥接进程可以在后台独立运行。带 `--credentials` 启动时，令牌保存在指定的本机用户目录文件中，同一路径重新启动可复用令牌。Codex 可把同一脚本配置为 stdio 客户端，让它连接已运行的桥接进程。例如在 Windows PowerShell 执行：

```powershell
$credentials = Join-Path $env:LOCALAPPDATA 'Shinen\Mcp\credentials.json'
codex mcp add shinen -- python C:\Projects\Shinen\tool\shinen_mcp.py --stdio --port 8765 --credentials $credentials
```

拾年会在本机安全存储中保存首次成功的配对和读写权限。使用同一浏览器配置及同一网址刷新或重新打开拾年，解锁后会自动连接。多个标签页并存时，一次只由一个标签页处理请求。关闭开发者模式或在 MCP 页面选择「断开并忘记配对」会清除凭据。

连接后可在 MCP 页面直接切换「允许修改数据」，无需断开或重新配对。Agent 可用 `page_open` 的 `mcp` 参数打开该页面。切换权限后，已缓存工具列表的 Agent 可重新获取 `tools/list`。

若本机桥接暂时无响应，拾年按 1 秒、5 秒、30 秒、3 分钟、15 分钟的间隔自动重连，之后每小时尝试一次。重连成功会重置等待时间。已配对页面的长轮询超时后先立即探测一次。页面恢复可见、解锁或网络恢复时，会提前唤醒正在等待的重连。网页配对期间会尝试持有共享 Web Lock，断开时释放。浏览器仍可挂起或丢弃页面。

本机进程能回应 `bridge_status` 时，检查 `state`。进程启动以来尚未见到页面为 `not_paired`，30 秒未收到轮询为 `poll_timeout`，刷新等待为 `reloading`，访问受限为 `access_unavailable`，显式关闭为 `disabled`。`lastPageState` 只反映最近一次轮询时的可见性，无法单凭 hidden 断定页面休眠。`lastRecoveredGapSeconds` 记录同一会话恢复前的最近一次超时跨度。离线期间不排队或重放写操作。
MCP 页面显示下次尝试时间，也可选择「立即重连」。

本地 Windows 调试环境可用任务计划程序配置两个当前用户登录时启动的任务。`Shinen MCP Bridge` 使用同一路径的 `--credentials` 启动桥接，`Shinen Web 8080` 启动本地网页服务。换 Codex 会话可复用同一套设置。浏览器页面关闭或应用锁定期间，工具会等到拾年重新打开并解锁后恢复可用。

部署新版后调用 `app_reload`，会刷新已配对的网页版。页面有未保存日记时会拒绝刷新。构建、发布和操作系统进程重启仍由本机部署流程执行。

## 工具

| 范围 | 工具 | 行为 |
| --- | --- | --- |
| 日记 | `diary_list`、`diary_get` | 分页列 ID、日期、标题和时间，按 ID 读取完整日记和已保存的分析 |
| 日记维护 | `diary_create`、`diary_update`、`diary_delete`、`diary_restore` | 新增、局部更新、移到回收站、恢复。更新和删除可用 `if_updated_at` 核对版本 |
| 日、月、年分析 | `analysis_list`、`analysis_get`、`analysis_put`、`analysis_delete`、`analysis_refresh`、`analysis_refresh_batch` | 读取、手动写入/替换、删除单条分析或加入重新生成队列。月使用 YYYY-MM，年使用 YYYY，日使用日记 ID |
| 用户画像 | `profile_get`、`profile_refresh` | 读取画像和任务状态、加入重新生成队列 |
| 导航和任务 | `page_open`、`queue_status`、`queue_get` | 打开指定页面、读取队列概况、单条任务、日志和进度 |
| 无人值守 | `bridge_status`、`queue_list`、`queue_wait`、`queue_retry`、`queue_ignore_diary`、`queue_cancel`、`queue_set_paused` | 检查配对、查看依赖、等待结果、重试或忽略任务、暂停或继续队列 |
| 诊断 | `diary_search`、`trash_list`、`analysis_verify`、`debug_trace_get`、`threads_list`、`thread_get` | 本地原文搜索、回收站查询、证据复核、模型诊断和查看线索档案 |
| 叙事抽样 | `narrative_sample_start`、`narrative_sample_get` | 启动单个日、月、年、画像或树洞样本，用 `run_id` 查询状态和证据回执 |
| 调用记录 | `bridge_history` | 每页 20 条，最近 7 天且最多 1000 条应用工具调用 |

单月重跑可通过 `analysis_refresh` 的可选 `correction` 传入用户补充。补充保存在目标月份，重跑前会与该月已有补充合并。同时传入 `first_passage_only: true` 时，如果该月日记及其他段落的证据未变，本次只重写首段。

`diary_list` 用 `nextOffset` 继续分页。遍历大量 ID 时设 `include_metadata: false` 可只读日期索引；`diary_get` 可设 `include_analysis: false` 单独读正文。`queue_status` 适合持续轮询，`queue_list` 适合分页查看依赖，`queue_get` 适合查阶段日志。使用 `queue_set_paused` 开始或暂停整理。

`queue_ignore_diary` 接收失败日记任务的 `id`，按日记版本保存忽略状态。`queue_wait` 对该任务返回 `ignored`，`queue_retry` 可取消忽略并重新排队。

`queue_status` 与 `queue_list` 返回忽略数量，`queue_list` 可用 `state: "ignored"` 筛选。日记列表、详情和搜索返回 `analysisIgnored` 与 `analysisQueueState`。`diary_list` 可用 `analysis_ignored` 筛选，关闭元数据时也可用。`analysis_get` 的月、年结果包含 `ignoredDiaries`。批量刷新返回被跳过的已忽略日记，单篇主动刷新可恢复整理。

日分析配对实验同样使用 `narrative_sample_start(kind=day)`。通过 `narrative_sample_get` 读回执。每次只跑一篇，不修改默认模型或正式结果。

- 目标 `fresh:YYYY-MM-DD[:模型ID]` 隔离试写一次，只给模型当篇全文，要求该日期唯一。可从下列同平台、同提供方模型中临时选择，不改默认配置。返回 `receipt.independent` 原稿、实际模型、原文输入摘要 `inputHash` 和提示摘要 `promptHash`，用于区分输入和写法的变化。按所选模型计费，不触发正式整理。
- 目标 `trial-models` 列出当前模型和同一官方平台、同一提供方的可选模型。自定义端点只用已配置模型。该查询不验证深度思考状态。
- 目标 `tone:YYYY-MM-DD` 固定日记和选句，比对两种接话方式。传 `day_quotes`，包含 `entry_id`、`corpus_revision` 和来自该篇的逐字原话数组 `quotes`，可沿用 feed 的选句。不传旧初稿。共两次写作调用，模型、原文与选句相同，只有口吻指令不同。按 `receipt.order` 顺序取 `receipt.readings`，遮住键名后评阅。用 `receipt.inputHash` 检查重复试验输入一致。该目标不执行正式精读、不写回。
- 目标 `feed:YYYY-MM-DD` 复用下方 `edit:` 的 `day_draft` 和版本检查。一次完整实验共调用 4 次。先由独立请求从本篇逐字选材，再随机顺序用同一模型配置和写作提示生成 `receipt.readings.source`（原文）、`quotes`（原文加选句）、`draft`（原文加旧初稿正文，不含标题）。请求失败时报告阶段和已收到的 JSON 对象数，不代表计费次数。选句不能逐字定位时终止该实验，不影响正式分析。回执另含 `quotes`、`order`、`model`、`inputHash`（原文和初稿）、`promptHash`（选材及写作提示）。同一输入重复运行时，仍需核对实际选句。仅用于隔离对照，不写回日记。
- 目标 `edit:YYYY-MM-DD` 比较两种精读。传入 `day_draft` 对象，包含前次隔离样本的 `corpus_revision`、本篇 `entry_id`、初稿 `title` 和 `analysis`。只用于仅依赖本篇原文的初稿。原文集合版本不符时中止。随机顺序调用两次，返回 `receipt.edits.current` 和 `receipt.edits.previous`。前者用正式精读提示，后者固定使用 26247e71eed6 的复核提示。两者独立读取同一份输入。旧回执的 `listening` 代表先找影响理解的原话再校对的实验。旧回执中的 `grounded` 为撤回无依据前提、保留有效对照，`local` 为只改局部。两者都只读本篇与初稿，不执行后续引文订正和保存。keep 对应原初稿，`inputHash` 用于确认输入一致。不要提交含个人日记的样本回执。
- 目标 `links:YYYY-MM-DD` 用同一份材料随机顺序生成两份日分析初稿。`receipt.split.combined` 为正式初稿提示，`links.day.connection` 记录模型选择的场景关系。single 表示单一场景，explicit 需给出连接两处的原话，parallel 仅表示读法上的对照。该标记只供实验核对，不写进正式档案，不用于拦截正文。
- 目标 `verbs:YYYY-MM-DD` 隔离比较同一篇日记的两份初稿。随机顺序各请求一次，`receipt.split.combined` 使用正式初稿提示，`verbs` 只增加保留原文动词与语气的说明。两者共用材料、模型和输出字段，均不精读或写回。
- 目标 `scope:YYYY-MM-DD` 用同一模型对照写作要求和历史材料。随机执行四次独立写作，`full` 沿用原有写作要求，`light` 允许平实表达，`solo` 只读本篇，`history` 另读早于本篇且可在原文核对的历史引文。无可核验旧引文时不发起请求。四份初稿位于 `receipt.split`，每份均包含 `day` 与 `ms`。`quoteCount` 是提供的旧引文数，不代表稿件引用数。用 `inputHash` 比较同一目标在多轮中的四组输入。该实验不写回正式队列和日分析。
- 目标 `split:YYYY-MM-DD` 只构造一次正式日分析上下文。随机顺序分别请求正式初稿和只含标题、正文、引文的写作稿。回执 `split.combined`、`split.writing` 各含原始 `day` 和请求毫秒数 `ms`。用 `inputHash` 比较重复试跑时输入是否一致。每次两次模型请求，不进入精读和正式存储。
- 目标 `cross:YYYY-MM-DD:写作模型ID:复核模型ID` 仅支持两个不同的同平台官方模型。每次写一稿，两位复核者独立接收相同原文、初稿和审查要求，互相看不到判断。共三次调用。`issues` 为写作模型自查，`secondIssues` 为另一模型复核。两者都无权改稿，`final` 保持原稿，不能视为通过验收。
- 目标 `trial:YYYY-MM-DD` 用当前配置，末尾可追加 `:模型ID` 选择目录中的同平台模型。目标日期必须只有一篇日记。读取本篇原文，写作和独立事实审查各调用一次，有可定位的异议时最多再调用一次作者订正。
- `receipt.trial` 保留 `draft`、`issues`、可选的 `revision`、最终试验稿 `final` 及各次请求耗时 `ms`。审查只提问题。订正稿若改变未授权文字、额外粘贴整篇原文或有重叠冲突，回执保留初稿和诊断。未被指出错误不等于稿件准确。实验稿包含私人信息。

日分析写作对照只在隔离抽样中启用。调用 `narrative_sample_start` 时使用 `kind=day`，目标日期需恰有一篇日记。

- `target=compare:YYYY-MM-DD` 读该篇原文，独立生成直接写和先选引文两稿。第三次调用随机排序后盲选，可弃选。回执 `comparison` 中的 `order` 对应评语顺序，`selected` 是模型选择，仍需对照原文复核。
- `target=scene:YYYY-MM-DD` 一次调用，先核对人物、动作、原话和差别，再写给本人。回执在 `comparison.scene`。
- 普通日期沿用正式生成流程。上述实验不加载画像或历史对照，不写入正式结果。对照稿仅用于调试，含私人内容，请勿直接分享。

`narrative_sample_start` 的结果保存在隔离样本里。需要只重生成并保存一个年份时，用 `year_refresh_saved_inputs` 指定 `year`，随后用返回的 `run_id` 调用 `narrative_sample_get`。该入口读取已有日记和月总结，并把年度结果写回时光页，不为缺少的日分析或月总结创建任务。

批量刷新显式传入 `day_ids`、`months`、`years` 和可选的 `profile: true`。返回 `batchId` 与各目标的任务 ID。日记最多 100 篇，月和年合计最多 24 项。同批重复目标会合并，等待中或运行中的任务可复用。`start: true` 会在队列允许时开始，手动暂停仍需通过 `queue_set_paused` 继续。

MCP 设置页底部可翻页查看调用记录。桥接使用 `--credentials` 时，历史保存在本机凭据目录中的 `history.sqlite3`。详情保存参数摘要、耗时、成功或失败和响应字段，正文、提问和令牌均省略。桥接状态与历史查询本身不计入应用调用记录。

月度细节对照使用 `kind=month`、`target=detail:2025-01`。隔离抽样后，用同一整份选材、同一个模型和返回格式再写两份初稿。current 沿用当前写作提示，detail 只追加一次删去关键细节的阅读提示。experiment 的 selection、selected_hash 和 order 用于核对输入和随机顺序。两份初稿不进入复核，不保存到正式总结。

月度回应对照使用 `kind=month`、`target=reply:2025-01`。在常规隔离抽样后再写三稿，沿用月度对照的输入限制。三次请求的模型、第一组场景、起点、输出预算和纯 body 结构一致。discovery 要求从细节中找出新理解，listening 允许只回应眼前的事，grounded 从作者明确表达的感受、困惑或做法出发，保留他人未说的动机空白。顺序随机，experiment 中保留 order、originals、selected_hash 和 elapsed_ms。三稿不经过终审，也不挂载证据。核对时以 originals 中第一处原文为主，不能将对话口吻当作虚构共同经历的依据。

月度独立挂载对照使用 `kind=month`、`target=attach:2025-01`。沿用月度对照的完整性与长度限制，常规隔离抽样之后额外调用模型三次。两稿只读同一组排在最前的当月场景，以第一处记录为焦点。随机顺序见 `experiment.order`。together 同时给出 body 和 refs，detached 只写 body。独立读者再给 detached 挂载原文，即使挂载失败也保留原稿。attachment.links 只接收能在正文中逐字定位的短语与有效场景编号，quote 取该场景完整原文，不使用模型抄写的引文，invalid_links 是被忽略的条数。unsupported 仅列读者指出且能在正文定位的存疑片段。逐字命中不证明含义、说话人或因果关系正确。elapsed_ms 分开记录三次请求耗时，selected_hash 对应两稿共用的这组输入。实验不改正式总结、队列或模型配置。

月度格式对照使用 `kind=month`、`target=shape:2025-01`。在常规隔离抽样后，复用同一份选材、同一模型、相同正文指令和输出预算，依次额外写两稿。仅 JSON 结构不同，`experiment.selected_simple` 先写整篇 body 再列 sources，`experiment.segmented` 按 paragraphs 同时写 text 和 refs。展示时后者以空行连接到 body，原始数组仍保留。两稿均为未复核的实验稿。选材摘要见 selected_hash。每种格式只跑一次，解读时需考虑随机波动和顺序影响。沿用 trial 的输入限制，不改正式数据。

月度单句对照使用 `kind=month`、`target=focus:2025-01`。在同一轮选材上额外调用一次当前模型，不跑其他对照。用 `experiment.focus` 对比选材后的初稿和终稿，`anchor_verified` 仅表示摘句能在标注的本月来源中逐字找到，不能证明解读成立。抽样和长度限制同下。

月度对照可用 `kind=month`、`target=trial:2025-01`。仅用于调试。正常抽样完成后，若走常规月度写作路径且完整的本月材料不超过 16000 个 UTF-16 单元，再做三次写作对照。回执 `experiment.full` 沿用正式写作提示，`experiment.simple` 采用简短提示。两者只读同一份本月全文，不带上期、不复核。按 `ids` 顺序从 D1 起对应全文输入。`selected_simple` 在正式选材上使用简短提示。可选 `trial:2025-01:模型ID` 额外调用一次同平台同供应商的另一模型，`alternate` 复用正式选材和写作提示，模型可用范围沿用日分析实验，不修改模型设置。对比 `month.editorial_trace.writing` 和 `month.brief` 查看正式路径修订效果。未进入对照时查看 `experiment.skipped`。实验稿均未核验，不能直接发布。普通月份目标不增加请求。

叙事抽样使用当前日记和线索的临时副本。`kind` 取 `day`、`month`、`year`、`profile` 或 `hollow`，`target` 分别填日期、月份、年份或问题，画像省略 `target`。启动需要可修改权限，因为可能消耗模型额度。`simulate_outage` 可用于模拟精读故障。`include_model_response` 可在验收时保留有限长度的模型原始响应。回执中的 `corpus_revision` 用于核对多次抽样是否采用同版日记。一次可运行一个样本，结果保留在当前拾年实例的内存里。

可用 `continue_from` 传入上次试跑的 `run_id`，复用副本里的日分析、线索和周期总结。核对旧备份时，`reference_memories` 可提交最多 48 组 `entry_id`、`version` 与可选的 `people`，版本单位为 UTC 微秒。程序只从同版本日记直接取证，并报告匹配的资料量。补录和生成结果仅留在当前抽样副本内。

以下仅用于旧版兼容回归，不属于当前画像验收，也不接入树洞。画像样本生成后，可继续使用该副本，以 `kind: verdict`、提案 ID 对应的 `target` 和 `verdict_note` 试跑一次「说重了」。回执包含裁决前的提案、裁决记录，以及再生成时找到的同一提案。此操作只修改抽样副本。

手动写入只接受正文，周期总结标为手动结果；AI 引文与线索不能由外部工具冒充。分析删除保留原文。刷新通过现有 AI 队列运行，遵循队列暂停状态和周期依赖。工具超时后先查结果或任务，避免重复提交写入。

创建日记时可用 `operation_id` 重试同一次请求。记录与请求内容一致时会返回已有日记；同一标识关联的日记已修改或移入回收站时会报冲突。其他写操作超时后先回查状态。调试追踪默认只返回元数据，只有显式请求 `include_payload` 才返回有限长度的模型输入输出。

Python 回归用 `python -m unittest discover -s tool -p test_shinen_mcp.py`，Flutter 工具分发用 `flutter test test/shinen_mcp_test.dart`。

协议参考 [MCP Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) 和 [MCP Tools](https://modelcontextprotocol.io/specification/2025-11-25/server/tools)。


### AI 队列诊断

轮询 `queue_status` 时同时检查 `counts` 和 `generationFailedIds`。后者列出队列已结束、月报或年报生成却失败的目标。快速整理也是一种已保存的结果。

调用只读的 `queue_diagnostics` 查看异常、快速整理、自动重试和受阻任务。可按 `batch_id` 限定批次，使用 `offset` 和 `limit` 翻页。返回的 `total`、`counts` 按整个筛选结果统计。已忽略的日记不要求处理。排查单项用 `queue_get` 加 `include_dependencies: true`。详情、列表、等待接口都提供 `diagnosis`，保留原来的队列状态字段。等待返回 completed 仍需查看 diagnosis.outcome。

- `generation_failed` 表示周期总结状态为失败。检查 error、httpStatus 和 publishedAt。fallback 表示阶段日志记录了本地快速整理。
- `failed` 表示队列本身失败，`retry_scheduled` 等到 nextRetryAt，`blocked` 先查 dependencyReason。
- 分类依据明确的 HTTP 状态码。500 只能说明服务报错，不能据此推断额度、模型或输入长度有问题。需要时用 debug_trace_get 检查响应长度，默认不取原文。
- recovery 仅提供候选工具和参数，不会主动调用。确认服务恢复、写入权限和用户允许的范围后才执行。队列失败用 queue_retry，已结束但生成失败的总结用 analysis_refresh。只重跑年度且不触发月总结时，使用 year_refresh_saved_inputs。不要通过重试恢复用户主动忽略的日记。

MCP 提供查询和操作接口。持续监控需要调用端轮询或安排定时任务。只读模式可以诊断，不能执行修复。

### 按类别清空分析

先执行 `queue_set_paused(paused=true)`，确认正在执行的任务已结束。写入模式下调用 `analysis_clear`，例如 `{"kinds":["day","month","year","profile"],"confirm":true}`。只允许这四类，按所选类别清空全部结果和对应队列任务，保留忽略标记、日记原文、用户修正与设置。单条删除仍用 `analysis_delete`。清空后保持暂停，按需用 `analysis_refresh_batch` 分批指定目标，再恢复队列。仅需重算时可直接批量刷新。
