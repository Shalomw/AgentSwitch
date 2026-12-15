# 推送 v0：中转 + 端到端加密（2026-12-14，用户 #1416、#1421、#1451、#1455、#1460）

App 被 iOS 挂起、锁屏、没开时，锁屏卡片（实时活动）照样更新，等你处理和 @你 的消息照样响。

起初的做法是每台 Mac 导入苹果的推送密钥、直接推给苹果；测试用户拿不到开发者团队的密钥（#1443），改成经一个中转。
中转和苹果都读不到内容：每台手机和它的 Mac 之间端到端加密。

代码：中转 `packages/push-relay/`；Mac 服务 `packages/daemon/src/push/`（`settings.ts` 方式、`targets.ts` 手机登记的、
`seal.ts` 密封、`liveState.ts` 卡片内容、`pusher.ts` 什么时候推）、`src/api/push.ts`；格式样例
`packages/ios-app/Tests/Fixtures/push/vectors.json`，卡片内容样例 `packages/ios-app/Tests/Fixtures/live-state/`（手机写，两边都对）。

## 0. 两种推送方式（Mac：设置 › 通用 › 推送）

| 方式 | 说明 |
|---|---|
| `phone` 只用手机（默认） | 和现在一样，不经任何服务器。App 运行时自己刷新卡片、发本地通知；被系统挂起后就停。 |
| `relay` 中转推送 | 填中转服务器地址（必须 `https://`；只有 127.0.0.1 / localhost / ::1 可以 `http://`，供调试）。App 关着也能收到。 |

每台 Mac 各选各的。服务端：

- `GET /push/settings`（只认本机 local-token）→ `{mode, relay, pin, phones: [{device, name, pushing, lastPushAt?, lastError?}]}`
  - `pin`：中转自己的证书指纹（§3.1），没有时为 null。Mac 设置里显示它，让用户和服务器上 `make-cert.sh` 打印的对一下。
- `PUT /push/settings` `{mode: "phone"|"relay", relay?: string}` → 204；地址不合格 → 400（中文原因）。
  - 选 relay 时，Mac 当场连一次中转，看它出示的证书（§3.1）。连不上 → 502（中文原因），什么都不存。
- 存在 `<home>/push.json`：`{mode, relay, pin}`。

## 1. 谁有什么

```
手机 ──(配对时锁定证书的连接)── Mac ──HTTPS── 中转 ──HTTP/2── 苹果 APNs ── 手机
 E2E 钥匙                       E2E 钥匙        中转主密钥
 中转许可密钥(每个中转一把)      推送许可(句柄)  苹果 .p8
 推送令牌                                       (看得到令牌，看不到内容)
```

## 2. 格式（逐字节一致；样例见 `packages/ios-app/Tests/Fixtures/push/vectors.json`，两端测试都对它）

### 2.1 E2E 钥匙（手机 ↔ 它的 Mac）

- 手机生成 32 个随机字节，只生成一次。`kid` = SHA-256(钥匙) 前 4 字节的小写 hex（8 位）。
- 手机存钥匙串：共享组 `$(AppIdentifierPrefix)com.agentswitch.shared`（App、小组件、通知扩展都能读），
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，不同步、不进备份。
- 换钥匙：手机删掉一台 Mac（解除配对）时换新的，发给其余 Mac；旧钥匙留 7 天给还在路上的推送解。

### 2.2 密封

```
sealed    = base64（标准，带 =）( nonce[12] ‖ 密文 ‖ tag[16] )      ← 即 CryptoKit AES.GCM.SealedBox.combined
算法      = AES-256-GCM
明文      = UTF-8 JSON 的 raw DEFLATE（RFC 1951，无 zlib 头）       ← Node zlib.deflateRawSync；Swift (data as NSData).decompressed(using: .zlib)
AAD       = UTF-8 "agentswitch.push.v1." + 用途                     ← 用途："live" | "alert"
信封      = {"v":1,"k":"<kid>","s":"<sealed>"}
```

### 2.3 实时活动

- `aps.content-state` = 信封（用途 live）。明文就是 LiveState JSON（和 live-state 样例的 `state` 同一种），
  手机端 ContentState 要能解两种：本地更新的明文 LiveState，和推送来的信封（有 `"v"` 键）。解不开（钥匙不在、首次解锁前）就显示上一份。
- `aps.event`：`update` | `end`（Mac 不推 `start`，见下）；`aps.timestamp`（Unix 秒）；`aps.stale-date` = 现在 + 10 分钟；`end` 带 `aps.dismissal-date` = 现在。
- 群里找你的消息单独显示（用户 #1941）：`update` 的明文带 `message`（和手机 LiveSummary 的同形，下面的群只留计数），
  另加 `"alert":{"title":"AgentSwitch","body":"有新消息","sound":"default"}`，岛为它展开、亮着的锁屏弹出；外面只有这句通用的话。
- 一轮结束（用户 #2008、#2012，和 Mac 胶囊一样）：明文带 `ended`（最近一分钟结束的，最多 3 条）；新结果单独弹出时带 `result`，
  出错的那条带 alert `{"title":"AgentSwitch","body":"有新结果","sound":"default"}`；正常结束的那条带同样的 alert，但
  `"sound":"silence.caf"`（静音，见下），手机没说有它就不带 alert，只在卡片上显示（用户 #2144：只有找你的、等你处理的、出错的才响）。
  字段和规则见 §5。
- 群里别人的新消息让岛亮一下（用户 #2144）：普通的 `update` 另加 `"alert":{"title":"AgentSwitch","body":"有新消息","sound":"silence.caf"}`。
- 静音的亮岛（#2160）：alert 不写 sound 也会响默认铃声，写一个手机上没有的文件名也一样（模拟器：SpringBoard 两次都放了 texttone）。
  App 自带一段 0.2 秒的静音 `silence.caf`，写它系统就放它（SpringBoard 用 externalTone），岛照样展开、亮屏，但没有声音。
  所以只给登记时说了有它的手机（`alerts.quiet`，§2.7）发静音亮岛和正常结束的 alert；别的手机群消息不亮岛，正常结束不带 alert。
- 不推 `start`（用户 #2144，方案 A）：推送开的卡片，手机拿不到它的更新令牌（模拟器的系统日志：令牌只到了系统，App 只收到开卡令牌变了），
  之后一直停在开时的样子；它又和 App 自己开的那张并排，系统把 App 那张藏起来又放回来，岛闪一下就没了。卡片只由 App 在前台开，
  Mac 只推 `update` / `end`。老版本手机登记的 start 句柄还收着，不用。
- 整个 APNs payload ≤ 4096 字节；Mac 按加密后的实际大小裁剪（同样的三档缩减）。

### 2.4 通知

```json
{"aps":{"alert":{"title":"AgentSwitch","body":"有新提醒"},"sound":"default","mutable-content":1,
        "interruption-level":"time-sensitive" | "active","thread-id":"<t>"},
 "e2e":{"v":1,"k":"<kid>","s":"<sealed>"}}
```

- 明文（用途 alert）：`{"kind":"needsYou"|"mention","title":"…","subtitle"?:"…","body":"…","terminal"?:"<id>","room"?:"<id>","seq"?:n,"topic"?:n,"mac"?:"<证书指纹>","at":<毫秒>}`
  - `mac`：发这条的 Mac（手机配对时记的证书指纹），点开时先切到那台 Mac；`topic`：消息在话题里时，话题挂的那条的编号。
- 等你处理：time-sensitive；@你：active。
- `thread-id` = HMAC-SHA256(E2E 钥匙, "thread." + 终端或群 id) 的前 16 位 hex；`apns-collapse-id` 同法取 "needs.<终端>.<请求 id>" / "mention.<群>.<seq>"。外面看不出是哪个终端或群，同一件事只响一次。
- 通知扩展：解开后换上标题、副标题、正文；解不开就保持“有新提醒”。App 在前台、正看着那个终端或群时不弹（willPresent）。

### 2.5 中转许可（手机 ↔ 中转）

- 手机领许可：`POST <relay>/v1/phones`（空 JSON）→ `{"phone":"<id>","secret":"<base64url 32 字节，无 =>"}`
  - `id` = 纪元位（一个数字）+ base64url(16 个随机字节)。中转不存：`secret = HMAC-SHA256(主密钥[纪元], "agentswitch.relay.phone." + id)`。
- 手机自己做推送许可（句柄），Mac 看不懂也伪造不了：

```
handle = "h1." + phone + "." + base64url( nonce[12] ‖ AES-256-GCM(secret, JSON) ‖ tag[16] )
AAD    = UTF-8 "agentswitch.relay.handle.v1." + phone
JSON   = {"kind":"alert"|"start"|"activity","token":"<APNs 令牌 hex>","env":"sandbox"|"production","until":<Unix 秒>}
```

- `until` 最多现在 + 31 天；手机用 30 天，每次登记都重做。
- 作废：`POST <relay>/v1/phones/revoke` `{"phone":id,"proof":base64url(HMAC-SHA256(secret,"agentswitch.relay.revoke."+id))}` → 204。
  中转把作废的 id 记 31 天（这是它唯一存的东西，不含令牌和内容）。手机解除配对一台 Mac 时：换 E2E 钥匙、领新许可、作废旧许可，再给其余 Mac 重新登记。

### 2.6 Mac → 中转

`POST <relay>/v1/push`：`{"handle":"h1…","priority":5|10,"payload":{…},"collapseId"?:"…","expiration"?:<Unix 秒>}`

| 中转回答 | 含义 | Mac 怎么办 |
|---|---|---|
| 200 `{"sent":true}` | 已交给苹果 | — |
| 200 `{"sent":false,"gone":true}` | 苹果说令牌已失效（410、BadDeviceToken、Unregistered、DeviceTokenNotForTopic） | 清掉这个句柄 |
| 400 `bad-handle` / 410 `expired` / 410 `revoked` | 句柄坏了、过期、被作废 | 清掉这个句柄；`bad-handle` 还记下“这台手机要领新许可”（多半是中转换了密钥、旧纪元已删，见 §2.7 `newPermit`） |
| 413 | payload 超 4096 字节 | 记日志（是 Mac 的错） |
| 429（带 Retry-After） | 限流 | 这台手机的推送都等到 Retry-After 之后 |
| 502 `{"sent":false,"reason"}` / 503 | 苹果出错 / 中转没配钥匙 | 这一条 2 s、10 s、60 s 后重试，之后放弃，下一条从头算；卡片自己退避（2 s、10 s，之后每 60 s），不等提醒 |

- 中转按句柄的 `kind` 定 topic 和类型：alert → `<bundle>` + `alert`；start / activity → `<bundle>.push-type.liveactivity` + `liveactivity`。
  start 句柄只收 `aps.event = start`，activity 句柄只收 `update` / `end`。只推给自己配置的那个 bundle。
- `GET /v1/health` → `{"ok":true,"version":"…"}`。

### 2.7 手机 ↔ Mac：`POST /push/register`（远程，只认 iOS 设备）

```json
{"key":{"id":"<kid>","secret":"<base64 32 字节>"},
 "relay":"https://…",
 "alert":"h1…"|null, "start":"h1…"|null, "activity":{"id":"<Activity.id>","handle":"h1…"}|null,
 "look":{"classic":false,"pictures":["…"]}, "alerts":{"needsYou":true,"mentions":true,"quiet":true}}
```

- 不写的字段不变，`null` 清掉。带句柄时 `relay` 必须等于这台 Mac 当前的地址，否则 409 `{relay: 当前地址, relayPin}`（句柄只对领它的那个中转有效）。
  Mac 换了中转地址：已存的句柄全部作废，等手机重新登记。
- 回答：`{"mode":"phone"|"relay","relay":"https://…"|null,"pushing":bool,"card":"<Activity.id>"|null,"relayPin":"<64 位小写 hex>"|null,"quiet":true,"newPermit"?:true}`。
  `pushing`：Mac 替手机发通知（有 alert 句柄）。`card`：Mac 管着的那张卡片的 id（relay 方式、有钥匙、登记了它的 activity 句柄），
  否则 null。App 当前的卡片就是这张时不自己收，交给 Mac；别的（没 token 的本地卡片、还没登记上的）App 自己收
  （审计 #2023、#2036：和通知分开，只看卡片本身）。老版本 Mac 没有这个字段，按 null。
  `relayPin`：relay 方式、且中转用自己的证书时是它的指纹（§3.1），否则是 null（按系统信任）。和配对时 Mac 的指纹同一算法：证书 DER 的 SHA-256。
  409 里的是 `relay` 那个地址记下的指纹，没有就是 null。
  手机领许可（`/v1/phones`）和作废许可（`/v1/phones/revoke`）只连出示这张证书的中转；null 就按系统信任。
  手机把它和许可存在一起，按 Mac 最后一次给的为准。总会写出这个字段（null 也写）：老版本 Mac 没有它，手机就保留原来记的（ios #1743）。
  `newPermit`：中转不认这台手机做的句柄（400 `bad-handle`），手机要先领新许可、用它重做句柄再登记。
  Mac 记下被拒的许可（句柄里的 `<phone>`），和句柄一起加密存盘；登记了别的许可做的句柄、或换了中转才不再说。
  拒绝若发生在两步登记之间，第二步的回答也会带 `newPermit`。
  `quiet`：这台 Mac 认 `alerts.quiet`（#2160）。`alerts.quiet: true` 是说手机带着静音的 `silence.caf`（§2.3），岛可以只亮不响。
  手机只在当前 Mac 上次的回答里有 `quiet: true` 时才带它：老版本 Mac 的 alerts 是严格校验的，多一个字段就 400，整次登记都不收。
  `alerts` 整份替换：再登记一次不带 `quiet`，Mac 就当它没有。
- 手机的流程：先登记 key、look、alerts → 看回答里的 mode / relay → 是 relay 就确保有这个中转的许可 → 做句柄 → 再登记一次带句柄。
  App 启动、回到前台、令牌变了、换当前 Mac、look / alerts 变了时登记；至少一天一次。
  老版本 Mac 回 404：跳过，下次连上再试（这就是“已配对的设备自动交换钥匙”，不用重新配对）。
- 卡片只跟一台 Mac：`activity`、`start` 只登记给当前 Mac，其余 Mac 登记成 null；`alert` 给所有 Mac。
  `start` 新版手机都登记 null（§2.3：Mac 不推 start）。
- Mac 存：每台设备一行，钥匙和句柄整份用 vault 钥匙加密（`sealValue`，用途 "push-target"）；没有 vault 只放内存。
  设备在 Mac 上被撤销时一起删。

### 2.8 Mac 什么时候推

- 卡片（用户 #2144，方案 A）：只推 App 开的那张（手机登记的 activity），Mac 不开卡片。全部用优先级 10：优先级 5 的在 App
  退到后台后一条都没到（模拟器 + 真实的 sandbox 推送）。苹果给一台手机每小时约 240 条优先级 10 的实时活动推送（模拟器的
  liveactivitiesd 日志，App 已开 NSSupportsLiveActivitiesFrequentUpdates，从第一条起算一小时），Mac 按令牌桶限着：
  一次最多 20 条，之后每 20 秒补 1 条，任何一小时最多 200 条。快照 2 秒看一次，同一次看到的合成一条。
  - 马上推（桶里有 1 条就推）：卡片上新出现的（终端的这一轮、等你按的请求、在工作和等你的数目、结束的轮）、终端从卡片上没了、
    岛要为群消息亮、单独显示的消息或结果到时推回，以及这台 Mac 还没推过的卡片（刚登记的，或 Mac 重启、推送关了又开之后的）：
    不知道它显示着什么，一看到就推当前状态，没东西就 `end`（以前没东西时就不管，重启前的卡片一直停在那里）。
  - 不急的（步骤文字、群的最后一句、未读数）：跟下一次推一起，或者离上次满 30 秒再单独推，而且桶里要多于 5 条（留给要紧的）。
  - 没变：8 分钟推一次续 stale-date。
  - 没东西了推 `end`：最后一轮结束后它还在 `ended` 里一分钟，所以卡片带着结论留一分钟再收，这期间又开工就接着用这张（用户 #2008）。
    收掉之后有新东西也不再开，等 App 下次在前台开（通知照发）。
- 群里别人的新消息（不是你说的；删掉的不算）让岛亮一下，不响（用户 #2144）：同一张卡片两次亮之间至少隔 15 秒，中间来的跟下一次一起亮；
  轮到亮时那些群都已读（在 Mac 或手机上看过了）就不亮。找你的消息单独显示、带声音（下面）；手机不收找你的通知时，它也只亮不响。
  只对说了有静音文件的手机（`alerts.quiet`）亮；别的手机不亮，消息跟着下一次推上卡片（#2160）。
  亮岛（或找你的消息上卡片）那条推送发出去时，要亮的那些群就从待亮里拿走；回包之前又来的消息算在下一次亮里，已经亮过的群
  不跟着再亮一次（审计 #2168、#2175）；没推出去的，那些群放回去下次一起亮。两次亮之间的 15 秒从中转接下算起。
- 新结果（`/live` 的 `ended` 里新出现的；群消息唤起、正常结束的那轮本来就不在里面，“谁开始的”按这一轮结束时记下的算，
  之后你在终端里打字或下一条群消息进来都改不了它，审计 #2074）：单独弹 6 秒，和群消息同一套
  （一次只弹一条，有终端在等你时不弹，期间新出现等你处理就立刻推回），同时有好几条先弹出错的；出错的响，正常结束的不响
  （带静音的 alert；手机没说有静音文件就不带 alert，只在卡片上单独显示）。
  弹哪条在推的那一刻挑：上次弹出之后结束的、现在还在 `ended` 里的，最近出错的那条，没有就最近的那条（终端关掉后它的结束
  不在了，就不挑它，审计 #2182）。一条发出去、回包之前又有结束的，等前一条显示完接着弹（审计 #2168：以前回包时按手机整个删掉，
  后来那条既没弹也没响）。中转说稍后再试的，连同期间结束的一起留着，退避后按当时的 `ended` 重新挑（审计 #2183）。
  只上卡片，不发通知；没有卡片、或桶空了就不单独弹，只在 `ended` 里。
- 通知：终端新出现一个请求（等你处理），群里有消息 @你 或回复你，按手机的 alerts 开关。标题最多 40 字，正文最多 180 字。
  都用优先级 10（用户 #2124：@你的原来用 5，手机省电时会压着晚送；通知不占实时活动的额度）。
- 群里找你的消息先上卡片，不发通知（用户 #1941）：手机有卡片（登记了 activity 句柄，不是这台 Mac 结束的那张）、没有终端在等你、
  这条还是那个群最后一条、卡片的推送不在退避中、桶里还有时，推一次带 `message` 和 alert 的 `update`（优先级 10）。
  6 秒后（手机的 `LiveMessages.shown`，从中转接下算起）推回不带 `message` 的状态（也是马上推），期间新出现等你处理就立刻推。
  一张卡片同时只显示一条：显示期间再来的发通知。判断用当时的快照，不用这一轮开头的。手机没有卡片就发通知（不开卡片）。
  条件不满足，或这次没被接下（句柄失效、被拒、要等），照旧发通知：按卡片那次答复后手机的样子重新看一遍（句柄、开关、中转的
  Retry-After），每条消息只上一次卡片。
- 方式是 `phone` 时什么都不推。

## 3. 中转服务（`packages/push-relay`）

- Node 22+、TypeScript、没有运行时依赖。HTTP 服务，前面放 Caddy 做 HTTPS（自动 Let's Encrypt）；附 Dockerfile、docker-compose、systemd 单元、部署说明。
  没有域名时用 §3.1。
- 配置（环境变量）：`RELAY_SECRETS="1:<base64>,2:<base64>"`、`RELAY_EPOCH`（发许可用的纪元，默认最大的）、`APNS_KEY_FILE`、`APNS_KEY_ID`、`APNS_TEAM_ID`、
  `APNS_TOPIC`（默认 com.agentswitch.ios）、`PORT`（8787）、`HOST`（127.0.0.1）、`STATE_DIR`（作废名单）、`TRUST_PROXY`（取 X-Forwarded-For 限流）。
- 限流：领许可每 IP 每小时 10 次；推送每台手机突发 120、持续每秒 1 条；每 IP 每秒 50 条。
- 日志：每分钟一行各状态的计数；不记 IP、id、令牌、内容。
- 主密钥要换：加一个新纪元，旧纪元留到最长的句柄过期（31 天）后删。

### 3.1 没有域名：中转自己做 HTTPS（2026-12-14，#1720）

- 中转设了 `TLS_CERT_FILE`、`TLS_KEY_FILE` 就自己做 HTTPS，启动时日志里写证书指纹。
  部署用 `deploy/make-cert.sh` 生成证书（EC P-256，十年），它会打印指纹。再用 `deploy/docker-compose.direct.yml` 起服务，端口 8443。
- 没有谁为这张证书担保，所以由 Mac 记住它：
  - 保存中转地址（选 relay）时，Mac 连上去看证书。系统信任的（域名证书）不记；不信任的记下指纹 `pin`。
  - 之后推送只走出示这张证书的连接。验证通过前一个字节都不发。证书不对 → 这次推送算“连不上”，照常重试。
  - 手机从登记的回答拿到 `relayPin`（§2.7），领许可、作废许可也只认这张证书。
- 换证书（重新生成）后，每台 Mac 要重新保存一次中转地址，Mac 才会记新的指纹；手机下次登记时跟着换。
- 第一次保存时如果有人在中间冒充，记下的就是冒充者的证书。所以 Mac 设置里显示指纹，让用户和 `make-cert.sh` 打印的对一下。

## 4. 安全审查

| 风险 | 做法 | 剩下的 |
|---|---|---|
| 中转、苹果读内容 | 卡片和通知都端到端加密（AES-256-GCM），钥匙只在手机和它的 Mac 上；外面只有固定字样，Mac 名也不发 | 能看到时间、大小、优先级、是否紧急 |
| 交换钥匙时被截 | 走配对时锁定证书指纹的连接（远程连接本来就是这样） | — |
| 钥匙放着被偷 | Mac：用钥匙串里的 vault 钥匙加密存库；手机：钥匙串，本机、首次解锁后可读、不备份 | 手机或 Mac 本身被攻破则无解 |
| 别人借中转推送 | 要推必须有句柄，句柄只能由领了许可的手机做出，绑定令牌、有期限；中转只推自己的 App；限流 | 任何人都能领许可给自己的手机推（相当于开放注册）；以后可加 App Attest 只发给正版 App |
| 解除配对的 Mac | 手机换钥匙、作废旧许可，旧句柄立刻失效 | 手机没机会运行时作废会晚到下次打开 |
| Mac 填了恶意中转 | 只有 Mac 的主人能改设置；手机设置里显示在用哪个中转 | 那个中转能拿到令牌（但仍读不到内容） |
| 中转被攻破 | 拿到 .p8 和主密钥也读不到内容 | 可给已知令牌的手机发垃圾推送；到苹果后台吊销 .p8 并换主密钥 |
| 重放旧推送 | 苹果按 `aps.timestamp` 丢比已显示更旧的 | 恶意中转可改 timestamp 重放一张旧卡片或旧通知（读不到也改不了内容），下一次正常推送就盖掉 |
| 明文链路 | 中转只收 HTTPS（本机调试除外）；Mac 不跟随重定向 | — |
| 自签证书的中转被冒充 | Mac 保存时记下证书指纹，之后只连这张；手机用 Mac 给的同一个指纹（§3.1） | 第一次保存时就被冒充的话记下的是假的；要对照设置里显示的指纹 |

## 5. 卡片内容

服务把手机的 `LiveSummary.state`（Swift）移植成 TS（`liveState.ts`）：最多 3 行 3 个群，同样的截断、头像、预算与缩减顺序，
日期按 Swift 默认编码（2001-01-01 起的秒），agent 按手机的叫法。`classic` 和已画好的头像图只有手机知道，用登记里的 `look`。
单独显示的群消息：App 在运行时手机自己挑；Mac 推送时由 Mac 挑（§2.8），规则相同（有终端在等你时不显示，下面的群只留计数），
样例里带 message 的几份两端也都对得上。

结束的轮（用户 #2012）：先从 `/live` 的 `ended` 里取本机（没有 node）、`kind` 是 terminal、`at` 不早于 now − 60 秒的，按原顺序（最新在前）。
- `ended`：只在没有终端在工作或等你（rows 为空）时放，最多 3 条 `{id,title,line,ok,at}`；title 按 28、line 按 60 截，随缩减一样变短，
  最简一档 line 为空，再不够就和行、群一样一条条去掉。卡片在 rows、群、ended、单独显示的都没有时才是 null。
- `result`：单独弹出的那条（同形，line 按 100 截），从上面过滤后的里面按终端 id 找；有终端在等你、或同时有 `message` 时不放；
  下面的群只留计数；最简一档和 `message` 一起去掉。样例 input 里是 `result`（终端 id 或 null）。手机的 Swift 测试写出 live-state 样例，daemon 的测试读同一批，要求解码后相同。

安卓（FCM）以后再说。

## 6. 验证

- 两端都对 vectors.json：固定的钥匙、nonce、JSON → 密封结果；主密钥 + id → 许可密钥；句柄能互相解。
- 中转：本地起一个 TLS 的 HTTP/2 假 APNs，核对请求头、JWT、payload、kind 的限制、过期、作废、限流、410。
- Mac：假中转；合并、优先级、额度、8 分钟续期、end、重启后接着管卡片、群消息亮岛（只对有静音文件的手机）、不开卡片、清句柄、退避。
- 真机：用户放好 .p8 后，本机起中转 + 模拟器（Apple 芯片上模拟器能收真实的 sandbox 推送），再 TestFlight。
