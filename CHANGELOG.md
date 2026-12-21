# Changelog

## Unreleased

- 新增 `:SimpleCCNextProjectDiag[!]` 和 `:SimpleCCPrevProjectDiag[!]`，按本地项目文件、行和列循环跳转到最新缓存的诊断。加 `!` 只看错误。跳转保留未保存的修改、quickfix 和位置列表，按 Ctrl-O 返回。项目诊断也会排除连接中的远端工作区和本地投影。

- `:SimpleCCAction` 按光标位置筛选当前诊断。新增 `simplecc#DiagnosticSnapshot(buf, v:true)`、`simplecc#DiagnosticCurrent()` 和 `simplecc#CodeActionForDiagnostic()`，支持按单条诊断请求修复。同一位置的多条告警各自保留标识，修改文件或撤回诊断后会拒绝旧操作。请重新构建 daemon，以便将 Ruff 等服务所需的修复数据返回原服务并筛选修复菜单。

- `:SimpleCCWorkspaceSymbolLive [query]` 支持预填查询、中文输入、翻页和 Ctrl-R 重试。回车跳转后可用 Ctrl-O 返回，Ctrl-Q 和 Ctrl-L 分别将全部结果送到 quickfix 和位置列表。
- 实时搜索、单次搜索和文档大纲会丢弃迟到的结果，保留列表历史。工作台可通过 `simplecc#WorkbenchSupports('workspace_symbol')` 判断当前主语言服务是否提供项目符号搜索。需重新构建 daemon 才能报告该能力。

- 新增 `:SimpleCCPickDiagnostics [query]`，用 SimpleFinder 按来源、错误码、路径和消息筛选项目诊断，跳转和导出前检查缓冲区版本与服务端诊断是否仍然有效。

- 新增 `:SimpleCCProjectDiagnostics [severity]`，汇总当前本地项目已加载文件中的诊断。按服务分别核对缓冲区版本，排除嵌套项目和指向项目外的链接。

- `:SimpleCCDiagnostics[!]` 保留列表历史。新增 `simplecc#DiagnosticEntries()`，供 SimpleMotion 导出可见诊断，同一位置的不同消息会分别列出。

- 新增 `simplecc#DiagnosticLocations()`，按可见行号和严重程度筛选可跳转的位置，不受报告前 256 条的限制。
- 工作台可按当前语言服务器实际声明的能力显示联动编辑和文档高亮。
- 新增 `:SimpleCCLinkedEdit`，可将语言服务器返回的联动编辑范围交给 SimpleMulti。
- 新增 `:SimpleCCSelectReferences [all|read|write]`，用语言服务器的
  documentHighlight 选中当前缓冲区的同名引用，交给 SimpleMulti 复核和编辑。
  会话、光标、版本或选区发生变化时忽略旧响应。支持 UTF-16 与多字节列换算。
- `make vim-pyright` 可联调 Pyright、SimpleCC 和 SimpleMulti，验证同名局部变量
  不会混入选区，并检查一次撤销后的原文。

## Unreleased - 2026-11-14

### 取消初始化与最后一个 LSP client 的清理

- dispatcher 的任务所有权随 client clones 共享；取消初始化或丢弃最后一个
  client 时取消 dispatcher，解除其对 transport 的强引用并清理直接子进程。
- 其他 client clone 仍存活时不会提前终止服务器，正常 shutdown 行为不变。
- 新增真实 Python LSP 回归：初始化取消、最后一个 clone 释放，以及多 clone
  下的正常/重复 shutdown，以及编辑器事件队列满时仍回收进程、保留最终
  Stopped 状态。自动 watcher 扫描恢复不受此变更影响，仍未实现。


### LSP transport 结束时取消管道读取任务

- 显式终止或释放 transport 时取消其 stdout/stderr 读取任务，避免语言服务器
  已退出但后代进程仍持有管道时，旧读取任务和消息通道继续存活。
- 保留现有关闭 stdin、等待及杀死直接子进程的行为；不声称终止服务器的全部
  后代进程，也不改变客户端自动恢复或 watcher 重新扫描策略。
- 新增真实 shell 子进程回归，验证后代仍持有管道时 terminate/drop 能释放
  stdout 通道并结束两项读取任务。


### 文件快速删除与重建不再被 watched-file 去重吞掉

- 仅对重复的 Changed 通知保留原有 250ms 去重；Created/Deleted 始终按序转发，
  避免快速创建、删除、再创建后语言服务器仍认为文件不存在。
- 创建/删除在按服务器 watcher glob 和事件掩码过滤前清除该 URI 的 Changed
  缓存；只订阅 Changed 的服务器也能收到文件重建后的写入。
- 新增真实 LSP stdio 回归，覆盖同批与跨批重建、被事件掩码过滤的生命周期，以及
  仍然生效的按 URI 写入去重和 glob/工作区边界过滤。

## Unreleased - 2026-10-22

### 原生行末提示与 CodeLens 生命周期

- CodeLens 和 virtual diagnostics 使用截断的单行行末文字；新增
  `User SimpleCCDecorationsChanged` 通知原生宿主刷新显示或清空。
- CodeLens 绑定请求 generation、URI、buffer、changedtick、filetype 和 daemon
  代次；旧菜单、旧回复、空结果和重启不会误用另一份结果的 index。daemon 执行前
  再核对身份，命令返回的编辑也由专属执行事件检查原始上下文。
- 新 Vim 插件可显示旧 daemon 回复，但缺少身份字段时拒绝执行并提示重建 daemon。
- inlay 请求/恢复缓存按 buffer 隔离；关闭提示清理所有 buffer 及待处理回复，
  配置默认关闭时也可通过命令正常开启。inline inlay 仍由 Vim 兼容视图显示。
- 新增真实 Vim 生命周期回归及 daemon cache 身份/乱序/空结果测试。

## Unreleased - 2026-10-04

### 补全前缀不再把字节列当成字符下标

- Vim9 的 `string[n]` / `string[a : b]` 按字符走,`col()` 和 `complete()` 按字节走。
  光标前面只要有一个全角标点,自动补全就把标识符切错:发给 server 的 prefix 是空的,
  菜单替换的字节范围也不对。抽出 `CompletionContext()`,改走 `strpart()` /
  `matchstr('\k*$')`,与 `'omnifunc'` 的 findstart 同一套算法。
- `test/completion_items.vim` 钉住 `x：abc` 与 `x：.abc`。

### 格式化回包不再改你已经跳走的那个 buffer

- `OnFormatting()` 对 `bufnr('%')` 调 `ApplyTextEdits`。`gq` / `:SimpleCCFormat`
  发出去之后一次 `gd` 或切窗口,回包就把当前文件改成刚才那个文件的排版。现在按
  请求 id 记下 buffer 与 changedtick,对不上就丢掉。
- `test/range_requests.vim` 在回包前切到另一个 buffer,断言只有请求方被改。

### 诊断 signs 不再画到名字碰巧匹配的另一个 buffer

- `DisplayDiagnostics()` 用 `bufnr(path)`。`bufnr()` 在精确匹配失败之后把参数当
  正则,于是 `foo.rs` 的 `.` 会匹配已经打开的 `foxrs`,一份打不开的文件的诊断画到
  了诱饵上。改走已经为 workspace edit 准备好的 `BufnrForPath()`。
- `test/diagnostics_store.vim` 打开 `foxrs`、给未打开的 `foo.rs` 发诊断,signs
  必须仍是空的。

### quickfix 列不再量到诱饵 buffer 的行

- `PathLine()` 同样走 `bufnr(path)`,UTF-16 列在错误的那一行上换算,quickfix 的
  `col` 于是指向另一个文件里一个完全不相干的位置。同样改 `BufnrForPath()`。
- 同上测试:短文件 `foo.rs` 的 character 10 必须夹到该行末尾,而不是 20 字节诱饵
  的第 11 列。

### `g:simplecc_diag_sources` 写成字符串不再把诊断全部藏掉

- 文档例子容易写成 `'pyright'`。`index()` 对字符串按字符找,永远匹配不上 server
  名,于是所有诊断消失;`:SimpleCCHealth` 的 RUNTIME 段对它 `join()` 直接 E730。
  现在字符串当单元素列表,其它非列表值当没设。
- `test/diagnostics_store.vim` / `test/health_doctor.vim` 覆盖这两种入口。

### `:SimpleCCHealth` 不再把同龄或未知 mtime 的 daemon 说成"更新"

- `built > 0 && newest > built` 为假就报 `daemon is newer than every plugin
  source`。时间戳相等(刚编译完)、或 `getftime()` 失败,都走了这句。分开说
  "as new as" 和 "mtime is unknown"。

### `g:simplecc_tagfunc_timeout = 0` 不再被抬成 50ms

- `'tagfunc'` 用 `max([50, timeout])`,0 本意是"立刻退回 tags 文件",却仍发一次
  定义请求并等 50ms。0 现在直接 `v:null`,线上一个请求都不发。

### 非数字的 debounce 不再在第一下按键抛 E1013

- `timer_start(g:simplecc_change_delay)` 和补全/resolve 的 delay、以及
  `max([0, g:simplecc_request_timeout])` 都假定选项是数字。vimrc 里写 `'off'`
  或 `'fast'` 时,第一次改动、第一次补全、甚至 `:SimpleCCHealth` 都会中止。
  抽出 `ConfNumber()`,类型不对回落到默认值,0 仍是合法 delay。

### 含全角字符的行上,snippet 不再切错 word

- `ExpandSnippet()` 用字符切片拼 `new_line`,却用 `col()` / `len(word)` 当字节。
  标识符前面有全角标点时,替换范围把前缀吃掉。主路径改 `strpart()`,解析循环改
  `strcharpart()` + `strchars()`,tabstop 的 `start` 按字节算,与 `cursor()` 一致。
- `test/vim9_smoke.vim` 在 `x：abc` 上展开 `Y${1:z}`,断言结果是 `x：Yz`。

### 切走 buffer 之后选中的 code action 不再发给错误的 languageId

- `OnCodeAction()` 在回包时用当时的 `BufFt()` 填 `executeAction`。请求从 rust
  文件发出、回包时已经站在 markdown 里,动作就被交给一个从没听过它的 server。
  现在 `languageId` 在发送那一刻按请求 id 记下。
- `test/range_requests.vim` 在回包前切到 markdown,断言记下的仍是 rust。

## Unreleased - 2026-09-28

### 重新 source 一次 vimrc 之后,`:SimpleCCInstall` 的补全不再失效

- 插件管理器在 vimrc 被重新 source 时会把 `plugin/` 再 source 一遍。
  `plugin/simplecc.vim` 有 `g:loaded_simplecc` 守卫,什么都不会重新定义——但普通的
  `vim9script` 在走到守卫的 `finish` 之前,就已经把脚本里所有的 script-local 函数
  删掉了,而第一次加载时定义的命令还在。`:SimpleCCInstall` 的
  `-complete=custom` 指向的 `SimpleCCInstallComplete()` 因此消失,之后按 Tab 报
  E117。首行改为 `vim9script noclear`。
- 新增 `test/plugin_reload.vim`:把脚本 source 两遍,断言 script-local 的函数一个
  不少,并且补全仍然给出候选。

## Unreleased - 2026-08-05

### SimpleCC 独占远程工作区的生命周期

- SimpleRemote 不再替 SimpleCC 跑 `:SimpleCCRestart` / `:SimpleCCStop`,也不再
  轮询 `g:simplecc_status` 去调 `simplecc#OnBufOpen()`;它只发事件,SimpleCC 自己
  决定要不要动。于是一次工作区切换不再是"断开重启一遍本地 server、连上再重启
  一遍远程 server":`SimpleRemoteDisconnected` 的 `reason` 是 `reconnect` 时什么
  都不做,daemon 继续服务旧工作区直到新的被宣布;`SimpleRemoteConnected` 带来的
  如果是已经在服务的那个 generation(`g:simpleremote_workspace.id`),同样什么都
  不做。投影挂载(`SimpleRemoteWorkspaceChanged`)改的是路径怎么拼,不是 server
  跑在哪,故意不重启。
- `remote://` buffer 是 `BufReadCmd` 异步填的,`BufReadPost` 从不触发。现在
  `User SimpleRemoteBufferRead` 到达时把 buffer 挂到 server 上(有 window 就
  `win_execute`,隐藏的直接 `SendDidOpen`),并唤醒一切在等这份内容的人。

### 远程跳转不再落在 1:1

- `edit remote:///…` 之后 buffer 只有一行空行,`cursor()` 会把每一次定义、引用、
  showDocument 和 quickfix 跳转都夹到第 1 行第 1 列。`DeferRemoteCursor()` 在读
  还没回来时挂一个一次性的等待者,内容到了再按真实那一行换算 UTF-16 列。
  quickfix 条目把 LSP 列存进 `user_data`,`<CR>` 进入未读文件时用的是它,不是
  读不到文件时那个"估算"列。
- 工作区根之外的定义(stdlib、site-packages、`~/.cargo/registry`)以前会被当成
  本地绝对路径打开——打开的要么是空文件,要么是同名的另一个文件。现在
  `UriToPath()` 在有远程工作区时把根之外的路径映射成 `remote://`,投影模式下也
  一样:那些路径本来就不在挂载点里。

### 远程文件上的 workspace edit 真的能改

- `OnApplyEdit()` 改成续延循环:没有 buffer 的 `remote://` 文件先等
  `SimpleRemoteBufferRead`,再套用编辑——以前是 `bufload()` 之后立刻改那一行空
  buffer,读回来的内容随后被 `read result ignored because the buffer changed`
  丢掉,文件内容就此报废。create/rename/delete 走 `g:SimpleRemoteExecute()` 在
  远端执行(`mkdir -p`/`: >`/`mv -f`/`rm`),rename 前先把未保存的改动写回去、
  之后把 buffer 重定向到新名字。server 只在整批结束时被回复一次。

### 远程配置、远程文件变更、远程探针

- `workspace/reloadConfiguration` 增加 `remoteConfig`,Rust 侧用 `Config::parse`
  接住。以前的热重载在**本地**文件系统上按远程根路径找 `simplecc.json`,找不到
  就悄悄退回本机的 `~/.config/simplecc/simplecc.json`。`:SimpleCCConfig` 现在打
  开远端那份(虚拟模式下是 `remote://` buffer,必要时先在远端创建),保存它会让
  SimpleRemote 重新抓取并发 `SimpleRemoteConfigChanged`,由此热重载。
- 新增 `workspace/didChangeWatchedFiles` 请求:远程工作区没有文件系统 watcher,
  远程树、上传、API 写入产生的增删改以前对 language server 完全不可见。
  `SimpleRemoteFilesChanged` 现在按 LSP FileChangeType 转发给每个 client。
  `BufUri()` 优先用 `b:vimrc_remote.path`,这样远程树里的重命名不会让 buffer 继
  续用旧 URI 发 didChange。
- 没有 `:SimpleCCPython` 选择时,远程工作区用 SimpleRemote 运行时探针找到的
  解释器与 pyright;探针晚于 daemon 就绪时,只有当它真的改变了这个选择,
  `SimpleRemoteRuntimeReady` 才重启。

### 只把该发的 buffer 发出去,健康报告说远程的事

- `remote://` buffer 只在连接存在、且 `b:vimrc_remote.generation` 等于当前
  `g:simpleremote_workspace.id` 时才发给 server:断开后不会把上一台主机的文件
  喂给本地 server,换主机后也不会把旧 buffer 重放给新连接。`&buftype` 不是空或
  `acwrite` 的 buffer(quickfix、terminal、prompt)一律不发。
- `:SimpleCCHealth` 增加 REMOTE 段(工作区与 generation、投影模式、runtime 与
  协议、探针结果、生效的 Python 选择);CONFIG 段在远程时校验的是远端 JSON,不
  再对跑在另一台机器上的命令做 `executable()` 判断、也不再建议 `:SimpleCCInstall`;
  CONTEXT 段不再把 `remote://` 的 `acwrite` buffer 说成"special buffers are never
  sent"。`:SimpleCC` 追加 `g:SimpleRemoteStatusline()`。
- `test/remote_paths.vim` 与 `test/remote_lifecycle.vim` 覆盖两种模式的路径映射、
  事件驱动的挂载与延迟跳转、远程 workspace edit、配置热重载与健康报告;Rust 侧
  补了 `remote_command()` 的 argv 与两个新请求的反序列化测试。

### 连着远程时,本地 buffer 不再被当成远端文件

- 工作区连着的时候每个 language server 都跑在主机上,所以现在只有主机上的文件
  会发出去:属于本次连接的 `remote://` buffer,或投影模式下挂载点里的本地文件。
  只存在于这台机器上的 buffer(`~/scratch.py`、另一个项目、本地配置文件)不再
  发给远端 server——以前会发,而 server 回答的 `file:///home/…/scratch.py` 又被
  `UriToPath()` 当成远端路径映射成 `remote:///home/…/scratch.py`,于是在这个
  buffer 里按 `gd` 会跳进一台主机上并不存在的远程文件,诊断走的是同一条路。
  断开之后 daemon 重启,这些 buffer 照旧由本地 server 服务。
- `:SimpleCCHealth` 的 CONTEXT 段直说这件事:连着远程时本地文件会被标成
  `local file: outside the remote workspace`,而不是只留下一句
  `document: never opened on the server`。

### 本地 buffer 自己的 URI 不再被映射成 remote://

- 工作区根之外既住着 server 从主机上报的路径(stdlib、site-packages、
  `~/.cargo/registry`),也住着这台机器上每一个普通的本地 buffer(`~/scratch.py`、
  本地配置文件、另一个项目的 checkout)。“根之外一律 `remote://`”这条规则是为前
  者写的,却把后者一并吞了:本地 buffer 自己的 `file:///home/…/scratch.py` 被
  daemon 原样回传(诊断、定义、workspace edit)时会被当成主机上的路径,于是在这
  个 buffer 里 `gd` 会跳进 `remote:///home/…/scratch.py`——主机上并不存在的文
  件;它的诊断也被存进 buffer 永远不会去查的那个 key 下。
- 现在只有当这个编辑器自己就持有那个文件时,路径才算本地:存在同名 buffer,加载
  着的,或者列在 buffer 列表里但已卸载的(`nohidden` 下打开另一个文件就会卸载
  它)。`:bdelete` 掉的 buffer 不算,只是顶着文件名的 scratch pane(`buftype` 既
  非空也非 `acwrite`)也不算。其余照旧映射成 `remote://`,根以内的路径更是一律属
  于工作区,不会因为本地存在同名文件而改变。
- `test/remote_paths.vim` 覆盖两个方向:本地 buffer 的 URI 映射回它自己,根外的
  主机路径(stdlib)与根内的路径仍是 `remote://`;投影模式、已卸载、`:bdelete`
  之后、`nofile` 这几个边界也在内。`test/remote_lifecycle.vim` 端到端跳一次:本
  地 buffer 里的定义跳转停在这个 buffer 里,不再另开一个 `remote://` buffer。

### 探针里的非字符串值不再让 initialize 半路夭折

- `EffectivePythonSelection()` 先把探针值赋进 string 变量、再检查类型,类型不对
  时抛的是 E1012,底下那句 `if type(python) != v:t_string` 永远轮不到执行;
  `HealthRemote()` 用 `==#` 直接比较未定型的值,抛 E1030。前者由
  `SendInitialize()` 调用,一抛异常 daemon 就再也不会 ready。现在两处都先读进
  未定型变量、判过类型再用(`ProbeString()`)。
- SimpleRemote 在探针启动的那一刻就把 `runtime_probe` 播成 `{status: -1}`,
  `empty(probe)` 因此判不出"还没跑完":连上后的头一秒里 `:SimpleCCHealth` 会说
  `remote python: (none found)`,还建议去 `:SimpleCCPython` 指一个,而
  "not run yet" 反倒只有完全没装 runtime 的人看得到。`ProbePending()` 现在把只
  带一个负 `status` 的探针也算作还没回答。

### 调用/类型层级的列跟其它列表一样准

- `callHierarchy/incomingCalls`、`outgoingCalls` 和类型层级的 quickfix 条目没带
  `user_data.character`,`QfEnter()` 只能把字节列当 UTF-16 列反推。列表是在目标
  buffer 还加载着的时候建的(那时是真实字节列),而 buffer 之后可能被卸载或被
  workspace edit 换掉,`<CR>` 于是落在符号后面很远的地方。三个生产者现在都带上
  LSP 列,并和其它列表一样绑上 SimpleCC 的 `<CR>`——因此也会等 `remote://`
  buffer 读完再放光标,跳转后关闭列表,与引用/诊断列表一致。

### 原生扩展点只接管真正有 server 的 buffer

- `gq` 在没有 language server 的 filetype 里什么都不做了。`SendDidOpen()` 会给
  每个有 filetype 的 buffer 装上 `'formatexpr'`,而 `ServerSupports()` 问的是
  "session 里有没有任何 server 支持这个能力"——于是一个跑着 rust-analyzer 的
  会话让 markdown buffer 里的 `gq` 也交给了 SimpleCC,`FormatExpr()` 返回 0
  (告诉 Vim "我处理了"),请求却发给了一个从没听说过 markdown 的 daemon。
  Vim 跳过了自己的换行,段落原样不动。`'tagfunc'` 同理,还会白等一个
  `g:simplecc_tagfunc_timeout`。
- daemon 的 `serverStatus running` 事件现在带上该 server 配置的 `filetypes`
  (`stopped` 一直都带),Vim 侧据此按 filetype 判断"这个 buffer 到底有没有
  server":`ServersFor(ft)` 决定要不要装这三个选项,`ServerSupports(feature, ft)`
  只看服务该 filetype 的 server。doc 里"the buffer has no server"这句承诺
  终于是真的了。
- server 通常在触发它的 buffer 打开之后才就绪,所以 `running` 到达时会回头给
  已加载的 buffer 补上选项。老 daemon 不发 `filetypes` 时行为不变。
- inlay hint 的视口范围少要一行:`endLine` 是开区间(daemon 转成
  `{line: endLine, character: 0}` 的 LSP range),传"最后一行的下标"会把该行
  上的 hint 全部丢掉——包括每个文件的最后一行。
- `:SimpleCCHealth` 连开两次会抛 E95 并留下一个空窗口:第二次的 `:file` 撞上
  还开着的同名 buffer。现在复用那个窗口。

### 每个值得绑键的命令都有 `<Plug>` 目标

- 44 个命令里只有 17 个有 `<Plug>` 目标。选区展开/收缩、文档高亮、签名帮助、
  调用与类型层级、code lens、折叠、工作区符号与实时符号搜索都没有,于是
  `g:simplecc_no_default_maps = 1`(文档里推荐的"自己掌控按键"的做法)的用户
  只能靠敲完整命令名来用这半个插件。现在补齐,并在 doc 与 README 里列全。
- `workspace-symbol` 与 `workspace-symbol-live` 用 `:` 而不是 `<Cmd>`:两者都会
  `input()` 提示,而 `<Cmd>` 映射执行期间 textlock 生效,`input()` 会抛 E1105。
- `test/native_options.vim` 断言这 33 个 `<Plug>` 目标逐个存在。

### 文档同步跟着 buffer 走,不再跟着"当前 buffer"走

- `s_change_timer` 是一个全局定时器,回调里的 `SendDidChange()` 读的是*当前*
  buffer。在 a.rs 里打完字、在 `g:simplecc_change_delay`(120ms,一次 `gd` 或
  `<C-^>` 远远够不到)之内跳到 b.rs:定时器给 b.rs 发了一条它没有产生的
  didChange,白白吃掉一个 version,而 a.rs 的编辑一次都没发出去。服务端会一直
  按 a.rs 编辑前的文本回答补全、hover 和诊断,直到它再次被编辑、被保存,
  或者在里面触发一次补全。
- 改成每个 buffer 一个定时器(`s_change_timers: bufnr -> timer`),
  `SendDidChange(bnr)` 的每一次读取都针对那个 buffer(`getbufline`、
  `getbufvar('changedtick')`、`listener_flush(bnr)`),不再有"当前 buffer"。
  `BufLeave` 会把待发的编辑立刻冲掉 —— 离开 buffer 正是它们此前被丢掉的时刻;
  `BufWritePost` 也先冲一次,否则 didSave 声称保存的正是服务端没见过的那些编辑。
- `test/change_sync.vim`:定时器排好之后切走,断言发出的 didChange 属于排队的
  那个 buffer 且带着它的文本,而被切到的那个 buffer 不能收到 didChange;
  在防抖窗口内 `:buffer` 离开必须冲掉待发编辑;两个 buffer 各自的定时器互不
  取消。改动前四条断言全灭。

### `:SimpleCCHealth` 变成真正的体检

- 此前它把十来行 echo 到消息区,内容基本是"守护进程在不在跑",而且把
  `~/.simplecc.json` 说成用户配置 —— 那是一个它从来不读的文件。现在报告渲染
  到 `buftype=nofile` 的 scratch buffer,每行都是
  `[LEVEL] 事实 — 该怎么办`,分五节:ENVIRONMENT / BINARY / CONFIG /
  RUNTIME / CONTEXT。
- BINARY 节里是这套插件最常见的故障:插件管理器更新了 Vim 文件,旁边的
  `lib/simplecc-daemon` 从来没重新编译过,两半说着不同的协议,而唯一的症状是
  某个功能安静地什么都不做。现在直接比较守护进程的 mtime 与
  `src/**/*.rs`、`Cargo.toml`、`autoload/**/*.vim`、`plugin/*.vim` 里最新的一个,
  过期就报 ERROR 并给出 `run ./install.sh, then :SimpleCCRestart`。
- CONFIG 节校验真正生效的那个配置文件(`ActiveConfigPath()`):JSON 能不能解析、
  `g:simplecc_config_path` 指的文件在不在、每个 `languageServers` 条目有没有
  `command` / `filetypes`,以及 command 到底能不能解析 —— 除了 $PATH 还会查
  `:SimpleCCInstall` 装到的托管目录,那里的服务端不在 $PATH 上却完全正常。
- CONTEXT 节回答"为什么在我的文件里没反应":buftype、filetype、这个 buffer 有
  没有被 didOpen 过、服务端看到的 changedtick 与当前是否一致、以及
  `omnifunc`/`tagfunc`/`formatexpr` 当前指向哪里。
- `test/health_doctor.vim`:五个小节都在;把假守护进程 `touch` 到 2001 年必须
  报"比插件旧"并带上 install.sh,`touch` 到明天必须不报错;JSON 语法错、
  command 不可执行(且提示里带服务端名字)、缺 `filetypes`、缺 `command`、
  `g:simplecc_config_path` 指向不存在的文件,各自都有对应的一行;以及报告确实
  落在一个不可编辑的 scratch buffer 里。

### omnifunc / tagfunc / formatexpr 接到语言服务器上

- 这个插件的能力此前只能通过它自己的命令和映射触达。`<C-x><C-o>`、`<C-]>`、
  `gq` —— Vim 用户不看 README 也会按的三个键,也是 tag stack、`completeopt`、
  `formatoptions` 和一堆第三方插件赖以工作的接口 —— 表现得就像根本没装 LSP
  客户端。现在 `didOpen` 发出的那一刻(即"这个 buffer 确实有服务端"的时刻)
  会把 `omnifunc` / `tagfunc` / `formatexpr` 指过去。
- 每个钩子在做不到更好时都把键还给 Vim:守护进程没跑、buffer 没有服务端、
  服务端没声明对应能力、或者 `tagfunc` 拿到的不是光标下的标识符。因此守护
  进程挂掉时退化成关键字补全、tags 文件和内建格式化,而不是一个死键。
  插入模式下由 `formatoptions` 的 a/t 触发的自动折行永远走 Vim 自己的实现,
  不会每敲一个字符就往服务端跑一次。
- `tagfunc` 必须同步返回列表,这是插件里唯一一处等待:走
  `core#Request()`(而不是 `SendWithCb()`,后者会让 `OnDefinition()` 也跳一次,
  而在 tagfunc 里跳窗口是 E1299),`sleep` 让 channel 回调得以运行,超时由
  `g:simplecc_tagfunc_timeout`(默认 1000ms)封顶,超时即回落到 tags 文件。
  返回行号而不是搜索模式:服务端给的位置本来就是精确的,再搜一次名字会在
  同名多处的文件里找错地方。
- 为此 `serverStatus running` 事件带上服务端能力(守护进程新增
  `LspClient::editor_capabilities()`)。Vim 无法同步询问一个运行中的服务端,
  而 `formatexpr` 必须在发请求*之前*就知道对方是否支持 rangeFormatting ——
  否则 rust-analyzer 这类不支持的服务端会让 `gq` 从"重排注释"变成"报错"。
  能力表为空(旧守护进程)一律按"支持"处理,行为与此前一致。
- 新增 `g:simplecc_native_options`(0 不设 / 1 仅在 buffer 自己没设时设 /
  2 总是覆盖,默认 1)与 `g:simplecc_tagfunc_timeout`。
- `test/native_options.vim`:三个选项在附着时被设上、`<C-x><C-o>` 确实发出了
  completion 请求、`<C-]>` 从服务端拿到 tag 条目而手打的 `:tag` 与插入模式
  补全回落到 tags 文件、服务端不支持 rangeFormatting 时 `gq` 必须还给 Vim、
  旧守护进程不上报能力时不能一刀切关掉、以及守护进程停掉后三个钩子都还给 Vim。

### inlay hint 按视口请求,语义高亮批量落属性

- `textDocument/inlayHint` 本来就是范围请求,而这里每次都填 `0 .. line('$')`。
  两万行的文件里,服务端要为整篇计算 hint,这个进程要把它们全部解码并逐条
  `prop_add()`,只为渲染屏幕上那二十来条。现在请求视口上下各
  `g:simplecc_inlay_margin`(默认 100)行,滚动时由 `WinScrolled` 补齐 ——
  `OnWinScrolled()` 此前只在开了语义高亮且文件够大时才做事。
- 语义高亮改用 `prop_add_list()`:按属性类型攒好位置,每种类型一次调用,
  取代每个 token 一次 `prop_add()`(每次还各带一个 try/catch)。5000 行的
  Rust 文件一次回复几万个 token,那正是每次编辑后卡顿的来源。批量调用是
  全有或全无的,因此失败时逐条回退,不会因为一个越界位置丢掉整类高亮。
- inlay hint 不能同样批量:`prop_add_list()` 明确不支持 `text` 字段,而且不是
  报错而是静默忽略 —— 照搬会让每条 hint 的文字凭空消失。这一点写在代码注释里。
- `test/viewport_hints.vim`:两千行文件里跳到第 1000 行,断言请求范围既不从
  文件头开始也不到文件尾;`g:simplecc_inlay_margin = 0` 时正好是视口;滚动会
  重新请求;以及一次回复里同类型的多个 token 必须全部落到属性上(批量写错时
  只会剩第一个)。改动前前三条断言全灭。

### workspace edit 支持文件的新建 / 重命名 / 删除

- 服务端发来的 `documentChanges` 里只要出现一个资源操作,守护进程就整条拒绝
  (`resource create/rename/delete operations are not supported`),于是
  rust-analyzer 的 "move to submodule"、TypeScript 的 "move to a new file"、
  以及所有连带改文件名的 "rename symbol" 全部什么都不做 —— 连改好的那部分
  文本编辑也一起丢掉。更早一步:客户端能力里从未声明
  `workspace.workspaceEdit.resourceOperations`,服务端因此本来就不该提供这
  类重构,能收到已经算是服务端宽容。
- 客户端能力补上 `resourceOperations: [create, rename, delete]` 与
  `failureHandling: abort`;`WorkspaceEdit` 新增按线序排列的 `operations`,
  把资源操作与文本编辑放在同一条时间线上 —— 顺序是有含义的:重命名重构先改
  文件内容再挪文件,反过来就会写进一个已经不存在的路径。原有的扁平
  `changes` 字段保留不变,因此 Vim 端比守护进程新或旧都不会失败。
- Vim 端按序执行,任何一步失败即停止并把失败原因回给服务端。`create` 只有在
  服务端明写 `overwrite` 时才会覆盖已存在的文件;`rename` 会先把未保存的
  buffer 落盘,再把窗口里的 buffer 换成新路径(否则下一次 `:write` 会把刚被
  挪走的文件重新写回来);`delete` 会 wipe 掉对应 buffer,`BufUnload` 顺带把
  `didClose` 发出去。新增 `g:simplecc_resource_operations`(默认 1)可整体
  关掉,关掉时整条 edit 报失败而不是只应用一半。
- 顺带修掉两个一直存在的问题:`bufnr({path})` 是按*模式*匹配的,路径里带
  `.` `*` `[` 的文件会匹配不到自己或匹配到别人,现在一律走
  `BufnrForPath()` 逐字比较;多文件 edit 不再用 `:edit` 打开目标文件 ——
  那会把用户的窗口拖到重构最后碰到的那个文件上,而且当前 buffer 刚被同一条
  edit 改过时会直接 E37 失败,改用 `bufadd()` + `bufload()`。
- `test/resource_operations.vim`:重命名重构(改 importer + 挪文件 + buffer
  跟着换名)、create 后紧跟一条填充 edit、`ignoreIfExists` 不许截断已有文件、
  delete 连带 wipe buffer、不存在的删除目标要报错、`g:simplecc_resource_operations = 0`
  必须整条拒绝、以及只发 `changes` 的旧守护进程仍然可用。改动前前四条断言全灭。

### code action 的 context.diagnostics 真的送到服务端

- 编辑器发出的是扁平的 `DiagnosticItem` 形状(`line`/`character`/`end_line`/
  `end_character`),而 `lsp_types::Diagnostic` 要求嵌套且必填的 `range`;
  守护进程此前直接 `from_value::<Vec<Diagnostic>>(...).unwrap_or_default()`,
  于是解析以 ``missing field `range` `` 失败后被 `unwrap_or_default()` 吞掉,
  转发给服务端的永远是 `"context": {"diagnostics": []}`。上一版“选中范围后
  quickfix action 能出现”的说法因此只兑现了 `refactor.extract` 那一半。
- 新增 `types::parse_context_diagnostics()`:扁平形状转成 LSP 形状,已经是
  LSP 形状的条目原样透传,数字形态的 `code` 还原为数字;无法解析的条目写到
  stderr 而不是静默丢弃,下一次形状不匹配不会再无声无息。
- 新增三个单元测试,直接喂入 `RangeDiagnostics()` 产生的那串 JSON,
  跨越 Vim 与守护进程的边界锁死这一类 bug。

### `:SimpleCCStop` 会取消已排队的自动重启

- 守护进程意外死亡后 core 会排一个退避重启定时器;此时 `:SimpleCCStop` 因为
  `!IsRunning()` 提前返回,永远走不到唯一能取消该定时器的 `core#Stop()`,
  于是守护进程照常复活。崩溃循环里退避会涨到 5000ms 上限,而那正是用户最
  可能去按 `:SimpleCCStop` 的时刻。现在无论进程是否在跑都会调用
  `core#Stop()`(无 job 时它本就安全空转),并把状态清空。
- `test/daemon_restart.vim` 增加一段:连续崩溃把退避拉宽到 800ms,在窗口内
  调用 `simplecc#Stop()`,断言两秒后守护进程仍然是停的。

### code action 与格式化支持范围

- `:SimpleCCAction` 与 `:SimpleCCFormat` 加上 `-range`。选中若干行再调用时,
  code action 会带上真实范围与范围内的诊断作为 `context.diagnostics` —— 这是
  `refactor.extract`(提取函数、提取变量、TypeScript 的 move to a new file)
  以及绑定在诊断上的 quickfix action 能出现的前提;此前请求永远是
  `end_line == line` 且 `diagnostics: []`,这一整类重构根本无法触达。
- 新增 `textDocument/rangeFormatting`(守护进程 `Request::RangeFormatting` +
  `LspClient::range_formatting`),按服务端能力位判断;不支持时明确报错,而不是
  悄悄把整个 buffer 重排。不带范围的调用行为完全不变。
- `:SimpleCCSelExpand` / `:SimpleCCSelShrink` 也加上 `-range`:从上一次展开
  留下的可视选区里再次调用,不会再因为 Vim 自动插入的 `'<,'>` 而抛 E481。
- 新增 visual 模式的 `<Plug>(simplecc-code-action)` / `(simplecc-format)`,
  以及 normal + visual 的 `<Plug>(simplecc-selection-expand)` /
  `(simplecc-selection-shrink)`;默认 `<leader>ca`、`<leader>fm` 现在同时映射
  到 visual 模式。
- 修正文档漂移:README 与 help 一直写着 `<leader>f`,实际映射是 `<leader>fm`;
  README 命令表补上 `:SimpleCCHealth`。
- 新增 `test/range_requests.vim`,用记录请求的 fake daemon 断言无范围与有范围
  两条路径各自发出的报文,并回归 E481。

### 空回复现在会清除,而不是被忽略

- inlay hint 与 semantic token 的空回复此前都在 `prop_remove` 之前提前 return。
  把 `let x = compute();` 注释掉,`: i32` 会留在注释上,而且 `RestoreInlayHints()`
  每次 `CursorHold` 都会从缓存里把它重新贴回去;全选删除后,已删除代码的
  semantic token 高亮同样留在 buffer 里。
- `:SimpleCCSemanticTokens` 与 1000ms 防抖后台刷新现在区分开来:只有用户主动
  发起的请求才会往消息行写 `No semantic tokens`,后台刷新不会再制造
  hit-enter 提示。
- 新增 `test/stale_props.vim` 回归两种空回复与缓存恢复路径。

### 守护进程交给 simplecore 托管

- 进程生命周期改由已经 vendored、sha256 锁定并有回归测试的
  `autoload/simplecc/core.vim` 负责。此前 `OnBackendExit` 只在
  `:SimpleCCRestart` 已经排队时才重启,被 OOM kill 或 panic 掉的守护进程永远
  不会回来:之后每个 `gd`/`K`/`<leader>ca` 都只回答 `[SimpleCC] not initialized`,
  补全悄悄退化成 buffer 词。而 `doc/simplecc.txt` 早就在承诺指数退避重启和
  crash-loop 断路器 —— 现在这些承诺是真的了。
- 守护进程恢复后会自动重放 `initialize` 与所有已打开 buffer 的 `didOpen`,
  整个 LSP 会话在用户无感知的情况下重建。
- 带回调的请求改走 `core#Request()`,有超时:卡死的守护进程不再让回调永远悬空。
- `:SimpleCCStop` 仍然先发 `shutdown` 并等待 ack 再终止进程,语言服务器不会被
  遗留成孤儿进程;ack 超时 2 秒后照样终止,不会挂住命令。
- 新增 `g:simplecc_auto_restart`、`g:simplecc_max_restarts`、
  `g:simplecc_request_timeout`。
- `:SimpleCCHealth` 现在直接输出 supervisor 的 uptime / crash / restart /
  断路器状态,并改为报告 `ActiveConfigPath()`(此前报的 `~/.simplecc.json`
  是一个插件根本不会读的路径)。
- 新增 `test/daemon_restart.vim` 与 `test/fake_daemon_crash.sh`:守护进程在
  会话中途非正常退出后,不做任何用户操作,`g:simplecc_status` 必须自己回到
  `ready`;并覆盖 `g:simplecc_auto_restart = 0` 与显式重启。

### 诊断按路径与来源服务器存储

- 诊断改用解析后的文件路径作 key。此前用的是语言服务器发来的 URI 原文,而
  Vim 的 `PercentEncodePath()` 会转义 `A-Za-z0-9-._~/:` 之外的一切,Rust `url`
  crate 却放过 `@ ( ) + , ; = & ' ! $ *`,于是同一个文件落进两个桶:sign 和
  virtual text 照常渲染(它们走 uri → path → bufnr),但 `simplecc#DiagCounts()`、
  `:SimpleCCDiagnostics`、`:SimpleCCDiag`、`[d`/`]d` 对任何
  `node_modules/@types/...` 之类的路径一律回答"没有诊断"。
- 诊断事件开始携带 `server` 字段,存储结构变为 `path -> server -> items`。
  一个 filetype 配两个服务器(pyright + ruff-lsp)时,双方的诊断不再互相覆盖;
  某个服务器重新发布只替换它自己那一份。pull diagnostics 也归到同一个来源,
  不会与 push 的结果重复入列。
- 新增 `g:simplecc_diag_sources`(默认 `[]` 即全部),可在不停用服务器的前提下
  只显示指定来源的诊断;`:SimpleCCHealth` 会列出当前的发布方与过滤器。
- 新增 `test/diagnostics_store.vim`:用含 `@()+,;=&'!$*` 的真实路径回归编码
  分歧,并覆盖双服务器共存、单服务器清空、来源过滤与 buffer 关闭清理。

### 补全排序遵循服务端意图

- 守护进程现在按 `sortText` 排序之后再截断到 `maxItems`。此前是按服务端数组
  顺序直接截断,而 rust-analyzer / gopls / tsserver 的相关度全部编码在
  `sortText` 里,于是被丢掉的往往正是最相关的候选,留在菜单里的第一项近乎随机。
- Vim 侧开始使用 `filterText`:当它与实际插入文本不同(postfix 补全、属性补全)
  时给该项加上 `equal`,Vim 自己的前缀过滤不会再在下一次按键时把它删掉。
- `preselect` 项被移到菜单首位,该次菜单去掉 `noselect`,`<CR>` 可直接接受。
- 新增 `g:simplecc_complete_sort`(默认 1)可整体退回原先的行为。
- 新增 `test/completion_items.vim` 与 `lsp::types` 单测,覆盖排序、截断、
  `filterText` 与 `preselect`。

### 精确级别诊断导航

- `:SimpleCCNextDiag [severity]` / `:SimpleCCPrevDiag [severity]` 可临时只在
  `error/warning/info/hint` 中跳转，也可显式用 `all` 浏览全部诊断；无参数仍完全
  沿用 `g:simplecc_diag_min_severity` 的可见范围。
- 非法级别会原地报错而不移动光标；位置相同的诊断增加稳定 tie-break，回绕结果
  不再依赖 Vim `sort()` 的非稳定顺序。

### 按需诊断详情

- 新增 `:SimpleCCDiag` 与 `<Plug>(simplecc-show-diagnostic)`:即使关闭自动
  diagnostic float,也可显式查看当前行的全部可见诊断,完整展示 severity、source、
  字符串或整数 code,并保留多行 message。
- 手动与 `CursorHold` 自动浮窗现在复用 `g:simplecc_diag_min_severity`,多条诊断按
  severity、位置稳定排序;隐藏的 info/hint 不会只在浮窗里意外重现。
- fake-daemon 冒烟测试覆盖 source/code 类型归一、按需弹窗与严重级过滤。

### 诊断工作流升级

- `:SimpleCCDiagnostics[!] [severity]` 现在同时覆盖两种常用视角:无 `!` 保持
  向后兼容,打开当前 split 自己的 location list;加 `!` 汇总客户端当前已知的
  全工作区诊断到 quickfix。可用 `all/error/warning/info/hint` 做精确严重级筛选,
  结果按路径与位置稳定排序。
- 筛选结果为空时也会替换并清空对应 location/quickfix list,不会把上一次的
  旧诊断留在界面上伪装成新查询结果。
- `[d`/`]d` 现在与 `g:simplecc_diag_min_severity` 的可见范围一致,能在同一行的
  多个诊断间按 UTF-16 位置移动,并按排序后的首尾正确回绕。此前会跳进已隐藏的
  hint/info,同一行诊断也无法逐个访问,向前回绕还依赖服务端原始顺序。
- Vim 冒烟测试通过真实 fake-daemon `diagnostics` 事件覆盖当前文件/工作区筛选、
  location list/quickfix 分流以及可见严重级导航。

### 全套统一

- `.simplecore/` 回来了。10 个仓库里的 supervisor(`autoload/<plugin>/core.vim`
  与三个测试文件)本来就是一套 vendored bundle,但源头目录早已丢失,而每个
  Makefile 都还在引用 `../.simplecore/vendor.sh`。现在 bundle 有了源头,而且
  每个仓库带一份 `.simplecore.manifest` 记录各文件的 sha256,`make core-verify`
  会校验它,`check` 依赖它——手改 vendored 文件会在改它的那个仓库里直接失败,
  不需要 `.simplecore/` 在场。
- 安装器抽成共享的 `install-common.sh`,各仓库的 `install.sh` 只剩配置。
  由此补齐的能力:构建前检查 cargo/rustc 与 MSRV(此前 3 个仓库缺,用户看到的
  是一屏 trait 解析错误);原子替换(此前 2 个仓库是就地覆写,Vim 还开着旧 daemon
  时会 ETXTBSY);Windows 的 `.exe` 后缀;安装前用 `--self-test` 验证刚构建的
  二进制;以及生成 helptags。
- `make check` 现在是每个仓库统一的完整门禁。simplemarkdown 与 simpleminimap
  此前叫 `make test`,旧名字保留为别名。
- daemon 的命令行统一为 `--version` / `--help` / `--self-test`。

### 工具链

- `rust-version` 统一到 1.88(此前 1.85 与 1.88 各半)。实测:1.88 能构建全部
  10 个仓库,1.85 只能构建 5 个。
- `cargo update`:全部为补丁级更新。

  注意:这次更新让 `ignore` 从 0.4.27 升到 0.4.30+,而后者用了 let-chains。
  simplefinder 与 simpletree 此前声明的 1.85 在更新前是真实可用的,更新后不再成立
  ——这是这次依赖刷新付出的代价,不是发现了旧的错误声明。
- MSRV 提到 1.88 后,clippy 的 `collapsible_if` 开始建议用 let-chains 合并
  (该 lint 受 MSRV 门控)。已按建议合并,语义不变。

### 本插件

- `--version`/`--help`:此前 daemon 会把任何参数当成没有参数,`--version`
  的结果是直接启动一个 daemon 而不是打印版本。
- `--self-test`:校验内置语言服务器表自洽——每个 server 声明的 filetype
  都必须能解析回一个 server。解析不回来意味着那个 filetype 静默地没有补全。

### 性能:缓冲区词补全

补全在插入模式下每次按键都会跑,而 `CollectBufferWords()` 过去会把整个 buffer
读进来并逐行做关键字切分。前缀匹配不到任何词时提前退出永远不触发——而"匹配不到"
恰恰是敲一个新标识符时的常态。60000 行的文件实测:

| | 优化前 | 优化后 |
|---|---|---|
| 前缀有匹配 | 6.78 ms | **0.39 ms** |
| 前缀无匹配(敲新名字) | **968 ms** | **1.54 ms** |

- 加子串预筛:以 `prefix` 开头的词只可能出现在包含 `prefix` 的行上,所以先用
  `stridx()` 排除绝大多数行,不必为它们付出正则切分的代价。结果与逐行切分完全
  一致,而"无匹配"场景快 12 倍。
- 扫描有上界:新增 `g:simplecc_complete_buffer_max_lines`(默认 2000),从光标向
  两侧展开,所以被截掉的只会是离光标最远的候选。此前无论 buffer 多大都会全扫。
- 不再预先构造覆盖全 buffer 的行号列表,也不再整体 `getbufline()`,只取光标附近
  的窗口。
- 新增 `test/buffer_words.vim`:验证匹配、距离排序、去重、上限、以及扫描上界确实
  生效(把上界去掉该测试会失败)。

### 修复

- `registry` 的 `root_patterns_choose_the_nearest_marker_without_crossing_workspace`
  在 macOS 上一直失败:`std::env::temp_dir()` 返回 `/var/folders/...`,而它是
  `/private/var/...` 的符号链接,`server_root_path()` 会做 canonicalize,两边对不上。
  期望值改为同样 canonicalize(与相邻的那个测试一致)。simplecc 的 CI 至少从
  2026-07-21 起就因此挂着。

### 构建与 CI 修复

- clippy 的 `collapsible_if` 属于按 MSRV 放开的 lint;声明升到 1.88 后它开始生效,12 处已合并为 let-chain。
- `rust-version` 由 1.85 更正为 1.88:依赖 `time`/`zip` 实际要求 1.88,原先的声明按字面根本编译不过。新增 CI 的 MSRV 作业按声明版本构建,防止再次漂移。
- 修复 `doc/simplecc.txt` 中重复的 help tag(`:SimpleCCLog`、`:SimpleCCRestart`),`helptags` 会因此报错并让 `install.sh` 失败。

### 修复

- `WsSymbolFilter` 因为在 Vim9 lambda 块里写了跨行字典字面量而触发 E723,
  整个函数其实从未编译成功——`:SimpleCCWorkspaceSymbol` 的实时过滤一按键就会
  抛错。字典已提到具名函数中。新增的 `make defcompile` 就是为了让这类
  "惰性编译藏起来的错误" 在测试期暴露。
- 新增 `:SimpleCCHealth`:一次性列出 daemon 路径与状态、workspace root、
  当前语言服务器、各服务器重启次数、in-flight 请求数、诊断与打开文档数、
  `+popupwin`/`+textprop` 可用性以及用户配置文件位置。

### 可靠性:统一 daemon 监督层 (simplecore)

- 进程生命周期改由 vendored `simplecore` 监督层接管(`autoload/simplecc/core.vim`,
  从 `.simplecore/` 同步,请勿直接编辑)。九个插件共用同一份实现:
  - 存活判定一律走 `job_status()`。`job_start()` 即使 exec 失败也会返回 job
    对象,所以 `job != null` 并不能说明进程还活着。
  - 代际守卫:被替换掉的旧 daemon 的 `exit_cb` 迟到时,不会再清掉接替它的新
    进程的状态。
  - 停止栅栏:显式停止后仍在管道里的事件会被丢弃,不会把刚拆掉的状态又写回去。
  - 指数退避自动重启;同一时间窗内反复崩溃则熔断,只报错一次而不是无限重启。
    手动 `:SimpleCCRestart` 会重新合闸。
  - 请求按 id 关联并支持超时,卡死的 daemon 不会让回调永远悬着。
- 新增 `:SimpleCCHealth`、`:SimpleCCRestart`、`:SimpleCCLog`,全套插件命名一致。

### 测试

- 新增 `tests/vim_core.vim`:监督层回归套件(存活判定、代际守卫、停止栅栏、
  退避重启、崩溃熔断、请求超时、协议握手、raw/json 两种编解码),由
  `tests/fake_daemon.py` 驱动——一个可以按需应答/静默/乱码/崩溃/忽略 SIGTERM
  的假 daemon。
- 新增 `make defcompile`:强制编译所有 Vim9 `def`。Vim9 惰性编译会把冷分支里的
  语法/类型错误一直藏到用户真正踩中为止。
- `make check` 现在包含以上两项。

## 0.2.0 - 2026-07-25

- 迁移到 Rust edition 2024，最低 Rust 版本提升到 1.85。
- 依赖大版本升级：which 6 → 8、dirs 5 → 6、zip 2 → 8；其余依赖统一刷新。
- 行为无变化；更新后请重新运行 `./install.sh` 重建 daemon。
