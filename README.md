# SimpleFinder

SimpleFinder 是一个面向 Vim 9 的轻量、快速项目查找器。Vim9 负责原生侧边面板和交互，Rust 常驻进程负责并行文件扫描、模糊排序和全文检索。

## 特性

- 智能项目根识别，支持手动固定根目录
- 基于 `nucleo-matcher` 的文件名模糊搜索，并行文件扫描，命中字符高亮
- 并行项目全文搜索，支持纯文本、正则、smart-case，匹配片段高亮，跳过二进制文件
- 全文搜索结果流式返回：遍历尚未结束就先画出已找到的匹配，标题显示
  `12 results · searching…`；每批都是完整有序的快照，不会在结束时重排
- 预览弹窗：实时预览选中文件或匹配行上下文（`<C-e>` 开关）；按 filetype 高亮，
  可上下滚动，文件已在 buffer 里打开时读 buffer（未保存的修改也能正确预览）
- 多选标记 + 一键导出 quickfix 列表
- `:SimpleFinderResume` 恢复上次搜索（模式、查询、选项）
- 遵循 `.gitignore`，并可即时切换隐藏文件和忽略规则
- 原生 include/exclude 路径 glob，同时约束文件、全文和符号搜索
- 文件列表缓存、请求防抖和旧请求取消；全文搜索也读这份列表，不再为每次按键
  重新遍历整棵目录树（`g:simplefinder_grep_cache = 0` 可关闭）
- 文件、最近文件、缓冲区、光标词和可视选择搜索
- 编辑、水平/垂直分屏和新标签页打开；缓冲区模式可直接关闭 buffer
- 清晰的加载、错误、耗时、结果上限和空状态反馈
- 自动跟随 SimpleRemote workspace；虚拟工作区无需挂载即可使用文件、全文、符号和
  Git 文件搜索，并支持远端预览与 `remote://` 打开；sshfs 挂载也在远端搜索、本地打开；
  buffers/recent 认得远端 buffer；`:SimpleFinderRemoteWorkspaces` 选择并连接 workspace
- `:SimpleFinderHealth` 是一份可读、可粘贴的诊断报告，并会校验配置：拼错的
  `g:simplefinder_` 选项、类型写错的值、指不到的路径都会被点名

## 要求与安装

- Vim 9.0+，需包含 `+job`、`+channel`、`+timers`、`+textprop`、`+popupwin`
- Rust 1.88+（仅编译时需要）

把仓库加入 `runtimepath` 后执行：

```bash
./install.sh
```

使用 vim-plug 时：

```vim
Plug 'your-name/simplefinder', { 'do': './install.sh' }
```

## 命令

| 命令 | 作用 |
| --- | --- |
| `:SimpleFinderFiles [query]` | 查找项目文件 |
| `:SimpleFinderGrepBuffers[!] {pattern}` | 搜索已加载缓冲区（含未保存内容），默认 Vim 正则，加 `!` 按原文精确搜索。按 `Ctrl-B` 交给 SimpleMulti 多选，支持用 Tab 先标记同一缓冲区的行 |
| `:SimpleFinderGrep [text]` | 搜索项目文本 |
| `:SimpleFinderIGrep [text]` | 打开实时全文搜索 |
| `:SimpleFinderGrepWord` | 搜索光标下单词 |
| `:SimpleFinderGrepVisual` | 搜索当前可视选择 |
| `:SimpleFinderBuffers [query]` | 查找已打开缓冲区 |
| `:SimpleFinderRecent [query]` | 查找最近文件 |
| `:SimpleFinderLines` | 模糊搜索当前缓冲区的行 |
| `:SimpleFinderHelp` | 模糊搜索帮助标签并打开 `:help` |
| `:SimpleFinderSymbols [query]` | 无需 tags/LSP 搜索项目定义 |
| `:SimpleFinderGitFiles [query]` | 基于 Git 索引查找 tracked/untracked 文件 |
| `:SimpleFinderResume` | 恢复上次搜索（模式、查询、选项） |
| `:SimpleFinderMarks` | 模糊搜索标记(当前 buffer 的 a-z,以及 A-Z / 0-9) |
| `:SimpleFinderJumps` | 模糊搜索跳转表 |
| `:SimpleFinderWindows [query]` | 按标签页、分屏、路径或光标行切换到已有窗口 |
| `:SimpleFinderRelated [query]` | 从当前文件查找配套测试、实现、头文件及同名配套文件 |
| `:SimpleFinderChanges [query]` | 查找当前项目内已加载文件的最近编辑位置，可按路径或行内文本筛选 |
| `:SimpleFinderQuickfix [query]` / `:SimpleFinderLoclist [query]` | 可按路径、内容、级别（如 `warning`）、编号和模块筛选。Ctrl-Q 导出 quickfix，Ctrl-L 导出源窗口位置列表。保留诊断字段和列表上下文，源列表变化后需重新打开 |
| `:SimpleFinderRoot [dir]` | 查看或设置固定搜索根目录 |
| `:SimpleFinderRemoteWorkspaces` | 模糊选择 SimpleRemote 最近 workspace / profile 并连接 |

每个命令都有对应的 `<Plug>` 目标,推荐绑定 `<Plug>` 而不是命令名:

```vim
nmap <leader>ff <Plug>(simplefinder-files)
nmap <leader>fg <Plug>(simplefinder-igrep)
nmap <leader>fb <Plug>(simplefinder-buffers)
nmap <leader>fw <Plug>(simplefinder-grep-word)
nmap <leader>fr <Plug>(simplefinder-resume)
xmap <leader>fg <Plug>(simplefinder-grep-visual)
```

其余可用目标:`-gitfiles`、`-grep`、`-recent`、`-lines`、`-help`、`-symbols`、
`-marks`、`-jumps`、`-windows`、`-related`、`-changes`、`-quickfix`、`-loclist`、`-remote-workspaces`。

可视模式请用 `<Plug>(simplefinder-grep-visual)`,不要自行绑定。它必须在可视模式
仍然生效时运行才能读到当前选区：`'<` / `'>` 标记要等选区结束才写入,自己写的
映射很容易搜成上一次的选区。`:'<,'>SimpleFinderGrepVisual` 命令形式没有活动选区
可读,仍按标记工作。

## 按行跳转和批量选中

- `:SimpleFinderFiles src/main.rs:42:7` 直接预览并跳转到第 42 行第 7 字节列。
  行列从 1 开始，列可省略。`:SimpleFinderFiles :42` 预览当前缓冲区，包括未保存内容。
  缓冲区、最近文件和 Git 文件面板同样支持行列后缀。文件名本身以 `:42` 结尾时输入
  `::42`。例如 `:SimpleFinderBuffers 中文 笔记::42:7:5` 打开文件 `中文 笔记:42` 的第 7 行第 5 字节列。
  只改行列会保留当前命中，按 Tab 标记的位置也会独立保留。
- 文件和 Git 文件面板可直接粘贴搜索根目录内的绝对路径、`./` 相对路径或当前远端的 `remote://` 路径。
  路径含空格时无需加引号。完整路径匹配优先，原有忽略规则和路径过滤仍然有效。
  本地搜索请运行 `./install.sh` 重建 daemon 以启用新的排序。
- 在 `:SimpleFinderIGrep` 或 `:SimpleFinderGrep` 里按 `<C-b>`，把当前文件的
  全部命中交给 [SimpleMulti](https://github.com/beamiter/simplemulti) 选中。同一行多处命中会分别高亮。
  也可先用 Tab 指定同一文件的几行。核对后用 `:SimpleMultiReplace` 预览并替换，
  按一次 `u` 撤销。选中本身不会修改文本或写入磁盘。
- 等待搜索完成后再选中。结果被截断时需标记具体行。任意一行发生变化、含零宽匹配、
  超过 512 字节或 64 处匹配，都会取消整批选择。升级后请运行 `./install.sh`
  并重启 Vim。虚拟远端工作区需要支持 JSON 的 `rg`，普通跳转仍可使用旧后端。

## 面板按键

| 按键 | 作用 |
| --- | --- |
| `<CR>` | 编辑当前结果 |
| `<C-v>` / `<C-x>` / `<C-t>` | 垂直分屏 / 水平分屏 / 标签页打开 |
| `<C-j>` / `<C-k>` | 下一个 / 上一个结果 |
| `<Tab>` / `<S-Tab>` | 标记/取消标记当前结果并下移/上移(多选) |
| `<C-q>` | 将标记结果(无标记时为全部)导出到 quickfix |
| `<C-l>` | 将标记结果(无标记时为全部)导出到启动 split 的 location list |
| `<C-b>` | 全文搜索中把同一文件的命中交给 SimpleMulti |
| `<C-e>` | 开关预览弹窗 |
| `<PageDown>` / `<PageUp>` | 滚动预览(相对当前匹配,换结果即复位) |
| `<C-u>` / `<C-w>` | 清空查询 / 删除光标前的一个词 |
| `<Left>` / `<Right>` / `<Home>` / `<End>` | 在查询里移动光标(提示行的方块就是光标) |
| `<C-y>{reg}` | 把寄存器粘到光标处(多行寄存器按空格拼接) |
| `<C-f>` | 在命令行上编辑查询(带上所有输入法) |
| `<S-Left>` / `<S-Right>` | 在本地项目文件、缓冲区、最近文件、窗口之间反向 / 正向循环 |
| `<C-Up>` / `<C-Down>` | 按来源回溯 / 前进查询历史 |
| `<C-r>` | 全文搜索中切换纯文本/正则，结果列表筛选中恢复上次排除的条目 |
| `<C-a>` | 全文搜索中循环大小写模式，结果列表筛选中切换当前筛选结果的全选状态 |
| `<C-o>` | 切换隐藏文件 |
| `<C-g>` | 切换是否遵循忽略文件 |
| `<C-d>` | 缓冲区模式中关闭选中 buffer，结果列表筛选中排除当前条目 |
| `<Esc>` | 关闭面板 |

### 带着查询切换来源

从本地编辑窗口运行 `:SimpleFinderFiles parser`。按一次 `Shift+→` 查看已打开的
缓冲区，再按一次看最近文件，第三次查看各标签页里匹配的分屏。按 `Shift+←` 原路返回。
切换时保持原项目根目录、输入光标和预览开关，清除上一来源的标记与排除项。

查询不变时，每个来源会记住高亮的结果和它在面板里的行。比如选中第 30 个文件，
切到缓冲区查阅后再切回来，即使列表顺序改变，也能继续预览同一个文件。
同一文件的多个分屏按窗口 ID 区分。SimpleTree 刷新文件列表时也会跟随选中的路径。
目标消失时，面板会提示重新选择，快速回车会停在面板里。修改查询或关闭面板会清空这些位置。
按 `Esc` 回到发起搜索的窗口。面板打开期间若没有调整分屏或改变终端尺寸，
关闭面板会还原原有的分屏宽高。远端工作区、全文检索和自定义列表沿用原来的按键。

缓冲区列表打开后，如果目标被改名、移除或再次编辑，回车、分屏、`Ctrl-D` 和
批量导出会停在面板并提示 `Buffer changed`。按 `Esc` 后运行 `:SimpleFinderResume`
重新获取结果。带未保存修改的缓冲区仍可打开，`Ctrl-D` 会保留它。

### 跨标签页搜索窗口

同一文件分屏查看两段代码时，运行 `:SimpleFinderWindows` 可以分别预览两个窗口的光标行。
输入文件名、行内文字或 `T2 W1` 这样的标签页与窗口编号，按回车直接切换到选定窗口。
`%` 表示启动面板的窗口，`+` 表示有未保存修改。也可以用 `:SimpleFinderWindows +` 筛选。

按 Ctrl-V、Ctrl-X 或 Ctrl-T 在原窗口旁或新标签页打开所选位置。
用 Tab 标记多行，按 Ctrl-Q 或 Ctrl-L 导出快修列表或位置列表。
窗口关闭、切换文件、光标移动或内容改变后，旧位置失效，执行 `:SimpleFinderResume` 重新收集。
仅列出本地会话中可见的普通文本窗口，包括未命名缓冲区，跳过工具面板、预览窗口、
二进制文件、标记为大文件的缓冲区和远程投影。可映射 `<Plug>(simplefinder-windows)`。

### 在实现和测试之间切换

从 `src/订单.py` 执行 `:SimpleFinderRelated`，可以找到 `tests/test_订单.py`。
在测试文件再次执行，能按同一规则找到实现。面板按文件名匹配，不扫描正文。
支持 `foo_test.go`、`foo.spec.ts`、`FooTest.java` 等命名，也识别测试目录。
同名文件先列出同扩展名的测试或实现，再列出 C/C++ 头文件与实现、
其他扩展名的测试或实现，最后是其余配套文件。同组中优先显示同目录的文件。
使用 `:SimpleFinderRelated spec` 预填路径筛选，回车跳转，Ctrl-V 分屏，
Tab 标记，Ctrl-Q / Ctrl-L 导出到 quickfix / 当前窗口的位置列表。

列表包含已加载的项目文件和未保存的新缓冲区。磁盘文件通过 `rg --files`
异步枚举，沿用默认忽略规则。未安装 rg 时尝试 Git 已跟踪及未忽略的新文件。
两者均不可用时只列出已加载的文件。仅限本地项目，排除远程投影、符号链接和
控制字符路径。最多收集 256 条，磁盘枚举限制 4 MiB 输出和 5 秒。达到上限时
标题标注截断。目标已变动时，回到原文件执行 `:SimpleFinderResume` 重新枚举。

### 回到最近编辑的位置

在本地项目文件中运行 `:SimpleFinderChanges`，或用 `:SimpleFinderChanges parse`
筛选路径及当前行摘要。面板预览包含未保存的修改。按回车跳到对应行和字节列，
用 Tab 标记后按 Ctrl-Q 或 Ctrl-L 可导出到 quickfix 或位置列表。

Vim 按文件记录编辑位置。同一文件内按新到旧排列，重复位置只显示一次。
文件按插件观察到的最近编辑排序，缺少记录的文件按最近访问排序。最多显示
1000 个位置，只读取已加载、已列出的普通缓冲区。远程工作区和指向项目外的
符号链接不参与。若目标内容已变更，用 `:SimpleFinderResume` 在原项目重新查询。

### 从搜索到批量修改

1. 用 `:SimpleFinderIGrep TODO` 查项目，或用 `:SimpleFinderGrepBuffers! TODO` 查未保存的文本。按 Ctrl-Q 导出到 quickfix。
2. 回到源文件，执行 `:SimpleFinderQuickfix`。输入文件名筛选，按 Ctrl-A 标记全部匹配项。清空查询后可继续标记其他文件。按 Ctrl-D 排除当前行，Ctrl-R 逐次恢复。
3. 按 Ctrl-L 将标记项导出到当前窗口的位置列表。回到源码，执行 `:SimpleMultiFromQuickfix!` 选中本文件的匹配，核对后再替换。要直接导入 quickfix，去掉末尾的 `!`。

`:SimpleFinderLoclist` 支持相同的筛选操作。排除条目不会改动原列表。切换查询后，
排除状态继续生效，已标记的其他结果也会保留。关闭或恢复面板时清空这两种状态。
未标记时导出当前筛选中未排除的所有结果。源列表变化后，请重新打开面板。

每个匹配行只占一个条目，精确范围保存在 `user_data.matches` 中。磁盘搜索单行上限
512 字节，缓冲区搜索导出的完整行上限 4096 字节，每行最多 64 处非空匹配。
超限或缺少完整范围时仍可跳转。搜索结果达到上限时，请先用 Tab 标记需要导出的行。
SimpleMulti 导入时会再次核对当前行文本。

Location-list export captures both the launching window ID and buffer. If
that split is closed, reused, or separated from the panel into another tab,
SimpleFinder keeps the panel focused and reports the stale target instead of
updating another editing context.

Marks follow stable result identities rather than screen indices. Continuing
to type, toggling search options, or receiving reordered asynchronous results
cannot move a mark onto an unrelated row. A row hidden by the current query
keeps its complete snapshot and is exported in first-mark order. Unmarking
releases that snapshot; closing the panel clears the entire selection, so
`:SimpleFinderResume` never revives invisible old marks.

## 配置

以下是默认值；请在插件加载前覆盖：

```vim
let g:simplefinder_max_results = 200
let g:simplefinder_threads = 0              " daemon 工作线程数,0 = 每核一个"
let g:simplefinder_grep_cache = 1           " grep 复用最近一次遍历出的文件列表
let g:simplefinder_debounce_ms = 50
let g:simplefinder_panel_width = 50
let g:simplefinder_position = 'right'       " 'left' 或 'right'
let g:simplefinder_close_on_select = 1
let g:simplefinder_preview = 1              " 默认开启预览弹窗
let g:simplefinder_preview_syntax = 1       " 预览按 filetype 高亮
let g:simplefinder_preview_width = 0        " 0 = 用满面板旁边的列
let g:simplefinder_preview_max_bytes = 2097152
let g:simplefinder_preview_cache = 4        " 缓存最近几个文件的内容
let g:simplefinder_remote = 1               " 自动跟随活动 SimpleRemote workspace
let g:simplefinder_remote_search_projected = 1  " sshfs 挂载在远端搜索而不是本地遍历
let g:simplefinder_history_max = 50         " 每个来源保留的历史查询条数
let g:simplefinder_lines_max = 50000        " :SimpleFinderLines 读取的行数上限
let g:simplefinder_hidden = 0
let g:simplefinder_no_ignore = 0
let g:simplefinder_regex = 0
let g:simplefinder_smart_case = 1           " 查询含大写字母时才区分大小写
let g:simplefinder_ignore_case = 0
let g:simplefinder_recent_files_max = 100
let g:simplefinder_root = ''                " 留空时自动识别
let g:simplefinder_root_markers = ['.git', 'Cargo.toml', 'package.json', 'go.mod']
let g:simplefinder_include_globs = []        " 如 ['*.rs', '*.toml']
let g:simplefinder_exclude_globs = []        " 如 ['vendor/**', '*.generated.rs']
let g:simplefinder_daemon_path = ''         " 通常无需设置
let g:simplefinder_debug = 0
```

项目根会从当前文件目录向上查找标记；没有匹配时使用当前工作目录。扫描默认遵循 `.ignore`、`.gitignore`、全局 Git ignore 和 `.git/info/exclude`。

## SimpleRemote 联动

当 `g:simpleremote_workspace` 存在时，SimpleFinder 默认把它当成当前项目，用哪个引擎取决于
workspace 的 mode：

- virtual workspace 的 `Files`、`Grep` / `IGrep`、光标词/可视选择 grep、`Symbols`
  和 `GitFiles` 通过 `g:SimpleRemoteShellCommand()` 在远端运行。远端有 `rg` 时完整支持
  hidden、ignore、include/exclude glob；没有 `rg` 时降级到 Git/find/grep。
- sshfs 挂载是 FUSE 文件系统，本地 daemon 遍历它等于每个 syscall 走一次 SSH，所以同样在
  远端搜索，结果解析成挂载点下的普通本地路径：打开、分屏、预览、quickfix 都是本地文件。
  `g:simplefinder_remote_search_projected = 0` 可改回本地 daemon 遍历挂载。挂载还没起来
  （mode `mounting`）时已经在远端搜；挂载就绪的 WorkspaceChanged 不会取消正在进行的列举，
  只是此后结果解析到挂载点。
- Docker bind 或显式 `local_root` 映射继续走本地 Rust daemon，根目录自动换成映射后的本地
  路径。
- 传输种类（ssh、docker 或 SimpleRemote 以后新增的）不做白名单检查：所有 I/O 都经
  SimpleRemote 的函数。经传输搜索时面板标题带 `[kind:target]`。
- 文件结果在本地用 Vim 的 `matchfuzzypos()` 排序，因此连续输入不会为每个字符重新走
  SSH；全文结果异步流入面板，新查询会停止旧远端任务。
- 预览通过 `g:SimpleRemoteReadFile()` 异步读取，打开、分屏、tab 和 quickfix 使用
  `remote://` buffer。
- `:SimpleFinderBuffers` 列出已打开的 `remote://` buffer（SimpleRemote 给它们设
  `buftype=acwrite`；其它 `buftype` 照旧不列）并标 `[remote]`；`:SimpleFinderRecent` 在
  BufEnter 和 `User SimpleRemoteBufferRead` 时记录远端 buffer，viminfo 里的 `remote://`
  条目不再被 `filereadable()` 过滤，有活动 workspace 时该 workspace 的文件排在最前。
- SimpleRemote 换 workspace/root 时，已打开的查找面板会取消旧请求并自动切到新根。切换过程
  （Disconnected reason `reconnect` → Connecting → Connected）不当作断开：面板保留旧标题、
  显示 `searching…`，间隙里敲出的搜索等到 Connected 自动重发；真正的断开仍提示
  "remote workspace disconnected"，重连后恢复。切换也可能半途夭折——SimpleRemote 先发
  Disconnected 再启动传输，传输起不来（没有 ssh/docker、目标被拒）时它只清全局变量、不再
  发事件，Connected 永远不会来。这时靠 `g:simpleremote_status` 区分：进行中的切换是
  `connecting kind:target`，夭折的已回到 `disconnected`。查找在下一次用到 workspace 时
  读它并结束切换，面板报一次 "remote workspace disconnected"，之后的搜索和
  `:SimpleFinderRoot` 都恢复本地，不会永远停在 `searching…`。
- 在远端会话中执行 `:SimpleFinderRoot {dir}` 反向切换 SimpleRemote workspace。SimpleRemote
  的 `g:simpleremote_sync_tree_root` 关闭时不重连、只移动树的 view root
  （`SimpleRemoteTreeRootChanged`），查找跟着它走：远端脚本先 `cd` 进子目录，结果解析回
  绝对路径；目标在 workspace 之外时给出警告并留在 workspace 根。sync 打开时（默认）
  view-only reveal 造成的 `tree_root` 差异不影响查找。
- `:SimpleFinderRemoteWorkspaces`（`<Plug>(simplefinder-remote-workspaces)`）用通用选择器
  列出 `g:SimpleRemoteRecentWorkspaces()` 与不在其中的 `g:SimpleRemoteProfiles()`
  （profile 标 `(profile)`，当前连接标 `*`），`<CR>` 交给 `g:SimpleRemoteOpenWorkspace()`。
  不需要已有 workspace，也不受 `g:simplefinder_remote` 影响。
- `:SimpleFinderHealth` 的 CONTEXT 段列出 workspace 的 mode、搜索引擎与目录、分离的 tree
  root、SimpleRemote runtime/protocol、API 是否齐全；没有 workspace 时说明原因，并且两种
  情况都会说明 workspace 选择器是否可用——除非既没有 workspace、选择器 API 也一个都没定义：
  那是压根没装 SimpleRemote，报告里不再出现三个读者从没听过的函数名。

设 `g:simplefinder_remote = 0` 关闭「跟随 workspace」：搜索和项目根判断都回到本地。面板每次
确定要搜哪个 workspace 时都会重新读它，所以运行期改在下一个面板就生效，不必重启——之后
到来的 connect/reconnect 也不会把关掉之前的 workspace 快照又拉回来。两件事不属于「跟随 workspace」，因此保留：`:SimpleFinderRemoteWorkspaces`
（它是用来打开 workspace 的，不是搜索 workspace），以及已经打开的 `remote://` buffer 仍会
出现在 `:SimpleFinderBuffers` 和 `:SimpleFinderRecent` 里——buffer 开着就是开着，把它从这
两个列表里藏起来只会让用户找不到眼前的文件。

匹配数超过 `g:simplefinder_max_results` 时，grep 保留 (path, lnum, col) 排序中最靠前
的那一批——与完整排序后截断的结果集相同——所以只要走完整棵树，同一查询每次返回同一批
结果，`<C-q>` 导出的 quickfix 也是确定的。面板同时显示两个数字，如 `200/5312 results`。
为了让总数可信，daemon 会继续统计到 `g:simplefinder_max_results` 的 50 倍(至少 10000)
为止；`.` 这类正则会立刻触顶。触顶会直接结束遍历，所以此后两个数字都不完整：总数是
下界，保留的结果也只是"已扫完的那些文件"里最靠前的一批，而哪些文件先扫完取决于线程
调度——同一查询两次可能给出不同结果，`<C-q>` 导出的 quickfix 也可能不同。面板用结尾的
`+` 标记这一点：`200/10000+ results`。缩小 pattern(或调大 `g:simplefinder_max_results`，
上限随之提高)就能重新拿到完整扫描和稳定结果集。

`g:simplefinder_include_globs` 和 `g:simplefinder_exclude_globs` 使用相对项目根的
ignore 风格 glob。include 列表非空时只遍历匹配文件，exclude 随后排除匹配项；
例如只查 Rust/TOML 且跳过生成文件：

```vim
let g:simplefinder_include_globs = ['*.rs', '*.toml']
let g:simplefinder_exclude_globs = ['*.generated.rs', 'fixtures/**']
```

过滤在 Rust 遍历层完成，统一作用于 `Files`、`Grep`/`IGrep` 和 `Symbols`，所以
被排除的文件不会再被全文读取。配置会在面板打开时快照，`Resume` 保留该快照；
无效 glob 会成为可见错误。此能力使用协议 v3，旧 daemon 会 fail closed 并提示
重新运行 `./install.sh`，不会静默忽略排除规则。

## 诊断

`:SimpleFinderHealth` 把诊断写进一个 scratch buffer——它是拿来读、拿来滚、拿来贴进
issue 的，消息区这三件事都做不到。固定五段，顺序固定，所以两份报告能并排看，缺一
条事实读起来就是缺一条事实：

- `ENVIRONMENT`：Vim 版本、插件不做保护直接调用的那几个特性（`+job`、`+channel`、
  `+timers`、`+textprop`、`+popupwin`）、`encoding`
- `BINARY`：找到的是哪个 daemon、它是不是比旁边的 Rust 源码还旧、它的版本对不对得上
  `Cargo.toml`——插件管理器拉了新的 Vim 文件却没重新构建 `lib/` 的那种升级，只有这里
  看得出来。版本用 `job_start()` 问，不用 `system()`：你正是因为它卡住才跑这条命令，
  同步探测会把命令本身一起挂死。第一份报告在这行写 `probing…`，答案到了就地重画。
  真正卡死的二进制也照样要给出结论——`job_start()` 对着它会成功返回、exit 回调永远
  不来——所以探测带 3 秒期限：到点停掉子进程，这行改写成 `[ERROR] version: the
  binary did not answer --version within 3s`，同样就地重画。之后再跑一次
  `:SimpleFinderHealth` 会重试一次，一时卡顿不至于让这条红线留一整个会话
- `CONFIG`：配置校验结果，没问题时是一行"每个选项都拿着插件认得的值"
- `RUNTIME`：运行状态、协商到的协议与能力、uptime、崩溃/重启计数、熔断器。第一次搜索
  之前根本还没有 daemon，这里就照实说是"还没启动"，而不是报错——daemon 本来就随第一次
  搜索启动，把预期状态写成 `[ERROR]` 会让每一份引用它的 bug report 走进死胡同
- `CONTEXT`：项目根、SimpleRemote workspace（mode、搜索引擎与目录、tree root、
  runtime/protocol、API 是否齐全，或未激活的原因）、include/exclude glob 数量、预览默认开关

报告写在它自己新建的 buffer 里：先建空的，之后才命名成 `SimpleFinderHealth`，绝不去
接管这个名字碰巧指到的那个 buffer。所以你目录里真有一个叫 `SimpleFinderHealth` 的
文件时，它的内容、`buftype` 和未保存的修改都不会被动；名字已经被别的 buffer 占了，
报告就干脆不要名字。

配置校验单独也能调用：`simplefinder#ValidateConfig()` 返回一个诊断列表，空列表表示
没有问题。`[ERROR]` 表示这个值根本用不上（名字不是选项、类型不对、路径不存在），
`[WARN]` 表示会用，但不是按你写的用（低于插件自己会 clamp 的下限，或被另一个选项
覆盖）。其中 `[ERROR]` 会在一次会话里的第一个面板打开后 echo 一次——一个永远不会
生效的设置，不该等着谁想起来跑健康检查才被发现。

数值下限按这条界线分：插件真的会 clamp 的那些——`threads`、`debounce_ms`、
`panel_width`、`preview_width`、`preview_max_bytes`、`preview_cache`、
`recent_files_max`、`history_max`、`lines_max`——报 `[WARN]`，并且写清楚插件实际会怎
么做（`:help simplefinder-validation` 那份清单里括号中的话就是这个）。只有
`max_results` 报 `[ERROR]`：空查询是从列表头部取 `max` 条，0 条就是什么都不列，这个
值确实用不上。

所有运行时读取都检查类型；类型写错会被报告，并安全回退到默认值，不会从 redraw 或 timer
callback 里抛出 Vim9 类型异常。拼错的选项则是最没有症状的那种故障：名字永远读不到，
插件用默认值继续跑，而你写的那一行什么都不做。所以插件把选项全集声明在一处，任何其它
`g:simplefinder_` 名字都按拼写错误报出来（`g:loaded_simplefinder` 和裸的
`g:simplefinder` 不算）。

## 自定义来源

`simplefinder#Pick()` 就是全部扩展面:`:SimpleFinderMarks`、`:SimpleFinderJumps`、
`:SimpleFinderQuickfix` 都是基于它写的,而不是写在它旁边。

```vim
def ColorPicker()
  var items = mapnew(getcompletion('', 'color'), (_, name) => ({display: name}))
  simplefinder#Pick({
    title: 'Colorschemes',
    items: items,
    Accept: (item, _) => execute('colorscheme ' .. item.display),
  })
enddef
```

传入可选的 `query` 可预填筛选词，按回车时会应用刚输入的字符。
若 `key` 指向含有别名的搜索文本，可用 `exact_key` 指定保存别名列表的字段名。
模糊筛选结果中，别名与完整查询相同的条目会排在前面。
给条目附上 `bufnr` 和 `changedtick` 可防止跳到过期位置。要展示文件之外的内容，
可传入 `preview_lines` 字符串列表和 `preview_title`。SimpleGit 使用
`preview_syntax: 'diff'` 高亮差异。用 `:TsHlPickSymbol` 可以预览未保存的符号，
用 `:SimpleGitPickHunk` 可以预览并跳转到当前文件的改动。

每一行是一个字典:`display` 是行文本、也是模糊匹配的字段(缺省时回退到 `text`、
`path`)。带上 `path` / `bufnr` / `lnum` / `col` / `text` 这些位置字段,这一行就是
一个"地点":`<CR>` 打开它、预览弹窗显示它、`<C-q>` / `<C-l>` 导出它,全都不需要
任何来源相关的代码。不是地点的来源就自己给 `Accept`。

## 开发与验证

```bash
make check
```

`make check` 是唯一的门禁，CI 也只跑它：`core-verify`(校验 vendored simplecore
的 sha256)、`fmt`、`clippy`、`cargo test`、`defcompile`(强制编译每个 Vim9 def,
否则冷分支里的类型错误要等用户走到才暴露)，以及全部 Vim 端测试。

Vim 与后端通过标准输入/输出上的一行一个 JSON 消息通信。单条请求限制为 8 MiB，
超限记录会被拒绝且读取从下一行恢复；stdin 结束后，已经接受的查询及排队中的回复
仍会完整写出。每次查询都有独立 ID；新查询会取消旧任务，过期结果不会写入当前面板。
