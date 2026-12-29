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
| AI 登录诊断 | `ai_session_status` | 只读本地状态，不请求模型、不刷新令牌。官方服务返回 missing、valid 或 expired，can_refresh 仅表示本地有刷新凭据，不能证明服务器可用。官方账号的 account_endpoint 仅区分 default_local（默认 localhost:8888）、custom_loopback（自定义回环地址）、custom_other（其他地址）与 invalid（地址格式错误）。不返回地址、凭据，也不探测可达性。自定义 AI 服务返回 not_required，不代表已配好 API。 |
| 调用记录 | `bridge_history` | 每页 20 条，最近 7 天且最多 1000 条应用工具调用 |

单月重跑可通过 `analysis_refresh` 的可选 `correction` 传入用户补充。补充保存在目标月份，重跑前会与该月已有补充合并。同时传入 `first_passage_only: true` 时，如果该月日记及其他段落的证据未变，本次只重写首段。

`diary_list` 用 `nextOffset` 继续分页。遍历大量 ID 时设 `include_metadata: false` 可只读日期索引。`diary_get` 可设 `include_analysis: false` 单独读正文。`queue_status` 适合持续轮询，`queue_list` 适合分页查看依赖，`queue_get` 适合查阶段日志。使用 `queue_set_paused` 开始或暂停整理。

`queue_status` 在后台读取快照。每个页面连接同时只处理一次快照查询。上一条还没回执时，新查询会提示稍后再试，仍可通过 `get_state` 检查连接。这个提示不能用来判断整理任务失败。

`queue_ignore_diary` 接收失败日记任务的 `id`，按日记版本保存忽略状态。`queue_wait` 对该任务返回 `ignored`，`queue_retry` 可取消忽略并重新排队。

`queue_status` 与 `queue_list` 返回忽略数量，`queue_list` 可用 `state: "ignored"` 筛选。日记列表、详情和搜索返回 `analysisIgnored` 与 `analysisQueueState`。`diary_list` 可用 `analysis_ignored` 筛选，关闭元数据时也可用。`analysis_get` 的月、年结果包含 `ignoredDiaries`。批量刷新返回被跳过的已忽略日记，单篇主动刷新可恢复整理。

画像隔离抽样开启 `include_model_response` 后，若规划实际发起回查，`receipt.profile_selection` 按有效检索组记录匹配段数 matched_paragraphs、去重后段数 distinct_paragraphs、入选段所在日记 ID 列表 selected 和可选的反例来源 counter。同一篇有多个入选段时 ID 会重复。这里只是回查候选，线索目录和最终正文的实际引用需另外核对。

画像配对实验使用 `narrative_sample_start(kind=profile, target="compare-pairs", include_model_response=true)`。在同一次选材上随机排序两次写作，额外消耗一次写作调用。回执 `pair_trial` 提供原段目录、配对建议和两份未经修复的初稿。paired 保留建议，free 去掉整行建议。两组仍共享线索索引。没有可对照的组合时跳过第二次调用，没有线索目录时沿用普通抽样。回执含日记原文，仅在隔离调试时开启。

画像选材范围对照使用 `narrative_sample_start(kind=profile, target="compare-scope", include_model_response=true)`。从隔离初稿中取引用编号最多的一组叙事及第一组单出处叙事。每组以随机顺序回放，最多增加六次写作调用。各次选择编号相同，full 能读全部原段，selected 只能读选中原段。direct 用与 selected 逐字相同的输入，换成从原文中寻找容易被误读的细节。若选中全部原段则跳过 full。各组都看不到初稿、线索标签和档案结论。`scope_trial` 含原文、组别及未经校验的输出，仅作对照，不写回画像。无有效组合时检查 skipped、groups 或 error。

画像目录对照使用 `narrative_sample_start(kind=profile, target="compare-index", include_model_response=true)`。同一次选材随机次序生成两份初稿，额外调用一次写作。查看 `pair_trial` 中的 indexed 与 lean，二者的原段、顺序、日期和写作要求相同。lean 不展示线索名称与分组、版本号和记录时间戳。保留 shared_before，same_scene_refs 中每个出处保留编号、日记 ID、日期与阶段。旧回执的重复出处仅有编号。indexed_chars、lean_chars 是输入字符长度，不等于模型计费量。回执含原文，仅供隔离调试。

固定画像出处用 `kind=profile`、`target=fixed-scenes`、`include_model_response=true`。传入 `profile_sources`，包含上次隔离回执的 `corpus_revision` 和 `sources` 数组。每条只取上次提案证据的 `entry_id` 与 `quote`，一次一至八处。版本不符或任一引文不能在指定日记逐字定位时不发起写作。能确定所在原段时一并提供上下文，完全相同的原段只用一次。先比较 `receipt.experiment.inputHash`，再按 `order` 盲读两份 JSON 字符串。当前 unindexed 直接写画像，guided 额外看到独立读者根据同一组原段给出的阅读题、答案和引文（reading）。两位写作者的系统提示相同。旧回执中的 close 让模型用两三句谈原话的分量。旧回执中的 perspective 在画像任务中区分读者的理解与当事人的感受，difference 改为回答具体差别。两组看到的日期与原段顺序相同，只交正文。旧回执的 plain 读带编号的原段并返回出处和正文。inputHash 始终按带编号的规范材料计算，比较的是选材。旧回执的 reread 从一句改变理解的原话写起，distinguish 先区分猜测、确认和未知。三次调用都不读旧稿、规划和目录，不写正式画像。回执有私人原文，勿提交。

同一入口可在 `profile_sources.draft` 传入单条画像原稿（最多 6000 个 UTF-16 单元），切换到逐条核对。只传该项的出处。模型看不到其他画像、日记其余段落或上一轮的解释。第一次只列疑点，非空才让写作者对照出处订正。回执 `experiment` 保留 sources、draft、issues、revised。编号按本次原段顺序重排，inputHash 只比较材料。核对意见也可能出错，须独立回读原段。两种模式均不回写。

日分析配对实验同样使用 `narrative_sample_start(kind=day)`。通过 `narrative_sample_get` 读回执。每次只跑一篇，不修改默认模型或正式结果。

- 目标 `fresh:YYYY-MM-DD[:模型ID]` 隔离试写一次，只给模型当篇全文，要求该日期唯一。可从下列同平台、同提供方模型中临时选择，不改默认配置。返回 `receipt.independent` 原稿、实际模型、原文输入摘要 `inputHash` 和提示摘要 `promptHash`，用于区分输入和写法的变化。按所选模型计费，不触发正式整理。
- 目标 `turn:YYYY-MM-DD[:模型ID]` 在同一篇原文上独立试写两次。调用顺序随机，`control` 沿用 fresh 提示，`plain` 仅去掉说话人、对象及时点的引导（旧回执去掉的是回读转折引导）。两组的 `inputHash` 须相同，`promptHash` 须不同。评读时隐藏组名和调用顺序，先对原文记录有无误读、留下了哪处发现，再揭晓组别。不走精读、历史召回或正式保存。
- 目标 `concise:YYYY-MM-DD[:模型ID]` 同样生成两份独立初稿，`control` 仍是 fresh，`plain` 将写作要求整体缩短。两组返回相同的正文、标题、原话字段。这里只能比较整套写法，不能将差异归因于其中一个字句。
- 目标 `roles:YYYY-MM-DD[:模型ID]` 同样只读当篇。实验组 `plain` 在一次输出里先给 `independent.sources`（原话和保留人物、动作、对象的事实），再写正文。先隐去组名只读正文，再对照原文分别检查事实和成稿，区分读错、转述改错和选材遗漏。模型给出的事实摘要不作新证据，不存入线索。
- 目标 `trial-models` 列出当前模型和同一官方平台、同一提供方的可选模型。自定义端点只用已配置模型。该查询不验证深度思考状态。
- 目标 `tone:YYYY-MM-DD` 固定日记和选句，比对两种接话方式。传 `day_quotes`，包含 `entry_id`、`corpus_revision` 和来自该篇的逐字原话数组 `quotes`，可沿用 feed 的选句。不传旧初稿。共两次写作调用，模型、原文与选句相同，仅改变写前考虑的一个问题。`reply` 直接接话，`reread` 先考虑后文是否改变读者对前文的理解。旧回执 `current` 与 `beside` 是不同的口吻实验，不混合统计。按 `receipt.order` 顺序取 `receipt.readings`，遮住键名后评阅。用 `receipt.inputHash` 检查重复试验输入一致。该目标不执行正式精读、不写回。
- 目标 `feed:YYYY-MM-DD` 复用下方 `edit:` 的 `day_draft` 和版本检查。一次完整实验共调用 4 次。先由独立请求从本篇逐字选材，再随机顺序用同一模型配置和写作提示生成 `receipt.readings.source`（原文）、`quotes`（原文加选句）、`draft`（原文加旧初稿正文，不含标题）。请求失败时报告阶段和已收到的 JSON 对象数，不代表计费次数。选句不能逐字定位时终止该实验，不影响正式分析。回执另含 `quotes`、`order`、`model`、`inputHash`（原文和初稿）、`promptHash`（选材及写作提示）。同一输入重复运行时，仍需核对实际选句。仅用于隔离对照，不写回日记。
- 目标 `edit:YYYY-MM-DD` 比较两种精读。传入 `day_draft` 对象，包含前次隔离样本的 `corpus_revision`、本篇 `entry_id`、初稿 `title` 和 `analysis`。只用于仅依赖本篇原文的初稿。原文集合版本不符时中止。随机顺序调用两次，返回 `receipt.edits.current` 和 `receipt.edits.whole`。current 用正式精读提示逐句配对，whole 先辨认整篇是谁在说话，只列有问题的句子。两组共用同一份原文、初稿和人称说明。旧回执中的 narrator 额外提醒回话中引号外的“我”没有亲历这些事。旧版本只替换末尾关于回话对象的提示。旧回执的 `changes` 用模型交回的短句逐处替换，`applied` 只代表成功定位的数量。旧回执的 `direct` 直接交整稿。旧回执的 `previous` 使用 26247e71eed6 的复核提示。两者独立读取同一份输入。旧回执的 `listening` 代表先找影响理解的原话再校对的实验。旧回执中的 `grounded` 为撤回无依据前提、保留有效对照，`local` 为只改局部。两者都只读本篇与初稿，不执行后续引文订正和保存。keep 对应原初稿，`inputHash` 用于确认输入一致。不要提交含个人日记的样本回执。
- 目标 `quot:YYYY-MM-DD` 复用 `day_draft`，analysis 传订正前的正文。仅供没有历史引文的单篇隔离对照。按原文逐字找未匹配引文，不模拟精读的概括标记或停顿豁免。没有疑点则跳过。否则按随机顺序各调用一次，`full` 沿用旧版整稿订正，`local` 只交回首末疑点所在句之间的连续原稿范围。两组均读完整日记。回执用 `inputHash` 确认原文与底稿一致，`unverified` 列出疑点。两份输出保留未核验结果，供检查新增错误，均不写入正式数据。
- 目标 `fact:YYYY-MM-DD` 复用相同的 `day_draft`。只对照 `inputHash` 相同的 edit 回执。第一次调用只核对事实，返回 `errors`，校对者的正文即使存在也不采用。清单为空时返回 `decision=keep`。有问题时再由写作者读取完整原文、同一初稿和清单，返回 `decision=revise`、`reading` 和可选的 `title`。两次调用使用同一模型配置。单独检查漏报、误报、写作者有没有解决原问题、原有读法是否保留。仅供隔离实验，不写正式数据。
- 目标 `links:YYYY-MM-DD` 用同一份材料随机顺序生成两份日分析初稿。`receipt.split.combined` 为正式初稿提示，`links.day.connection` 记录模型选择的场景关系。single 表示单一场景，explicit 需给出连接两处的原话，parallel 仅表示读法上的对照。该标记只供实验核对，不写进正式档案，不用于拦截正文。
- 目标 `verbs:YYYY-MM-DD` 隔离比较同一篇日记的两份初稿。随机顺序各请求一次，`receipt.split.combined` 使用正式初稿提示，`verbs` 只增加保留原文动词与语气的说明。两者共用材料、模型和输出字段，均不精读或写回。
- 目标 `scope:YYYY-MM-DD` 用同一模型对照写作要求和历史材料。随机执行四次独立写作，`full` 沿用原有写作要求，`light` 允许平实表达，`solo` 只读本篇，`history` 另读早于本篇且可在原文核对的历史引文。无可核验旧引文时不发起请求。四份初稿位于 `receipt.split`，每份均包含 `day` 与 `ms`。`quoteCount` 是提供的旧引文数，不代表稿件引用数。用 `inputHash` 比较同一目标在多轮中的四组输入。该实验不写回正式队列和日分析。
- 目标 `split:YYYY-MM-DD` 只构造一次正式日分析上下文。随机顺序分别请求正式初稿和只含标题、正文、引文的写作稿。回执 `split.combined`、`split.writing` 各含原始 `day` 和请求毫秒数 `ms`。用 `inputHash` 比较重复试跑时输入是否一致。每次两次模型请求，不进入精读和正式存储。
- 目标 `letter:YYYY-MM-DD` 对同一份检索结果随机试写两次。比较正式初稿 `combined` 与 `letter`。后者把输出约定、关怀规则和简短回话要求放进系统消息，用户消息保留原文和实际可用的背景，日记排在最后。两份均需输出完整归档字段。回执提供每份的 `systemChars`、`userChars`（UTF-16 长度，不是计费 token）、原始日分析和耗时。该实验同时改变指令长度和位置，只能比较整体效果。不精读、不写回。
- 目标 `distinction:YYYY-MM-DD` 在同一份材料上对照 `letter` 和 `distinction`。仅替换写作任务，后一组从原文容易混淆的细节起笔。两次写作，随机顺序，不精读、不写回。读取 `receipt.split` 中两组的 `day.analysis`。
- 目标 `surroundings:YYYY-MM-DD[:模型ID]` 隔离测试其他段落对写作的影响。先由模型从本篇正文选出关键短句和必要段号，再随机顺序对照全文正文段落与所选完整段落。两组使用相同选句、提示与模型，均不传标题、历史或初稿。最多三次调用，不写回。选句无法在指定段找到、段号无效或选中全文时，实验停止，不影响正式结果。按 `receipt.order` 隐去组名读 `readings`，再核对 `picks` 与原文。只测选中内容写得如何，不能用来证明覆盖整篇。
- 目标 `cross:YYYY-MM-DD:写作模型ID:复核模型ID` 仅支持两个不同的同平台官方模型。每次写一稿，两位复核者独立接收相同原文、初稿和审查要求，互相看不到判断。共三次调用。`issues` 为写作模型自查，`secondIssues` 为另一模型复核。两者都无权改稿，`final` 保持原稿，不能视为通过验收。
- 目标 `trial:YYYY-MM-DD` 用当前配置，末尾可追加 `:模型ID` 选择目录中的同平台模型。目标日期必须只有一篇日记。读取本篇原文，写作和独立事实审查各调用一次，有可定位的异议时最多再调用一次作者订正。
- `receipt.trial` 保留 `draft`、`issues`、可选的 `revision`、最终试验稿 `final` 及各次请求耗时 `ms`。审查只提问题。订正稿若改变未授权文字、额外粘贴整篇原文或有重叠冲突，回执保留初稿和诊断。未被指出错误不等于稿件准确。实验稿包含私人信息。

日分析写作对照只在隔离抽样中启用。调用 `narrative_sample_start` 时使用 `kind=day`，目标日期需恰有一篇日记。

- `target=compare:YYYY-MM-DD` 读该篇原文，独立生成直接写和先选引文两稿。第三次调用随机排序后盲选，可弃选。回执 `comparison` 中的 `order` 对应评语顺序，`selected` 是模型选择，仍需对照原文复核。
- `target=scene:YYYY-MM-DD` 一次调用，先核对人物、动作、原话和差别，再写给本人。回执在 `comparison.scene`。
- 普通日期沿用正式生成流程。上述实验不加载画像或历史对照，不写入正式结果。对照稿仅用于调试，含私人内容，请勿直接分享。

`narrative_sample_start` 的结果保存在隔离样本里。需要只重生成并保存一个年份时，用 `year_refresh_saved_inputs` 指定 `year`，随后用返回的 `run_id` 调用 `narrative_sample_get`。该入口读取已有日记和月总结，并把年度结果写回时光页，不为缺少的日分析或月总结创建任务。

年度初稿对照用 `narrative_sample_start` 的 `kind=year` 和 `target=reading:2025`。额外请求一次选材、至多两次写作。current 保持常规流程。选材使用 input.pages 的去重候选，不代表全年所有日记。nearby 的每一行是同一称呼出现过的候选编号，来自年末可见关系的原字匹配，不证明身份或关系。遇到只出现于两个候选片段的称呼，最多挑 12 对，额外一次请求独立读两页。pair_trial.refs 与 answer 逐对核查谁说了什么、所指是否一致、合读多看出了什么。只有两边引文各自在原文中、模型认为指同一个人并给出具体差别时，两组才把这对原段一起纳入可读范围。selected 和 linked 读相同的材料，只有 linked 多看到 read_along 中的编号对。编号对只提示翻页，不提供身份推断或解释。该判断只供抽样，不合并人物，不写档案，作者看不到判断，也不强制引用。两组共用一次选材，回执见 selected_refs。作者只读各自的原段，按 subset 和 linked_subset 回查。写作顺序随机，提示、时期和原相对顺序相同，不提供分组、索引、划线或编辑意见。选材为空或全选时跳过这两组，没有可供对读的编号对时略过 linked。旧版 all 表示读全部候选。只有 current 进入隔离复核，audit_batches 保存分组事实核对的实际输入。先隐去组名读初稿，再按 refs 核对文中两处的联系是否成立。旧回执中的 marked 和 originals 是划线实验，不能与本轮直接比较。无适用构思时返回 skipped。回执包含私人原文。

若 current 实际使用年度原页写作，`experiment.writer_pages` 保留这次请求里的原段、局部编号和重点。用它核对 `year.editorial_trace.outline.arc` 里选中的原话是否送达，再对照 `experiment.current` 的引用与成稿。不要把 `input.pages` 或 `selected_refs` 当作 current 的实际输入。各阶段的编号仅在各自请求内有效，跨阶段对照需回到原段。

批量刷新显式传入 `day_ids`、`months`、`years` 和可选的 `profile: true`。返回 `batchId` 与各目标的任务 ID。日记最多 100 篇，月和年合计最多 24 项。同批重复目标会合并，等待中或运行中的任务可复用。`start: true` 会在队列允许时开始，手动暂停仍需通过 `queue_set_paused` 继续。

MCP 设置页底部可翻页查看调用记录。桥接使用 `--credentials` 时，历史保存在本机凭据目录中的 `history.sqlite3`。详情保存参数摘要、耗时、成功或失败和响应字段，正文、提问和令牌均省略。桥接状态与历史查询本身不计入应用调用记录。

隔离样本运行时，`narrative_sample_get` 的 `stage` 依次标示范围检查 `scope`、副本准备 `snapshot`、日记读取 `diaries`、记忆读取 `memories`、档案整理 `threads` 和生成 `generation`。完成后移除，失败时保留最后阶段。阶段本身无法证明模型已开始响应。页面处于后台时用同一编号轮询，避免重复调用。

月、年实跑若周期状态为 failed，外层也返回 failed，error 保留原始原因，receipt 仍可检查降级内容。旧客户端可能返回 completed，验收前同时核对周期 status 和 generator。主动指定 simulate_outage 的实验允许成功返回本地摘要，不能计入 AI 成稿。

官方 AI 新建隔离副本时，若已有会话续期失败，可从运行顶层的 auth_refresh_failure 区分 network、http_状态码、rejected 和 invalid_response。该字段不含响应正文。网络或服务异常优先排查连通性，不能从“请先登录”直接推断凭据已失效。副本只拿短期访问令牌，登录恢复后应新建样本，避免继续使用过期副本。

双段事实核对用 `batch:YYYY-MM` 或 `batch:YYYY`。period_draft 的 text 和 second 分别传未修改的两段初稿，sources 依次放两段各自引用的完整自然段，first_count 为第一段使用的原段数。合计最多 20 段，两边均须有来源。corpus_revision 沿用原回执。两组随机先后读取相同的来源与上下文，context 一次列出问题，paired 先逐段摘录再逐段报告。experiment 中的 *_error 表示该组未完成，不能当作零问题。实验不调用写作或修订，不改正式数据。

月度分组对照使用 `kind=month`、`target=grouping:2025-01`。在常规隔离试读之后，用同一模型、写作提示和输出预算随机排序再写两稿。`current` 保留选材分组，`flat` 将全部原文放入一组，编号、标记、顺序和前情不变。两组输入相同就跳过，不额外调用模型。核对 `experiment.selection`、`order`、`selected_hash`、`flat_hash` 后比较两份初稿，不能拿复核后的正文代替对照稿。单次差异也可能来自模型采样波动。

月度划线对照用 `marks:YYYY-MM`。在同一次抽样内，current 保留构思给原段加的 highlights，plain 只移除这些划线，保持原文、顺序、来源、分组、前情、模型和提示不变。没有划线时跳过额外写作。回执包含 selection、selected_hash、plain_hash 和随机调用顺序 order。initial_paragraphs 供估计同提示两次写作的波动。不同次抽样重新选材，不能把跨次差异归给划线。

月度原篇对照使用 `kind=month`、`target=pages:YYYY-MM`。不传 period_draft 时使用隔离月总结实际选材，传入时沿用 fresh 的固定原段和版本校验。current 沿用原组与顺序，pages 按原篇分别成组，篇间按首次选中顺序，篇内按原文顺序。无法唯一定位的段落单独成组。原编号、引文提示、前情和写作提示均保留。两次写作顺序随机，输入相同则跳过。检查 experiment.pages_input 和原始 selection（固定原段时为 input），先盲读正文，再核对原段与引用编号。

年度固定原段对照使用 `kind=year`、`target=pages:YYYY`，须传入与 `fresh` 相同的 `period_draft`。两组都看不到旧稿，使用相同的年度写作提示和原文。pages 组只调整原段阅读顺序，保留编号。若某段至少来自两篇日记，每个副本前后两个非空段内都有同一个候选段，且配对没有歧义，尝试把两段放在一起。采用更多原篇里的段序，平票时沿用输入顺序。不能据此推断事件先后或代词归属。顺序未变时不调用模型。对照 experiment.input 和 pages_input，检查两处是否都挂了原文、是否读对谁做了什么。只用于隔离试验，不写入总结。

年度原页阅读对照使用 `kind=year`、`target=focus:YYYY`。按 `fresh` 提供 `period_draft`，其中 text 仅作兼容占位，不进入作者请求。两组使用同一份已逐段回查的 `experiment.input.pages` 和编号，随机请求顺序见 `experiment.order`。current 使用常规年度原页写作提示。focus 在相同提示前说明选材顺序和跨片段接续的区别。inputHash、promptHash、focusPromptHash 分别对应输入和两种提示。试验提示摘要以 8f83bff71 开头的版本只改这一个变量，c97908286a 是直接谈生活的版本，无摘要的旧版要求试写约百字。逐段核对原话、说话人和解释，再判断另一页是否改变了这句话的含义。对照只读固定选段，不选材、不复核、不写回。

用 `python tool/narrative_quality.py inspect-focus receipt.json report.json` 离线查看 focus 回执。每组按段列出缺少编号、未知编号数、可能露出编号、全部引号内容的位置和长度，以及能否在本段所挂原页定位。短词也列入，引用其他页不能冒充已挂。报告不输出正文，不评价作者理解，不设通过门槛。缺组或无正文要回查原始请求。

月度阅读对照使用 `kind=month`、`target=reading:2025-01`。`current` 和 `personal` 用相同的选材、分组、出处、输出格式和预算。12 月 28 日取舍试验只更换开头的阅读任务，后者请作者写透读后仍惦记的事。两稿从人称与场景约束开始的提示完全一致。旧版 personal 使用更短的人称约束，跨版本比较先核对 `writer_hash`、`personal_hash`。按 `experiment.order` 先隐藏组名评读，再回看 `selection`，逐项核对舍弃的材料是否会改变理解。两稿均为初稿，不参与保存或后续分析。

月年修订对照用 `kind=month` 配 `target=revision:2026-11` 或 `kind=year` 配 `target=revision:2026`。仅在隔离样本首次调用作者修订时增加一次调用。两稿共享原文、初稿、修订范围、标出的问题原句和生成参数。随机调用顺序见 `receipt.experiment.order`。先隐去组名读两稿，再看 `full`（含审稿理由、建议）与 `located`（去掉 issue 和 suggestion）。常规组继续走原有对读，实验组不参与选稿。未调用作者时返回 `skipped`，实验组调用失败记录 `trial_error`。返回材料含原文，按私人数据处理。

固定原段重放用 `target=replay:2025-03` 或 `replay:2025`，另传 `period_draft`。从旧回执取 `corpus_revision`、同一个初稿段落的 `text` 和按该段 refs 顺序取出的原文字符串数组 `sources`（最多 20 个本期完整自然段）。原文集合版本变更、跨期、截句或转述都会在调用模型前拒绝。本次不再选材和起草。随机运行两组，`full` 沿用分组核对、整篇终审和按需修订，未修改就返回初稿，`direct` 一次直接读取相同原文与初稿，不接收审稿意见。比较两份正文、`issues` 与 `check`，两组都不发表，不回写。

`experiment.directPromptHash` 标识本次 direct 组使用的提示。跨版本对照先确认 draft 与 originals 一致，单独读 direct，再看 direct_selected。只有 direct_error 时该组无有效结果。direct_keep 是模型自行摘出的初稿原字，未逐字保留时仍需人工对照意思。

两组有改动时各增加一次独立成稿对读。先看 `full_selected`、`direct_selected`，再对照 `full`、`direct` 两份候选稿。对应的 `*_comparison` 保存选择依据，空数组可能表示未改稿或对读未完成，不能当作通过。这里只模拟单段的编辑选择，不含正式保存时的用户限定和版本检查。`direct_keep` 仅记录作者从初稿逐字摘出的读法，`direct_retained` 仅表示它是否原样出现在直接修订稿中。两项缺省表示没有可定位的摘句。不要把保留原句当成质量分数。

直接校对遇到请求异常、无效 JSON 或缺少正文时，保留独立组结果，失败组仅记 `direct_error`（其他对照同理用 `ordered_error`、`independent_error`）。样本完成只表示运行结束，缺组时不得计算两稿优劣，也不要用初稿填补缺组。

将上述前缀改为 `blind:` 可检验先读原文的影响。首次调用只传 originals，完全不含初稿。只把能在对应段落逐字定位的引文与随附阅读笔记放入 `reading`，其中的理解仍可能有误。没有可定位引文就停止对照。随后随机顺序调用两次相同校对提示，`direct` 读原文和初稿，`independent` 多读这一份笔记。检查 `check`、`independent_check` 和两份正文，分别核对笔记是否正确、成稿是否采用。

`ordered:` 沿用同一份固定初稿和原段，不生成笔记。两次调用共用直接校对提示，`direct` 按选材顺序读，`ordered` 按篇号分组并还原同篇段序。观察 `by_diary` 中的分组与原文是否一致。无法唯一定位的段落各自独立。

固定成稿的事实复核对照使用 `audit:YYYY-MM` 或 `audit:YYYY`。period_draft 提供一段未人工改动的机器稿、对应原段及 corpus_revision。默认两组都复用整篇终审提示。current 输入原段，lines_review 将同一段按句呈现，保留引语、标点与换行。experiment.lines 拼回后与原段逐字相同。

`"comparison":"question"` 用两次独立请求测旧稿对回答的影响。两位回答者使用相同提示、原段和固定的开放问题，随机顺序调用。仅 with_draft 多看一份初稿，without_draft 看不到。experiment 返回 question、两份回答、order、promptHash 和各自的 *_error。遮住组名评读，旧稿里的好句与错误都应对照检查。问题只用于实验，不是用户反馈，不写进树洞或总结。旧构建 cdd1fbd2192e 先用模型生成问题，多一次请求，比较时同时核对 question 和 promptHash。

`"comparison":"reader"` 用两次请求检查成稿会给读者留下什么印象。第一位只看到 draft。第二位只看到 originals 和最多六条 impressions，逐条返回 checks。先检查印象本身是否忠实于成稿，再看原文能否支持该印象。unchecked 列出没有唯一有效状态的下标，空数组只表示核对项齐全。没有印象时返回 skipped，第二次调用失败时保留印象和 check_error。全程不改稿、不写入正式队列。

若 period_draft 增加 `"comparison":"details"`，两组收到相同的连续正文，current 使用正式终审提示，details 独立核对跨场景的先后、人物和事件接续。experiment.links 是试验组读到的连接和对应日期，另看 details 中实际报告的疑点。旧构建 881a6085f8f6 的 details 只核对一般细节，不返回 links。experiment.order 为随机顺序，两个结果分别为问题数组，请求失败记在相应的 *_error。旧稿作为核对对象发给两组，不触发写作或修改。该实验只比较诊断，未执行年总结额外的分批核对。

同一 audit 入口使用 `"comparison":"revision"` 可回放写作修订。checks 从先前复核意见取 1 至 12 条，每条含初稿连续原句 claim 和疑点 issue。可选 changed 必须在 claim 内。full 使用通用修订提示，paired 使用无用户限定的单段短回顾提示，收到同一份材料，区分当时发生的事和今天重读的感受。pairedPromptHash 用于核对实验版本。若疑点中既有独立的「」直引失配又有其他意见，literal 只传前者，复用 full 提示。同一段随机顺序独立调用两或三次，返回原始 edits 数组，空数组表示未改。实验不运行对读或保存，不把两份稿件拼在一起。

固定初稿和修订稿的取舍对照使用 `judge:YYYY-MM` 或 `judge:YYYY`。在同一 period_draft 中用 text、after 分别传入同一段未经人工修改的两版文字，sources 传入本期原段，corpus_revision 沿用原回执。checks 为 1 至 12 条原诊断，每条含 claim 和 issue，claim 必须能在初稿中逐字定位。informed 组看到原诊断，reader 组先从读者角度检查改稿，不看原诊断。两组用同一对原稿和来源，运行顺序随机，不调用写作，不入正式队列。查看 experiment 下各组的 accepted 和 reasons，编号 0 代表测试段，缺失有效意见记录为对应的 *_error，不能当作拒绝修订。

audit 的 `"comparison":"referents"` 沿用 revision 的输入，仅比较 full 和 referents 两次修订。两次请求收到逐字相同的原文、初稿与意见。referents 要求回查代词及各段所指是否相同。回执含 referentsPromptHash。该提示只供实验。

`fresh:YYYY-MM` 或 `fresh:YYYY` 沿用 period_draft 输入以定位同一批原段。旧稿不发给作者。两次请求共用 experiment.input，随机顺序。current 使用常规月度或短年记写作提示。close 在 ends 里分别摘出 quote 和它所说的对象 about，正文只聊一个值得说的差别。experiment.end_matches 与 ends 同序，每项列出能逐字找到该 quote 的所有原段下标，从 0 开始。空列表表示未找到可用原话，多项表示不能仅靠这句区分来源。它不验证 about 是否读对，也不会改动正文。先遮住组名读正文，再和原段核对。用 closePromptHash 区别旧实验，旧版 785b1d163b02 的 ends 是字符串数组。

从构建 8c80c454cf68 起，close 先在 about 里用姓名或“作者”复述原句，再用 caution 记录容易多推断的一步。三者在一次响应中依序生成。先单看正文，再核对 about 是否读准，最后看正文是否犯了 caution 已经指出的错误。caution 只供实验，不用作判分、改稿或用户提示。

inputHash、promptHash、closePromptHash 分别对应实际输入和两套提示的 SHA-256。交换 sources 顺序再测时，核对输入中的编号和日期是否跟随原段。各组独立返回结果或 error。只评这些原段的初稿，不运行整篇复核。

在 `fresh:YYYY` 或 `fresh:YYYY-MM` 的 period_draft 中传 `"comparison":"provenance"` 和两个不同的完整原段。两组共用写作提示。provenance 组多看本期只含前段、只含后段、同时含两段的日记篇数。只按当前样本内的完整行匹配，同一篇里多次出现只计一次，同一天多篇分别计算。查看 provenance_input 和 provenanceInputHash 可复查材料。篇数无法证明事件次数，共现也无法证明两件事前后相接。该实验不修改正式写作输入。

同一 `provenance` 对照传入 3 至 20 条完整原段时，试验组改为提供重复段所在日记的日期。编号从 1 起，按传入原段顺序排列，月和年都只统计本期。日期去重，不给重复段指定唯一事发日期。若日期表为空，两组不具备测量日期作用的条件。两条原段时仍是上面的共现篇数对照。

双段核对的 *_checked 是回执覆盖段数。未完成时，*_partial 单列可定位的发现，不能与完整组混算。周期回执中 editorial_trace.revision 的 requested、returned 分别记录送修和获得有效不同稿的段号，failure 只记录请求或解析错误类别。是否采用另看 comparison。没有修订任务时省略 revision。

在日期后加 `:模型ID` 时，第二组切换为 alternate。两组固定使用 current 的提示、输入和输出预算。仅允许同平台同提供方的另一款官方模型，按两次模型请求计费，不改默认配置。experiment.models、promptHash、inputHash 可用来核对实验条件。

阅读、分组和细节对照在正常的首次写作响应可解析且不超过 20000 字符时，另存 `experiment.initial_paragraphs`。这是进入常规复核前的模型原稿，单独保存，避免后续多次调用挤出最近六条响应。只有它能和本次常规成稿比较。随机对照里的 `current` 即便提示相同，也属于另一次采样。

月度细节对照使用 `kind=month`、`target=detail:2025-01`。隔离抽样后，用同一整份选材、同一个模型和返回格式再写两份初稿。current 沿用当前写作提示，detail 只追加一次删去关键细节的阅读提示。experiment 的 selection、selected_hash 和 order 用于核对输入和随机顺序。两份初稿不进入复核，不保存到正式总结。

月度回应对照使用 `kind=month`、`target=reply:2025-01`。在常规隔离抽样后再写三稿，沿用月度对照的输入限制。三次请求的模型、第一组场景、起点、输出预算和纯 body 结构一致。discovery 要求从细节中找出新理解，listening 允许只回应眼前的事，grounded 从作者明确表达的感受、困惑或做法出发，保留他人未说的动机空白。顺序随机，experiment 中保留 order、originals、selected_hash 和 elapsed_ms。三稿不经过终审，也不挂载证据。核对时以 originals 中第一处原文为主，不能将对话口吻当作虚构共同经历的依据。

月度独立挂载对照使用 `kind=month`、`target=attach:2025-01`。沿用月度对照的完整性与长度限制，常规隔离抽样之后额外调用模型三次。两稿只读同一组排在最前的当月场景，以第一处记录为焦点。随机顺序见 `experiment.order`。together 同时给出 body 和 refs，detached 只写 body。独立读者再给 detached 挂载原文，即使挂载失败也保留原稿。attachment.links 只接收能在正文中逐字定位的短语与有效场景编号，quote 取该场景完整原文，不使用模型抄写的引文，invalid_links 是被忽略的条数。unsupported 仅列读者指出且能在正文定位的存疑片段。逐字命中不证明含义、说话人或因果关系正确。elapsed_ms 分开记录三次请求耗时，selected_hash 对应两稿共用的这组输入。实验不改正式总结、队列或模型配置。

月度格式对照使用 `kind=month`、`target=shape:2025-01`。在常规隔离抽样后，复用同一份选材、同一模型、相同正文指令和输出预算，依次额外写两稿。仅 JSON 结构不同，`experiment.selected_simple` 先写整篇 body 再列 sources，`experiment.segmented` 按 paragraphs 同时写 text 和 refs。展示时后者以空行连接到 body，原始数组仍保留。两稿均为未复核的实验稿。选材摘要见 selected_hash。每种格式只跑一次，解读时需考虑随机波动和顺序影响。沿用 trial 的输入限制，不改正式数据。

月度单句对照使用 `kind=month`、`target=focus:2025-01`。在同一轮选材上额外调用一次当前模型，不跑其他对照。用 `experiment.focus` 对比选材后的初稿和终稿，`anchor_verified` 仅表示摘句能在标注的本月来源中逐字找到，不能证明解读成立。抽样和长度限制同下。

月度对照可用 `kind=month`、`target=trial:2025-01`。仅用于调试。正常抽样完成后，若走常规月度写作路径且完整的本月材料不超过 16000 个 UTF-16 单元，再做三次写作对照。回执 `experiment.full` 沿用正式写作提示，`experiment.simple` 采用简短提示。两者只读同一份本月全文，不带上期、不复核。按 `ids` 顺序从 D1 起对应全文输入。`selected_simple` 在正式选材上使用简短提示。可选 `trial:2025-01:模型ID` 额外调用一次同平台同供应商的另一模型，`alternate` 复用正式选材和写作提示，模型可用范围沿用日分析实验，不修改模型设置。对比 `month.editorial_trace.writing` 和 `month.brief` 查看正式路径修订效果。未进入对照时查看 `experiment.skipped`。实验稿均未核验，不能直接发布。普通月份目标不增加请求。

叙事抽样使用当前日记和线索的临时副本。`kind` 取 `day`、`month`、`year`、`profile` 或 `hollow`，`target` 分别填日期、月份、年份或问题，画像省略 `target`。启动需要可修改权限，因为可能消耗模型额度。`simulate_outage` 可用于模拟精读故障。`include_model_response` 可在验收时保留有限长度的模型原始响应。回执中的 `corpus_revision` 用于核对多次抽样是否采用同版日记。一次可运行一个样本，结果保留在当前拾年实例的内存里。

`include_model_response` 默认关闭。开启后，直接调用与指定模型配置的调用都在样本内存中保留最近 6 份已返回的响应（树洞保留 7 份，以便回看首次工具选择），每份最多 20000 个字符。后续解析或选句核对失败时仍可查 `model_responses`，请求失败且未返回内容时没有对应响应。原始响应可能含个人日记，请勿提交到仓库。

树洞隔离抽样启用 `include_model_response=true` 且模型读过抽样材料时，`run.browse_input` 保留首次抽读发给模型的材料。`sampled_diaries` 是有日期的原段，`undated_repeats` 是去除日期的重复原段。可对照 `model_responses` 的引用和 `receipt.hollow.sources` 检查出处在哪一步遗漏。这里包含日记原文，遵守与原始响应相同的保密要求。

树洞复读对照使用 `kind=hollow`、`target="reread:问题"`、`include_model_response=true`。`receipt.hollow` 仍是正常聊天结果。若本轮成功抽读且未降级，另用同一批原段、问题与实际答复调用一次模型，`receipt.reread_trial.response` 是复读原始输出，未经过引用定位。无材料时检查 `skipped`，额外调用异常时检查 `error`。额外输出不替换答复，也不写进正式记录。

树洞写作顺序对照用 `kind=hollow`、`target="citations:问题"`、`include_model_response=true`。抽读后随机顺序重放两次同一请求，见 `receipt.citation_trial`。same 沿用原请求，cite_first 要求先在 citations 摘原话再写 answer。先检查实际返回的 action 和两字段的先后，保留请求继续检索或未遵守顺序的结果并单独注明。两组都不执行后续工具调用，不参与正式回答。先核 ref 与 quote，再对照正文的主语、时间、判断是否有支撑。只抄对引文不能算答对。

树洞普通搜索可查看 `receipt.hollow.trace` 里 route 为 search 的步骤。candidates 是本次检索返回的候选数，duplicate_pages 是摘录和修正均相同、移到后面的日记数，shown_ranks 是送给作者的候选在原排序中的位置，从 1 起。实际引用另看 sources。时间线和限定日期的检索沿用原排序。

树洞日期对照用 `kind=hollow`、`target="dates:问题"`、`include_model_response=true`。有带日期的抽读页时，正常作答后最多增加两次独立重放，顺序见 `receipt.date_trial.order`。same 保留原请求，undated 去掉各页的 date 并同步改写对应的日期说明，保留问题中的时间范围、页序、原段、编号。先检查两组是否都返回 answer，其他动作不执行。对照只用于研究，结果不参与正式回答。

开启原始响应记录的树洞抽读样本还会返回 `receipt.browse_source_dates`，按 B、R 编号给出关联日记的日期，仅用于核查。R 指向多个副本中的一篇，模型在抽读时看不到它的日期。不能由此推算事情发生的时间或次数。

树洞选材顺序对照使用 `kind=hollow`、`target="order:问题"`、`include_model_response=true`。正常答复完成后，独立重放首次抽读后的请求，不附带初稿。额外调用最多三次，顺序随机。回执 `receipt.order_trial` 中的 `same` 保持请求原样，`reverse` 只反转有日期的页序，`repeats_first` 只把无日期组移到有日期页之前。编号、页内次序和提示不变。先查 `order`、`skipped` 或各组的 `error`。每组仅保留模型的原始响应，若模型要求继续检索，不执行该动作。比较时确认原始动作是回答，检查正文实际选了什么，不以编号数量代替阅读。

树洞单场景对照使用 `kind=hollow`、`target="focus:问题"`、`include_model_response=true`。正常答复仍在 `receipt.hollow`。独立地把初次抽读给出的材料按原段编号，另请模型选一段直接回答问题的原文。找不到时可返回 null。选中后随机顺序对照，`receipt.focus_trial.full` 可读其余材料，`selected` 只读选中段。选材可另给一个 `context_id` 帮助辨认人物或来由。仅在同组另一段及选中段都能在该编号对应的抽读原页定位时，增加两种读法。`scene` 将补充原段放在 `focus.context`，`original` 按原页顺序交给写作者从前段至后段的完整范围，保留中间所有非空行，结果记录在 `original_text`。两组写作要求相同，原页有间隔时材料量不同。`gap_before` 标记前面省略过其他非空行的段号，从 1 开始。相邻也可能换人换事。各组都不读正常答复或选材意见。最多额外调用五次，未选中或失败看 `skipped` 和 `error`。编号小数点后是组内序号，从 1 开始。各版响应未经来源处理，仅供隔离对照，包含日记原文。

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

### 核对当前开发构建

配对后先调用只读工具 `get_state`。新版桥接进程的 `bridge_status` 也会在连接有效时返回同一组字段。

- `appStartedAt` 为应用进入 main 的 UTC 时间，重新加载会更新，断线重连保持不变。
- `builtAt` 为 Web 编译开始的 UTC 时间，`buildId` 为本次构建的独立标识。使用 `tool/build_web.ps1` 构建时会输出这两个值，发布后请核对 ID。仅刷新旧版也会更新启动时间。
- 未注入构建信息或桥接尚未连接时，对应字段为 null。更新 Python 脚本后需重启桥接进程才能在 bridge_status 看到新增字段。
