# 官方 AI 接口核对（2026-12-04）

文档： http://claw.iwxyi.com:8888/v3/api-docs

- `GET /api/ai/models?appId=1003&type=chat|embedding` 返回统一包装 `data.data[]`。实测 embedding 返回平台 1（acedata）的 `text-embedding-3-large`、`text-embedding-3-small`；chat 返回平台 2（moacode）的文字模型。
- `GET /api/ai/model-preference` 不接受类型参数。默认模型位于 `data.defaultModels.chat`、`data.defaultModels.embedding`，每项有 `model`、`platformId`。客户端两种选择单独保存，目录缓存区分类型。
- `POST /api/ai/embeddings` 需要登录及 `Idempotency-Key`，发送 `appId`、`model`、`platformId`、`input`、`encoding_format: float`；包装解开后读取 `data[0].embedding`。客户端拒绝非数值、非有限数、零向量和模型不符的结果，失败不静默改用本地向量。
- 官方向量记录使用 `official:<platformId>:<providerCode>` 作为 modelVersion，并保留实际模型和维度，与本地哈希及自定义向量隔离。未登录时仍可使用本地向量。
- 当前 `AiChatRequest` 只有 `message`，未提供 `system/messages/response_format/max_tokens`。不能通过给请求添加未知字段宣称支持结构化输出。日记整理仍保留严格 JSON 校验；普通文字不会当成有效整理结果写入。需要服务端补充结构化聊天契约后才能完整接通强约束 JSON 输出和输出长度。

验证范围：线上模型目录已实测；带登录的向量生成用回环 HTTP 契约测试验证，尚未使用真实账号消费点数实测线上生成。

默认配置刷新：账号页每次进入、下拉刷新或重新选择跟随后台默认时重新读取配置；缓存中没有指定类型默认时立即复查后台。默认模型独立读取，不以目录非空为前提；目录仅补充提供商及分组信息。后台指定的 model、platformId 直接用于调用，文字和向量共用同一解析器；移除 defaultModel/defaultPlatformId 的旧字段回退。

账号页按需读取：进入页面只请求一次 model-preference，文字和向量共用响应；点击某类模型时才请求对应 models?type=...，等待期间显示进度。并发的同参数偏好请求共用在途请求，即使 refresh=true 也不重复发送。


## 2026-12-07 JSON 整理失败排查

重新核对线上 OpenAPI：AiChatRequest 仍只有单条 message，不包含 messages/system/response_format/max_tokens；AiChatResult 提供 content、model、platformId、requestId、providerRequestId、usage，没有标准 finish_reason 字段。

客户端的官方整理路径把 systemPrompt 和 userPrompt 合并成 message，调用 chat 后直接解析 data.content。自定义接口会传 max_tokens 和 response_format，官方接口无法传递这些约束，调用方指定的 8192 不会成为官方请求的输出上限。纯文本摘要并不是 JSON 被解析器剥掉括号，而是官方响应 content 本身没有 JSON 对象。

本次添加官方响应诊断：保留实际模型、平台、服务端/供应商请求 ID、用量以及接口约束缺失的信息；格式异常单独分类，禁止静默把纯文本当结构化分析写入。回环契约测试复现 200 + 纯文本摘要并校验传输字段及诊断；不能据此断言线上具体供应商是忽略提示词、被服务端提示词覆盖还是截断。该层最终归因需要按 requestId/providerRequestId 核对服务端实际转发消息、上游原始响应和结束原因。


## 2026-12-07 结构化聊天契约

线上 OpenAPI 已更新：`AiChatRequest` 接受 `messages[]`（system/developer/user/assistant）、`response_format: {type: json_object}` 和 `max_completion_tokens`。日记整理客户端现将 system/user 提示分别发送，并请求 JSON 对象及 8192 个输出 token；普通聊天继续使用兼容的 `message` 字段。客户端仍验证 `data.content` 是可解析 JSON 对象，错误诊断记录实际请求模式及字段。契约测试确认新请求体字段齐全且不再发送旧单消息请求。

## 2026-12-11 已受理的聊天请求

网关用 HTTP 200 和业务码 `1409` 表示已受理。客户端从响应或网关返回的查询路径取得请求号，在当前登录会话下查询 `GET /api/ai/chat/requests/{requestId}?appId=...`。有完整结果时继续原来的 JSON 校验。`IN_PROGRESS` 和 `UNKNOWN` 在有限等待时间内只查询状态，超时或查询失败会留下请求号和已知的网关信息。
