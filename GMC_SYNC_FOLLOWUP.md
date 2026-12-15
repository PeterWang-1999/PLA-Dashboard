# GMC 商品同步跟进记录

**2026-12-15 状态**：真实账户的完整类目同步尚未验收。已提交的 `main` 包含 Merchant Center 后台同步及令牌过期后的恢复逻辑。本地还有未提交的 Playground 授权桥接、Safari 扩展和同步编排调整。当前工作区的入口经由 [BIDownloadStore](PLADashboard/Features/Downloads/BIDownloadStore.swift) 调用 [GMCPlaygroundBridge](PLADashboard/Features/Downloads/GMCPlaygroundBridge.swift)，再由 [MerchantAPICatalogImport](PLADashboard/Features/Downloads/MerchantAPICatalogImport.swift) 按类目读取商品。恢复实测时，先确认实际使用的代码版本和授权路径，再分别验证首次授权、过期续期、完整类目导入和取消重试。

以下是 2026-11-24 的 Safari 商品页自动导出路线记录。该路线当时暂停，连续批次未通过验收。当时工作区 Safari 扩展清单版本为 1.0.41。最近一次修正旧标签页选择逻辑后仍使用这个版本号，复测时应同时记录实际加载的构建路径。最新用户截图原文：

> GMC 同步未完成。Safari 扩展在领取任务前未检测到可用的 GMC 商品页。

## 目标与路线选择

- 「同步数据」应等待全部 BI Data 导入并刷新看板，再静默启动 GMC。独立的「数据维护 → GMC 更新」供单独运行或重试，避免重复下载 BI。
- 早期设计按看板消费降序逐个 LSIN，以 MPN 精确匹配。首件成功后发现逐个筛选和等待页面刷新太慢，现目标为按真实商品类型的二级类目 × 语言批量下载。先处理各二级类目的英语数据，再处理其他语言。Toys & Hobbies 和 Toys & Games 是不同节点，必须保留真实父子路径，不能互作别名。
- 复用已登录商户的 Safari「所有商品」标签页。筛选、等待结果、触发导出、领取文件、导入及成功后的文件删除都应自动完成。连续批次无需重新绑定，也无需新建或反复跳转标签页。
- 下载、导入和刷新期间保留进度 banner。每批提交后立即更新匹配 LSIN 的图片及自定义标签，保留各 SKU 明细供自建站产品详情浮窗使用。
- 原本优先考虑桌面登录后调用官方 Merchant API。生产应用需要关联并注册 Google Cloud 项目，首次注册要求 Merchant Center 管理员权限。用户已确认缺少对应权限，因此保留 Safari 扩展路线。若权限条件改变，可重新评估。[Google 开发者注册说明](https://developers.google.com/merchant/api/guides/quickstart/registration)

## 当时的 Safari 商品页导出实现

[同步编排](PLADashboard/Features/Downloads/BIDownloadStore.swift)按 BI 路径分组，按消费顺序在每组最多尝试 3 个 MPN 样本，以导出内容识别本地化商品类型和语言。此前真实账户出现的「84 批」是类目识别进度。之后才排序并导出商品类型批次。当前导出请求只传商品类型前缀，同前缀会去重，导入校验只要求语言存在；共享同一前缀的多语言数据是否真正分批，仍需核对。

[应用端队列与 TSV 校验](PLADashboard/Features/Downloads/GMCProductSync.swift)在 App Group 的 GMC/<任务 UUID>/ 下写入 pending 并通知 Safari。[后台脚本](GMCSafariExtension/background.js)发现商品页并唤醒[页面脚本](GMCSafariExtension/product-export.js)。[原生扩展](GMCSafariExtension/SafariWebExtensionHandler.swift)原子写入 started 表示已领取，receipt.json 记录导出结果。应用在授权的下载目录查找新增且稳定的 TSV，校验匹配后入库、通知看板刷新，再删除对应源文件。任务目录会在结束或超时后清理，须在运行时采集。

## 故障演变与验证边界

| 阶段 | 观察与改动 |
| --- | --- |
| 初期环境与下载 | 曾同时出现两个相似扩展、已勾选仍提示启用、Downloads 无法打开及 SFErrorDomain error 1。随后独立 GMC 更新和下载目录授权进入实现。曾出现 TSV 已落盘而进度仍为零，后来用户确认首件已导入且图片可见。 |
| 手动绑定与后续任务 | 曾出现绑定测试通过后下一件无人领取，也曾额外打开商品页。扩展陆续加入页面主动轮询、任务唤醒、连接重建、忙时记住下一次唤醒、恢复并清除自身筛选及复用原页。 |
| 连续实测 | 不同构建曾自动推进到 2、4 或 6 个样本后中断。1.0.40 实测进度到 4/84，随后任务未领取。尚无 84 个样本全部完成并进入各语言批量导入的验收记录。 |
| 最近构建 | 加入应用定时唤醒、先联系已加载页面脚本再尝试注入、单独保存不可见标签页诊断、优先采用现有商户标签页并清除失效缓存。Debug 构建通过，扩展队列测试 11 项通过。最近 UI 自动化点击独立入口后观察到 pending 和 no-visible-tab，未观察到 started；用户随后收到本文开头的报错。 |

早先日志分别出现过 noProductTab（tabs=0、ports=0）、wakingContentScript 和 scriptInjectionFailed。AppleScript 能读到已打开的 /mc/items 商品页，但不同扩展实例可报告不同结果。最新提示只能定位到**领取前**，无法单凭它确定是用户场景、网站授权、失效页标识还是扩展通信问题。单件成功、页面可见、连接测试通过和队列单测均不足以证明连续导入完成。

## 复测 Safari 商品页导出路线时

1. 先核对正在运行的宿主和扩展路径、Safari 用户场景、商户和网站访问权限。保留已有商品标签页，使用独立「GMC 更新」复现。
2. 对齐一次运行的任务 UUID、时间、扩展实例与页面。记录页面主动上报、后台实际取得的标签页、脚本启动异常、pending → started → receipt.json、TSV 落盘和数据库提交。不把其他场景的空标签页快照当成当前页的结果。
3. 领取前失败优先检查页面脚本是否加载、原生唤醒是否抵达该场景、注入异常原文。若已领取，再检查筛选控件、导出通知、下载目录授权及 TSV 校验原因。回归命令为 `node --test Tests/GMCSafariExtension/queue.test.cjs`，另见 [Swift 导入测试](PLADashboardTests/GMCProductSyncTests.swift)。
4. 在真实账户用 UI 自动化从正常入口跑过此前中断点，并完成一个范围明确的一级品类。逐批核对二级路径、语言、SKU 数、图片和标签，确认英语批次优先、跨批无需人工操作、已提交文件被清理。记录未匹配数量、取消或重试结果，以及独立更新未触发 BI 下载的证据后再验收。
