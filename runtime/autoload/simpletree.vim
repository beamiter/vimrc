vim9script

const PLUGIN_ROOT: string = expand('<sfile>:p:h:h:h')

def ConfFlag(name: string, default_val: bool): bool
  var value = get(g:, name, default_val)
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  if type(value) == v:t_string
    var folded = tolower(trim(value))
    if index(['1', 'true', 'on', 'yes'], folded) >= 0
      return true
    endif
    if index(['0', 'false', 'off', 'no'], folded) >= 0
      return false
    endif
  endif
  return default_val
enddef

def NFEnabled(): bool
  return ConfFlag('simpletree_use_nerdfont', false)
enddef

def TerminalUI(): bool
  return ConfFlag('simpletree_terminal_ui', false)
enddef

def PlainTerminal(): bool
  return TerminalUI() && !NFEnabled() && empty(get(g:, 'simpletree_icons', {}))
enddef

def PageSize(): number
  var page = get(g:, 'simpletree_page', 200)
  if type(page) != v:t_number
    return 200
  endif
  return min([1000, max([1, page])])
enddef

# 图标集合（会根据 NF 状态初始化，并允许 g:simpletree_icons 覆盖）
var s_icons: dict<string> = {}

# 统一的文件类型图标映射（可被 g:simpletree_file_icon_map 覆盖）
var s_file_icon_map: dict<string> = {
  'vim': '', 'lua': '', 'py': '', 'rb': '', 'go': '', 'rs': '',
  'js': '', 'ts': '', 'jsx': '', 'tsx': '',
  'c': '', 'h': '', 'cpp': '', 'hpp': '',
  'java': '', 'kt': '',
  'sh': '', 'bash': '', 'zsh': '',
  'md': '', 'txt': '',
  'json': '', 'toml': '', 'yml': '', 'yaml': '', 'ini': '',
  'lock': '',
  'html': '', 'css': '', 'scss': '',
  'png': '', 'jpg': '', 'jpeg': '', 'gif': '', 'svg': '', 'webp': '',
  'pdf': '',
  'zip': '', 'tar': '', 'gz': '', '7z': ''
}

var s_file_icon_map_ready: bool = false
var s_icon_version: number = 0
var s_cached_syntax_sig: string = ''
var s_cached_syntax_sig_ver: number = -1

def SetupFileIconMap()
  if s_file_icon_map_ready
    return
  endif
  var override = get(g:, 'simpletree_file_icon_map', {})
  if type(override) == v:t_dict
    for [k, v] in items(override)
      s_file_icon_map[k] = v
    endfor
  endif
  s_file_icon_map_ready = true
  s_icon_version += 1
enddef

def SetupIcons()
  if NFEnabled()
    s_icons = {
      dir: '',        # 关闭的目录
      dir_open: '',   # 打开的目录
      file: '',       # 通用文件
      loading: ''     # 加载中
    }
  else
    s_icons = {
      dir: '▸',
      dir_open: '▾',
      file: '  ',
      loading: '⏳'
    }
  endif
  # 允许用户覆盖图标
  for [k, v] in items(get(g:, 'simpletree_icons', {}))
    s_icons[k] = v
  endfor
  s_icon_version += 1
  # 保证文件类型图标映射已加载（供 FileIcon/SetupSyntaxTree 复用）
  SetupFileIconMap()
enddef

# 文件类型图标（常用扩展；未命中时用通用文件图标）
def FileIcon(name: string): string
  if !NFEnabled()
    return s_icons.file
  endif
  var ext = tolower(fnamemodify(name, ':e'))
  if ext ==# ''
    return '󰈙'   # 通用文件（无扩展）
  endif
  return get(s_file_icon_map, ext, s_icons.file)
enddef

call SetupIcons()

# =============================================================
# 前端状态
# =============================================================
var s_bufnr: number = -1
# 当前 tabpage 的树窗口 id。这只是 TreeWin() 维护的备忘,权威状态在 s_tabs;
# 读它的地方一律先过 WinValid()/TreeWin(),否则拿到的是别的 tab 的窗口。
var s_winid: number = 0
var s_root: string = ''
var s_hide_dotfiles: bool = ConfFlag('simpletree_hide_dotfiles', true)
var s_root_locked: bool = ConfFlag('simpletree_root_locked', false)
var s_git_ignore: bool = ConfFlag('simpletree_git_ignore', true)

var s_state: dict<any> = {}               # path -> {expanded: bool}
var s_cache: dict<list<dict<any>>> = {}   # path -> entries[]
var s_cache_has_metadata: dict<bool> = {} # path -> cached list requested meta=true
var s_loading: dict<bool> = {}            # path -> true
var s_loading_has_metadata: dict<bool> = {} # path -> inflight list requested meta=true
var s_scan_errors: dict<string> = {}      # path -> last error; explicit refresh retries
var s_pending: dict<number> = {}          # path -> request id
var s_line_index: list<dict<any>> = []    # 渲染行对应的节点
var s_disclosure_press: list<any> = []
var s_last_disclosure: list<any> = []
var s_path_popup = 0
var s_path_shown = ''
# 换根方（simpletree#ExternalSetRoot 的 opts）为当前根关掉的能力：sshfs 这类
# 投影挂载上 inotify 永远收不到远端改动、git status 每次都走网络，提供方会把
# 两者关掉让 mtime 轮询接手。只对当前根有效，任何别的换根入口都会重置。
var s_root_opts: dict<bool> = {watch: true, git: true}
# OnRevealActive() 正在为一个外部方案缓冲区（remote:///…）发 RevealForeign 事件。
# 监听方若在处理时又调回 :SimpleTreeReveal，嵌套的那次不能再发一遍事件。
var s_reveal_foreign_depth: number = 0

# ─────────────────── 每个 tabpage 一个树窗口 ───────────────────
#
# 树窗口曾经是一个全局 s_winid,而 win_id2win() 只在当前 tabpage 里查找:
# 第二个 tab 里 WinValid() 恒为假,于是 Toggle() 又开一棵树,而先关掉的那一棵
# 触发 BufWipeout 时会把还活着的那一棵一起拆掉(见 tests/vim_tabpages.vim)。
#
# 现在窗口按 tabpage 记录,但整棵树只有一个 buffer:同一个 buffer 在多个
# tab 的窗口里显示,渲染仍然只写一次,缓存/展开状态天然共享,第二个 tab 的
# 成本接近零。tabpagenr() 会在关闭 tab 后重排,不能做 key,所以用一个存在
# tabpage 局部变量里的单调 token。
#
# token -> {winid, matchid}；matchid 是 matchaddpos() 的返回值，窗口局部。
var s_tabs: dict<dict<number>> = {}
var s_tab_seq: number = 0

# 渲染节流
var s_render_timer: number = 0
var s_render_deferred = false

# 剪贴板（复制/剪切）
var s_clipboard: dict<any> = {mode: '', items: []}  # {mode: 'copy'|'cut', items: [paths...]}

# 帮助面板状态
var s_help_winid: number = 0
var s_help_bufnr: number = -1
var s_help_popupid: number = 0      # 浮窗 ID

# Reveal 定位
var s_reveal_target: string = ''
var s_reveal_timer: number = 0
# Monotonic frontend token: an old scan/timer may render cache data, but it
# must never complete a newer reveal or move its selection.
var s_reveal_generation: number = 0
# Directory -> reveal token. A scan that predates the reveal may help only when
# that reveal explicitly registered the directory as one of its ancestors.
var s_reveal_waiting: dict<number> = {}

# 前端窗口生命周期。异步回调必须属于当前打开会话，关闭后的旧回调不能重建窗口。
var s_open: bool = false
var s_session_generation: number = 0

# =============================================================
# 后端状态（合并）
# =============================================================
var s_bnext_id = 0
var s_bcbs: dict<any> = {}   # id -> {OnChunk, OnDone, OnError}

# 协议 v2 能力握手：pong 到达前为空 dict，所有扩展能力按不可用降级。
var s_backend_caps: dict<bool> = {}
var s_backend_protocol: number = 0

# 文件系统 watch（daemon 推送 fs_event；无能力时回退 mtime 轮询）
var s_watched: dict<bool> = {}        # dir -> true（已发出 watch 请求）
var s_policy_watch_root: string = ''
var s_watch_failed: dict<bool> = {}   # dir -> true（watch 被拒绝，回退轮询）
var s_fs_pending_dirs: dict<bool> = {}
var s_fs_pending_ignore: dict<bool> = {}
var s_fs_refresh_timer: number = 0

# git status（daemon 查询；path -> 状态码 M/S/U/C/D，目录为聚合码）。
# json_decode 产物是 dict<any>，保持 any 避免赋值处的类型收窄失败。
var s_git_status: dict<any> = {}
var s_git_repo_root: string = ''
var s_git_repo_roots: list<string> = []   # 本次回复覆盖的全部仓库
var s_git_request_id: number = 0
var s_git_awaiting_first: bool = false
var s_git_timer: number = 0
# git_status 的结果只在成功时才有事件；失败时 daemon 回的是一条 error。
# 记下最近一次的结果，:SimpleTreeHealth 才能说出"为什么没有标记"，而不是
# 从一个能力位推断出"active"——根目录不在仓库里时那句话是错的。
var s_git_last_error: string = ''
var s_git_last_ok: number = 0

# 按名称或结果列表过滤树，目录展开状态单独维护。
var s_filter_query: string = ''
var s_filter_memo: dict<bool> = {}       # dir -> 已加载后代中是否有匹配（'loaded' 模式）
var s_filter_source = ''                # loaded / daemon / quickfix / location / git / staged
var s_git_filter: dict<any> = {}
var s_filter_hits: dict<bool> = {}       # 匹配到的路径
var s_filter_ancestors: dict<bool> = {}  # 匹配路径到根之间的每一级目录
var s_filter_search_id: number = 0
var s_filter_pending: bool = false
var s_filter_truncated: bool = false
var s_filter_focus: dict<any> = {}

# 跳转式查找
var s_find_query: string = ''

# 最近一次 :SimpleTreeSearch 的请求 id。搜索是唯一会写 quickfix 的操作，
# 必须串行化：只有最新一次能写结果，旧的一律作废并取消。
var s_search_id: number = 0

# path -> 渲染行号（1-based），reveal/高亮 O(1) 定位
var s_path_lines: dict<number> = {}
# s_line_index 每次渲染递增；s_path_lines 落后时按需重建。
var s_line_index_gen: number = 0
var s_path_lines_gen: number = -1

# path -> 未保存标记；由 UpdateDecorations 事件维护，渲染期只查字典
var s_modified_paths: dict<bool> = {}

# ─────────────────── 书签 ───────────────────
#
# path -> true。持久化到 g:simpletree_bookmarks_file,重启后仍在。
# 书签会改变行内容(行尾多一个标记),所以每次增删都必须 BumpRenderEpoch()。
var s_bookmarks: dict<bool> = {}
var s_bookmarks_loaded: bool = false

# ─────────────────── 会话状态（展开集合 / 上次的根） ───────────────────
#
# 宽度和书签早就落盘了，而每个会话真正被用户重新手搭一遍的东西——展开了哪些
# 目录——在 :qa 时丢掉。这里按根记录，重开同一棵树时原样恢复。
#
# 解码后的文件内容：
#   {roots: {'<root>': {expanded: [...], saved_at: N}}, last_root: '<path>'}
var s_session_state: dict<any> = {}
var s_session_state_loaded: bool = false
# 这个会话里已经恢复过的根。恢复只做一次：换根来回切时再恢复一遍，会把用户
# 刚刚在本次会话里折叠掉的目录重新展开。
var s_state_restored: dict<bool> = {}

# ─────────────────── 排序 ───────────────────
const SORT_MODES = ['name', 'extension', 'mtime', 'size']

def SortMode(): string
  var mode = get(g:, 'simpletree_sort', 'name')
  if type(mode) != v:t_string
    return 'name'
  endif
  mode = tolower(trim(mode))
  return index(SORT_MODES, mode) >= 0 ? mode : 'name'
enddef

def SortNeedsMetadata(mode: string = SortMode()): bool
  return mode ==# 'mtime' || mode ==# 'size'
enddef

# ─────────────────── 明细列 ───────────────────
#
# size/mtime/is_symlink 一直都在协议里，也一直随 meta 标志流进来——只是除了排序
# 之外没有任何人用它们。于是"按体积排序"可以，"看见体积"不行。
const COLUMN_NAMES = ['size', 'mtime', 'symlink']

def ColumnList(): list<string>
  var configured = get(g:, 'simpletree_columns', [])
  if type(configured) == v:t_string
    configured = configured ==# '' ? [] : [configured]
  endif
  if type(configured) != v:t_list
    return []
  endif
  var columns: list<string> = []
  for name in configured
    if type(name) == v:t_string && index(COLUMN_NAMES, name) >= 0
        && index(columns, name) < 0
      columns->add(name)
    endif
  endfor
  return columns
enddef

# 开了明细列就必须带 metadata 扫描，和 mtime/size 排序完全同一个理由。SetSort()
# 里那套"快照已经很富就别重扫"的逻辑因此对两者都成立。
def RequiresMetadata(mode: string = SortMode()): bool
  return SortNeedsMetadata(mode) || !empty(ColumnList())
enddef

def ColumnTimeFormat(): string
  var format = get(g:, 'simpletree_column_time_format', '%m-%d %H:%M')
  return type(format) == v:t_string && format !=# '' ? format : '%m-%d %H:%M'
enddef

def ColumnSep(): string
  var sep = get(g:, 'simpletree_column_sep', '  ')
  return type(sep) == v:t_string ? sep : '  '
enddef

# 1024 进制、最多一位小数。宽度固定为 6，列才能对齐；目录没有有意义的体积，
# 显示 '-' 而不是它的目录项大小——那个数字只会误导人。
def HumanSize(bytes: number): string
  if bytes < 0
    return printf('%6s', '-')
  endif
  var units = ['B', 'K', 'M', 'G', 'T', 'P']
  var value = bytes * 1.0
  var unit = 0
  while value >= 1024.0 && unit < len(units) - 1
    value = value / 1024.0
    unit += 1
  endwhile
  var text = unit == 0
    ? printf('%d%s', float2nr(value), units[unit])
    : (value < 10.0
      ? printf('%.1f%s', value, units[unit])
      : printf('%d%s', float2nr(round(value)), units[unit]))
  return printf('%6s', text)
enddef

# 返回一行的明细列文本，没有列时返回空串。宽度固定，不随条目变化，否则同一层
# 的列不会对齐。
def ColumnText(e: dict<any>, columns: list<string>, time_format: string, sep: string): string
  var fields: list<string> = []
  for column in columns
    if column ==# 'size'
      fields->add(e.is_dir ? printf('%6s', '-') : HumanSize(EntryNumber(e, 'size')))
    elseif column ==# 'mtime'
      var mtime = EntryNumber(e, 'mtime')
      fields->add(mtime > 0 ? strftime(time_format, mtime) : '-')
    elseif column ==# 'symlink'
      fields->add(get(e, 'is_symlink', v:false) ? '@' : ' ')
    endif
  endfor
  return join(fields, sep)
enddef

# Metadata belongs to a directory-list snapshot, not to the selected sort mode.
# Include inflight scans so a non-metadata refresh cannot replace a rich stale
# cache immediately after SetSort() decides that no refresh is necessary.
def CachedSnapshotsHaveMetadata(): bool
  if empty(s_cache) && empty(s_loading)
    return false
  endif
  for path in keys(s_cache)
    if !get(s_cache_has_metadata, path, false)
      return false
    endif
  endfor
  for path in keys(s_loading)
    if !get(s_loading_has_metadata, path, false)
      return false
    endif
  endfor
  return true
enddef

def StringCmp(left: string, right: string): number
  if left ==# right
    return 0
  endif
  return left <# right ? -1 : 1
enddef

def EntryNumber(entry: dict<any>, key: string): number
  var value = get(entry, key, -1)
  return type(value) == v:t_number ? value : -1
enddef

def CompareDecoratedEntries(left: dict<any>, right: dict<any>, mode: string,
    reverse: bool): number
  if left.is_dir != right.is_dir
    return left.is_dir ? -1 : 1
  endif

  var cmp = 0
  if mode ==# 'extension'
    cmp = StringCmp(left.extension, right.extension)
  elseif mode ==# 'mtime' || mode ==# 'size'
    # 时间与体积默认采用更符合浏览习惯的降序。
    cmp = left.metric == right.metric ? 0 : (left.metric > right.metric ? -1 : 1)
  endif
  if cmp == 0
    cmp = StringCmp(left.folded_name, right.folded_name)
  endif
  if cmp == 0
    cmp = StringCmp(left.name, right.name)
  endif
  return reverse ? -cmp : cmp
enddef

def SortedEntries(entries: list<dict<any>>): list<dict<any>>
  var mode = SortMode()
  var reverse = ConfFlag('simpletree_sort_reverse', false)
  # daemon 的基础顺序已经是目录优先、名称升序；默认路径保持零复制。
  if mode ==# 'name' && !reverse
    return entries
  endif
  # Precompute case-folded names/extensions once. A comparator can run O(n
  # log n) times, so deriving these keys inside it is costly on huge folders.
  var decorated: list<dict<any>> = []
  for entry in entries
    var name = get(entry, 'name', '')
    decorated->add({
      entry: entry,
      is_dir: !!get(entry, 'is_dir', false),
      name: name,
      folded_name: tolower(name),
      extension: mode ==# 'extension' ? tolower(fnamemodify(name, ':e')) : '',
      metric: mode ==# 'mtime' || mode ==# 'size' ? EntryNumber(entry, mode) : -1,
    })
  endfor
  decorated->sort((left, right) => CompareDecoratedEntries(left, right, mode, reverse))
  var result: list<dict<any>> = []
  for item in decorated
    result->add(item.entry)
  endfor
  return result
enddef

# =============================================================
# 工具函数
# =============================================================
# 可以充当"编辑窗口"的 buftype。普通文件是空串；acwrite 是 SimpleRemote 虚拟
# 模式 remote:// 缓冲区（以及别的 BufWriteCmd 型缓冲区）用的——用户在那里编辑
# 时，树打开的文件应当落进同一个窗口，而不是每次都被迫新开一个右侧分屏。
# g:simpletree_target_buftypes 可以收窄回 [''] 恢复旧行为。
def IsTargetBuftype(bt: any): bool
  if type(bt) != v:t_string
    return false
  endif
  var allowed = get(g:, 'simpletree_target_buftypes', ['', 'acwrite'])
  if type(allowed) != v:t_list
    return bt ==# ''
  endif
  return index(allowed, bt) >= 0
enddef

# 列出当前 tab 页的候选目标窗口（排除树窗口，只保留 IsTargetBuftype() 认可的
# 缓冲区：普通文件与 acwrite）
def CandidateWindows(): list<dict<any>>
  var wins = getwininfo()
  var tabnr = tabpagenr()
  var res: list<dict<any>> = []
  for w in wins
    if get(w, 'tabnr', 0) != tabnr
      continue
    endif
    # 按 buffer 排除,而不是按窗口 id:同一个树 buffer 可能在这个 tab 里
    # 有窗口而 s_winid 备忘指向别处。
    if w.bufnr == s_bufnr
      continue
    endif
    # 只选择普通缓冲区窗口（buftype 为空）或 acwrite 窗口（remote:// 缓冲区）
    var bt = getbufvar(w.bufnr, '&buftype')
    if IsTargetBuftype(bt)
      var name = bufname(w.bufnr)
      res->add({winid: w.winid, winnr: w.winnr, bufnr: w.bufnr, name: name})
    endif
  endfor
  return res
enddef

# 交互式选择目标窗口；正数为窗口，0 为新建分屏，-1 为取消
def ChooseTargetWindowId(cands: list<dict<any>>): number
  if len(cands) == 0
    return 0
  endif
  var lines: list<string> = ['选择目标窗口：', '----------------------------------------']
  var i = 0
  while i < len(cands)
    var w = cands[i]
    var nm = (w.name !=# '' ? w.name : '[No Name]')
    lines->add(printf('%2d) 窗口 #%d  缓冲区 #%d  %s', i + 1, w.winnr, w.bufnr, nm))
    i += 1
  endwhile
  lines->add(printf('%2d) 新建右侧分屏', len(cands) + 1))
  var sel = inputlist(lines)
  if sel == 0
    return -1
  endif
  if sel == len(cands) + 1
    return 0
  endif
  if sel < 1 || sel > len(cands)
    return -1
  endif
  return cands[sel - 1].winid
enddef

# The preview and Enter must refer to the same visible split. Looking up
# that split must never prompt for a destination or change the target.
def VisibleEditor(cands: list<dict<any>>, preferred: number, file: string): number
  var visible = 0
  for w in cands
    if !empty(win_gettype(w.winid)) || getwinvar(w.winid, '&previewwindow')
        || getwinvar(w.winid, '&diff') || getbufvar(w.bufnr, '&buftype') !=# ''
      continue
    endif
    if get(getbufinfo(w.bufnr), 0, {})->get('name', '') ==# file
      visible = w.winid
      if visible == preferred
        break
      endif
    endif
  endfor
  return visible
enddef

# VS Code 式复用最近活动的编辑器组。只有第一次无法判断目标时才询问。
def ResolveTargetWindow(file: string = ''): number
  var cands = CandidateWindows()
  var preferred = TargetWindow()
  if !empty(file) && TerminalUI()
    var visible = VisibleEditor(cands, preferred, file)
    if visible != 0
      return visible
    endif
  endif
  for w in cands
    if w.winid == preferred
      return w.winid
    endif
  endfor
  if len(cands) == 0
    return 0
  endif
  if len(cands) == 1
    t:simpletree_target_winid = cands[0].winid
    return cands[0].winid
  endif
  var chosen = !!get(g:, 'simpletree_choose_window', 1)
    ? ChooseTargetWindowId(cands)
    : cands[0].winid
  if chosen > 0
    t:simpletree_target_winid = chosen
  endif
  return chosen
enddef

# 去掉尾部斜杠；保留 Unix 根 "/"；保留 Windows 盘根 "C:/" 的形式
def RStripSlash(p: string): string
  if p ==# ''
    return ''
  endif
  # Most normalized paths have neither a trailing separator nor a drive
  # suffix. Skip both regular expressions on the hot containment path.
  var tail = strpart(p, strlen(p) - 1)
  if tail !=# '/' && tail !=# '\' && tail !=# ':'
    return p
  endif
  var q = substitute(p, '[\\/]\+$', '', '')
  # 如果全是斜杠被去没了，说明原本就是根
  if q ==# ''
    return '/'
  endif
  # Windows 盘根保持加斜杠
  if q =~? '^[A-Za-z]:$'
    return q .. '/'
  endif
  return q
enddef

# 规范化为绝对路径，并做统一的尾斜杠处理
def CanonDir(p: string): string
  var ap = AbsPath(p)
  return RStripSlash(ap)
enddef

def AbsPath(p: string): string
  if p ==# ''
    var cwdp = simplify(fnamemodify(getcwd(), ':p'))
    Log('AbsPath resolved empty p to cwd: ' .. cwdp)
    return cwdp
  endif
  var ap = fnamemodify(p, ':p')
  if ap ==# ''
    ap = fnamemodify(getcwd() .. '/' .. p, ':p')
  endif
  ap = simplify(ap)
  return ap
enddef

def ParentDir(p: string): string
  var ap = AbsPath(p)
  var no_trail = RStripSlash(ap)
  var up = fnamemodify(no_trail, ':h')
  return CanonDir(up)
enddef

def IsDir(p: string): bool
  var res = isdirectory(p)
  return res
enddef

def PathJoin(a: string, b: string): string
  if a ==# ''
    return AbsPath(b)
  endif
  if b ==# ''
    return AbsPath(a)
  endif
  return simplify(a .. '/' .. b)
enddef

def PathExists(p: string): bool
  try
    # getftype() also sees dangling symlinks, FIFOs and sockets; these must not
    # be mistaken for a free staging/backup name.
    return getftype(p) !=# ''
  catch
    return filereadable(p) || isdirectory(p)
  endtry
enddef

# 统一分隔符为 / 并做绝对化与尾斜杠处理
def NormPath(p: string): string
  var ap = AbsPath(p)
  # Backslash is a valid Unix filename byte. Treat it as a separator only on
  # platforms where the filesystem does, otherwise completion/execution of a
  # fnameescape()'d literal backslash cannot round-trip.
  if has('win32') || has('win64') || has('win95') || has('win32unix')
    ap = substitute(ap, '\\', '/', 'g')
  endif
  return RStripSlash(ap)
enddef

def PathEq(a: string, b: string): bool
  var x = NormPath(a)
  var y = NormPath(b)
  if &fileignorecase || has('win32') || has('win64') || has('win95') || has('win32unix')
    x = tolower(x)
    y = tolower(y)
  endif
  return x ==# y
enddef

# 判断 p 是否在 root 之下（或等于 root）
def IsSubPath(root: string, p: string): bool
  if root ==# '' || p ==# ''
    return false
  endif
  var r = NormPath(root)
  var a = NormPath(p)

  # Windows 下不区分大小写
  if &fileignorecase || has('win32') || has('win64') || has('win95') || has('win32unix')
    r = tolower(r)
    a = tolower(a)
  endif

  if a ==# r
    return true
  endif

  # 对根 "/" 特判
  if r ==# '/'
    return a =~ '^/'
  endif

  # 盘根如 "C:/" 不追加第二个斜杠；普通目录检查 r + "/"
  var r_prefix = r =~? '^[A-Za-z]:/$' ? r : (r .. '/')
  return stridx(a, r_prefix) == 0
enddef

def ResolvedNormPath(path: string): string
  try
    return NormPath(resolve(AbsPath(path)))
  catch
    return NormPath(path)
  endtry
enddef

# 文件操作以解析后的工作区根为边界。对 symlink 节点本身的重命名/删除/复制
# 只检查其父目录，因为操作作用于链接对象而非链接目标。
def WorkspaceContainsOperationPath(path: string, symlink_leaf: bool = false): bool
  if s_root ==# '' || path ==# ''
    return false
  endif
  var candidate = symlink_leaf && getftype(path) ==# 'link'
    ? fnamemodify(path, ':h')
    : path
  return IsSubPath(ResolvedNormPath(s_root), ResolvedNormPath(candidate))
enddef

# Create a nested directory one component at a time. Every existing symlink is
# resolved and checked before it can be traversed, so input such as link/file
# cannot escape the workspace through an intermediate directory link.
def EnsureWorkspaceDirectory(path: string): bool
  if s_root ==# '' || path ==# ''
    return false
  endif
  var root = NormPath(s_root)
  var target = NormPath(path)
  if !IsSubPath(root, target) || !isdirectory(root)
    return false
  endif
  if PathEq(root, target)
    return WorkspaceContainsOperationPath(root)
  endif

  var relative = strpart(target, strlen(root))
  relative = substitute(relative, '^/', '', '')
  var current = root
  for component in split(relative, '/', 1)
    if component ==# '' || component ==# '.' || component ==# '..'
      return false
    endif
    current = PathJoin(current, component)
    var entry_type = getftype(current)
    if entry_type ==# ''
      try
        call mkdir(current)
      catch
        return false
      endtry
    elseif !isdirectory(current)
      return false
    endif
    if !isdirectory(current) || !WorkspaceContainsOperationPath(current)
      return false
    endif
  endfor
  return PathEq(current, target)
enddef

def TrySystemCopy(src: string, dst: string): bool
  var is_link = getftype(src) ==# 'link'
  # Vim 没有可移植的 readlink/symlink API；符号链接必须交给能保留链接的系统复制。
  if !get(g:, 'simpletree_use_system_copy', 0) && !is_link
    return false
  endif
  if is_link && !has('unix')
    return false
  endif
  if has('unix')
    # cp -a：保留属性，递归复制目录；文件同样可用
    try
      var cmd = printf('cp -a -- %s %s', shellescape(src), shellescape(dst))
      var rc = system(cmd)
      return v:shell_error == 0
    catch
      return false
    endtry
  elseif has('win32') || has('win64')
    try
      if isdirectory(src)
        # robocopy src dst /E /COPYALL /NFL /NDL（返回码为 0 或 1 认为成功）
        var cmd = printf('robocopy %s %s /E /COPYALL /NFL /NDL', shellescape(src), shellescape(dst))
        var rc = system(cmd)
        return (v:shell_error == 0 || v:shell_error == 1)
      else
        # 单文件复制：powershell Copy-Item 或内置 copy
        var cmd = printf('powershell -NoProfile -Command Copy-Item -LiteralPath %s -Destination %s -Force', shellescape(src), shellescape(dst))
        var rc = system(cmd)
        return v:shell_error == 0
      endif
    catch
      return false
    endtry
  endif
  return false
enddef

# 以固定大小的 Blob 分块复制文件，避免把大文件一次性读进 Vim 内存。
def CopyFilePortable(src: string, dst: string): bool
  try
    call mkdir(fnamemodify(dst, ':h'), 'p')
    if exists('*readblob')
      var offset = 0
      var first = true
      while true
        var chunk = readblob(src, offset, 1024 * 1024)
        if len(chunk) == 0
          if first && writefile(0z, dst, 'b') != 0
            return false
          endif
          break
        endif
        if writefile(chunk, dst, first ? 'b' : 'ab') != 0
          return false
        endif
        first = false
        offset += len(chunk)
      endwhile
    elseif writefile(readfile(src, 'b'), dst, 'b') != 0
      return false
    endif
    if exists('*getfperm') && exists('*setfperm')
      var perms = getfperm(src)
      if type(perms) == v:t_string && perms !=# ''
        call setfperm(dst, perms)
      endif
    endif
    return true
  catch
    try | call delete(dst) | catch | endtry
    return false
  endtry
enddef

# 递归复制：文件或目录
def CopyPath(src: string, dst: string): bool
  var source_type = getftype(src)
  if index(['file', 'dir', 'link'], source_type) < 0
    echohl WarningMsg
    echom '[SimpleTree] refusing to copy unsupported filesystem entry: ' .. src
    echohl None
    return false
  endif
  # 优先尝试系统复制
  if TrySystemCopy(src, dst)
    return true
  endif
  if getftype(src) ==# 'link'
    echohl WarningMsg
    echom '[SimpleTree] cannot safely copy symbolic link without a supported system copy command: ' .. src
    echohl None
    return false
  endif
  if source_type ==# 'dir'
    if !isdirectory(dst)
      try
        call mkdir(dst, 'p')
      catch
        return false
      endtry
      try
        if exists('*getfperm') && exists('*setfperm')
          var p = getfperm(src)
          if type(p) == v:t_string && p !=# ''
            call setfperm(dst, p)
          endif
        endif
      catch
      endtry
    endif
    try
      for name in readdir(src)
        if name ==# '.' || name ==# '..'
          continue
        endif
        if !CopyPath(PathJoin(src, name), PathJoin(dst, name))
          return false
        endif
      endfor
    catch
      return false
    endtry
    return true
  elseif source_type ==# 'file'
    return CopyFilePortable(src, dst)
  endif
  return false
enddef

# 递归删除
def DeletePathRecursive(p: string): bool
  if !PathExists(p)
    return true
  endif
  try
    var rc = delete(p, 'rf')
    return rc == 0
  catch
  endtry
  if isdirectory(p)
    try
      for name in readdir(p)
        if name ==# '.' || name ==# '..'
          continue
        endif
        if !DeletePathRecursive(PathJoin(p, name))
          return false
        endif
      endfor
    catch
      return false
    endtry
    try
      return delete(p, 'd') == 0
    catch
      return false
    endtry
  else
    try
      return delete(p) == 0
    catch
      return false
    endtry
  endif
enddef

# 生成与目标同目录的唯一暂存路径，使最终安装可以使用原子 rename。
def UniqueSiblingPath(dst: string, tag: string): string
  var parent = fnamemodify(dst, ':h')
  # 不嵌入原始文件名，避免接近 NAME_MAX 的合法目标无法生成暂存名。
  var seed = printf('.simpletree-%s-%x-%x', tag, getpid(), rand())
  var candidate = PathJoin(parent, seed)
  var index = 0
  while PathExists(candidate)
    index += 1
    candidate = PathJoin(parent, seed .. '-' .. index)
  endwhile
  return candidate
enddef

# 复制先写入同目录暂存项，再交换目标。任何复制失败都不会触碰旧目标。
def CopyPathSafely(src: string, dst: string): dict<any>
  var result: dict<any> = {installed: false, source_removed: false, backup: ''}
  var staged = UniqueSiblingPath(dst, 'staged')
  if !CopyPath(src, staged)
    call DeletePathRecursive(staged)
    return result
  endif

  var backup = ''
  if PathExists(dst)
    backup = UniqueSiblingPath(dst, 'backup')
    if rename(dst, backup) != 0
      call DeletePathRecursive(staged)
      return result
    endif
    result.backup = backup
  endif

  if rename(staged, dst) != 0
    call DeletePathRecursive(staged)
    if backup !=# '' && rename(backup, dst) == 0
      # 旧目标已经还原，那个备份名字下面已经没有东西了，不能再报给用户。
      result.backup = ''
    endif
    return result
  endif
  result.installed = true

  # 报告留在 result.backup 里，由调用方统一提示：守护进程执行的搬运走的是同一个
  # 结果形状，两边不能各喊一次。
  if backup !=# '' && DeletePathRecursive(backup)
    result.backup = ''
  endif
  return result
enddef

# 剪切优先使用同文件系统 rename，避免复制期间变化后再删除源的数据竞态。
# rename 不可用（通常是跨文件系统）时只安装安全副本并保留源，由用户确认后另行删除。
def MovePathSafely(src: string, dst: string): dict<any>
  var result: dict<any> = {installed: false, source_removed: false, backup: ''}
  var backup = ''
  if PathExists(dst)
    backup = UniqueSiblingPath(dst, 'backup')
    if rename(dst, backup) != 0
      return result
    endif
  endif

  if rename(src, dst) == 0
    result.installed = true
    result.source_removed = true
    if backup !=# '' && !DeletePathRecursive(backup)
      result.backup = backup
    endif
    return result
  endif

  if backup !=# '' && rename(backup, dst) != 0
    result.backup = backup
    return result
  endif

  # 跨文件系统：只安装一份完整副本并保留源。复制期间源可能变化，复制完再删除
  # 就是在赌那段窗口里什么都没发生；调用方会报告源仍然存在。
  result = CopyPathSafely(src, dst)
  result.source_removed = false
  return result
enddef

# 同目录重命名的安全交换：先备份旧目标，失败时立即还原。
def RenamePathSafely(src: string, dst: string): bool
  # 大小写不敏感文件系统上的纯大小写改名需要经过一个中间名。
  if PathEq(src, dst) && src !=# dst
    var intermediate = UniqueSiblingPath(src, 'rename')
    if rename(src, intermediate) != 0
      return false
    endif
    if rename(intermediate, dst) == 0
      return true
    endif
    if rename(intermediate, src) != 0
      echohl ErrorMsg
      echom '[SimpleTree] case-only rename rollback failed; source is at: ' .. intermediate
      echohl None
    endif
    return false
  endif

  var backup = ''
  if PathExists(dst)
    backup = UniqueSiblingPath(dst, 'backup')
    if rename(dst, backup) != 0
      return false
    endif
  endif
  if rename(src, dst) != 0
    if backup !=# '' && rename(backup, dst) != 0
      echohl ErrorMsg
      echom '[SimpleTree] rename rollback failed; original target is at: ' .. backup
      echohl None
    endif
    return false
  endif
  if backup !=# '' && !DeletePathRecursive(backup)
    echohl WarningMsg
    echom '[SimpleTree] rename succeeded; old target backup remains at: ' .. backup
    echohl None
  endif
  return true
enddef

# 重命名/冲突改名只接受一个安全的文件名片段。
def SafeLeafName(name: string): string
  if name ==# '' || name ==# '.' || name ==# '..' || name =~# '[\\/\r\n]'
    return ''
  endif
  if has('win32') || has('win64')
    if name =~# '[<>:"|?*]' || name =~# '[ .]$'
      return ''
    endif
    if name =~? '^\%(CON\|PRN\|AUX\|NUL\|COM[1-9]\|LPT[1-9]\)\%\(\..*\)\?$'
      return ''
    endif
  endif
  return name
enddef

# 冲突处理：询问覆盖或改名或放弃
# 返回最终目标路径，或空字符串表示取消
# reserved 是本批操作中已经分配、但还没有落盘的目标。批量粘贴异步执行时磁盘上
# 还看不到它们，两个同名来源会因此互相覆盖而不询问；把它们当作"已存在"即可。
def ResolveConflict(destDir: string, base: string, reserved: dict<bool> = {}): string
  var dst = PathJoin(destDir, base)
  if !IsSubPath(destDir, dst) || PathEq(destDir, dst)
    echohl ErrorMsg | echom '[SimpleTree] target must stay inside destination directory' | echohl None
    return ''
  endif
  if !PathExists(dst) && !has_key(reserved, dst)
    return dst
  endif
  var prompt = 'Target exists: ' .. dst .. '. [o]verwrite / [r]ename / [c]ancel: '
  var ans = input(prompt)
  if ans ==# 'o' || ans ==# 'O'
    return dst
  elseif ans ==# 'r' || ans ==# 'R'
    var newname = input('New name: ', base)
    if SafeLeafName(newname) ==# ''
      echohl ErrorMsg | echom '[SimpleTree] enter a single safe file name' | echohl None
      return ''
    endif
    return ResolveConflict(destDir, newname, reserved)
  else
    return ''
  endif
enddef

# 新建时：循环直到唯一名字或取消
def AskUniqueName(destDir: string, base: string, reserved: dict<bool> = {}): string
  var name = base
  while name !=# ''
    var dst = PathJoin(destDir, name)
    if !IsSubPath(destDir, dst) || PathEq(destDir, dst)
      echohl ErrorMsg | echom '[SimpleTree] target must stay inside destination directory' | echohl None
      return ''
    endif
    if !PathExists(dst) && !has_key(reserved, dst)
      return dst
    endif
    name = input('Exists: ' .. dst .. ' . Input another name (empty to cancel): ', name .. ' copy')
  endwhile
  return ''
enddef

# VS Code 的新建输入允许 foo/bar.ext；限制为目标目录内的相对路径。
def SafeRelativeName(name: string): string
  var rel = substitute(trim(name), '\\', '/', 'g')
  if rel ==# '' || rel =~# '^/' || rel =~? '^[A-Za-z]:'
    return ''
  endif
  var parts = split(rel, '/', 1)
  if len(parts) == 0
    return ''
  endif
  for part in parts
    if part ==# '' || part ==# '.' || part ==# '..'
      return ''
    endif
  endfor
  return join(parts, '/')
enddef

# 找出与一个文件或目录子树关联的普通 Vim 缓冲区。
def BuffersForPath(path: string, subtree: bool, match_resolved_identity: bool = true): list<dict<any>>
  var matches: list<dict<any>> = []
  if path ==# ''
    return matches
  endif
  var resolved_root = ResolvedNormPath(path)
  for info in getbufinfo()
    var buftype = getbufvar(info.bufnr, '&buftype')
    if (buftype !=# '' && buftype !=# 'acwrite') || get(info, 'name', '') ==# ''
      continue
    endif
    var buffer_path = NormPath(info.name)
    var resolved_buffer = ResolvedNormPath(info.name)
    var lexical_match = subtree ? IsSubPath(path, buffer_path) : PathEq(path, buffer_path)
    var identity_match = match_resolved_identity && (subtree
      ? IsSubPath(resolved_root, resolved_buffer)
      : PathEq(resolved_root, resolved_buffer))
    if lexical_match || identity_match
      matches->add({
        bufnr: info.bufnr,
        path: buffer_path,
        modified: !!get(info, 'changed', getbufvar(info.bufnr, '&modified')),
      })
    endif
  endfor
  return matches
enddef

def RefuseModifiedBuffers(path: string, subtree: bool, action: string,
    match_resolved_identity: bool = true): bool
  var modified = BuffersForPath(path, subtree, match_resolved_identity)
    ->filter((_, item) => item.modified)
  if len(modified) == 0
    return false
  endif
  var names = modified->mapnew((_, item) => fnamemodify(item.path, ':~:.'))
  if len(names) > 3
    names = names[0 : 2]
  endif
  echohl ErrorMsg
  echom printf('[SimpleTree] refusing to %s: save or discard modified buffer(s): %s%s',
    action, join(names, ', '), len(modified) > 3 ? ', ...' : '')
  echohl None
  return true
enddef

def WipeBuffersForPath(path: string, subtree: bool, match_resolved_identity: bool = true)
  for item in BuffersForPath(path, subtree, match_resolved_identity)
    # 调用者已经做过 modified 预检；仍不使用 !，防止竞态时静默丢内容。
    try
      execute 'silent bwipeout ' .. item.bufnr
    catch
      echohl WarningMsg
      echom '[SimpleTree] could not close buffer safely: ' .. item.path
      echohl None
    endtry
  endfor
enddef

def BufferRenamePlan(old_path: string, new_path: string, subtree: bool): list<dict<any>>
  var plan: list<dict<any>> = []
  var old_root = NormPath(old_path)
  var new_root = NormPath(new_path)
  # A rename migrates a lexical path namespace. Buffers reached through a
  # different symlink alias may share content identity, but their names do not
  # live below old_root and must never be rewritten by suffix arithmetic.
  for item in BuffersForPath(old_root, subtree, false)
    var destination = new_root
    if subtree && !PathEq(item.path, old_root)
      destination = new_root .. strpart(item.path, strlen(old_root))
    endif
    plan->add({bufnr: item.bufnr, old_path: item.path, new_path: destination})
  endfor
  return plan
enddef

# :file 是 Vim 唯一可靠的缓冲区改名入口。在可见窗口执行；隐藏缓冲区则借用临时窗口。
def RenameOneBuffer(bufnr: number, new_path: string): bool
  var wins = win_findbuf(bufnr)
  if len(wins) > 0
    try
      call win_execute(wins[0], 'silent keepalt file ' .. fnameescape(new_path))
      return true
    catch
      return false
    endtry
  endif

  var return_win = win_getid()
  var temp_win = 0
  try
    execute 'noautocmd botright new'
    temp_win = win_getid()
    execute 'silent noautocmd buffer ' .. bufnr
    execute 'silent keepalt file ' .. fnameescape(new_path)
    execute 'noautocmd close'
    if win_id2win(return_win) > 0
      call win_gotoid(return_win)
    endif
    return true
  catch
    var rename_error = v:exception
    if temp_win != 0 && win_id2win(temp_win) > 0
      try | call win_execute(temp_win, 'silent! noautocmd close!') | catch | endtry
    endif
    if win_id2win(return_win) > 0
      call win_gotoid(return_win)
    endif
    Log('hidden buffer rename failed: ' .. rename_error, 'WarningMsg')
    return false
  endtry
enddef

def ApplyBufferRenamePlan(plan: list<dict<any>>)
  for item in plan
    if !bufexists(item.bufnr)
      continue
    endif
    if !RenameOneBuffer(item.bufnr, item.new_path)
      echohl WarningMsg
      echom '[SimpleTree] file moved, but buffer rename failed: ' .. item.old_path
      echohl None
      # 旧名缓冲区已通过 modified 预检；安全关闭可避免后续保存时重建旧路径。
      try | execute 'silent bwipeout ' .. item.bufnr | catch | endtry
    endif
  endfor
enddef

def TrashCommand(path: string): list<string>
  if !ConfFlag('simpletree_use_trash', true)
    return []
  endif
  if has('unix') && executable('gio')
    return ['gio', 'trash', path]
  endif
  if executable('trash-put')
    return ['trash-put', path]
  endif
  if (has('mac') || has('macunix')) && executable('trash')
    return ['trash', path]
  endif
  return []
enddef

def ShellJoin(command: list<string>): string
  return command->mapnew((_, argument) => shellescape(argument))->join(' ')
enddef

def MoveToTrash(path: string): bool
  var cmd = TrashCommand(path)
  if len(cmd) == 0
    return false
  endif
  try
    call system(ShellJoin(cmd))
    return v:shell_error == 0
  catch
    return false
  endtry
enddef

# 只刷新一个目录并在展开时重新扫描
def InvalidateAndRescan(dir_path: string)
  CancelPending(dir_path)
  if has_key(s_cache, dir_path)
    call remove(s_cache, dir_path)
  endif
  if has_key(s_cache_has_metadata, dir_path)
    call remove(s_cache_has_metadata, dir_path)
  endif
  if has_key(s_loading, dir_path)
    call remove(s_loading, dir_path)
  endif
  if has_key(s_scan_errors, dir_path)
    call remove(s_scan_errors, dir_path)
  endif
  s_filter_memo = {}
  BumpRenderEpoch()
  if GetNodeState(dir_path).expanded
    ScanDirAsync(dir_path)
  endif
  # 所有文件操作都会经过这里；git 装饰随之刷新（去抖后合并）。
  GitStatusRefresh()
enddef

def IsActionableNode(node: dict<any>): bool
  return !empty(node)
    && get(node, 'path', '') !=# ''
    && !get(node, 'loading', v:false)
    && !get(node, 'error', v:false)
enddef

# 操作目的目录：目录取自身；文件取父目录
def TargetDirForNode(node: dict<any>): string
  if !IsActionableNode(node)
    return ''
  endif
  return node.is_dir ? node.path : fnamemodify(node.path, ':h')
enddef

def BufValid(): bool
  var ok = s_bufnr > 0 && bufexists(s_bufnr)
  return ok
enddef

def TabToken(tabnr: number = 0): string
  var t = tabnr > 0 ? tabnr : tabpagenr()
  var token = gettabvar(t, 'simpletree_tab_token', '')
  if type(token) != v:t_string || token ==# ''
    s_tab_seq += 1
    token = 't' .. s_tab_seq
    settabvar(t, 'simpletree_tab_token', token)
  endif
  return token
enddef

# The tree buffer is shared, but each tab keeps its own last editor. Tab-local
# ownership also disappears with the tab instead of leaking into a later one.
def TargetWindow(): number
  var id = get(t:, 'simpletree_target_winid', 0)
  return type(id) == v:t_number && id > 0 && win_id2win(id) > 0 ? id : 0
enddef

def ActivePath(tabnr: number = 0): string
  var path = gettabvar(tabnr > 0 ? tabnr : tabpagenr(), 'simpletree_active_path', '')
  return type(path) == v:t_string ? path : ''
enddef

def TabRecord(): dict<number>
  var token = TabToken()
  if !has_key(s_tabs, token)
    s_tabs[token] = {winid: 0, matchid: -1}
  endif
  return s_tabs[token]
enddef

# 丢弃已经消失的树窗口。win_id2tabwin() 是唯一跨 tabpage 有效的窗口查询,
# win_id2win() 在这里会把别的 tab 的活窗口误判成死的。
def PruneTabs()
  for [token, rec] in items(s_tabs)
    if rec.winid == 0 || win_id2tabwin(rec.winid)[0] == 0
        || winbufnr(rec.winid) != s_bufnr
      remove(s_tabs, token)
    endif
  endfor
enddef

# 仍然活着的树窗口，按 tab 记录的顺序。
def TreeWindows(): list<number>
  PruneTabs()
  return values(s_tabs)->mapnew((_, rec) => rec.winid)
enddef

# 当前 tabpage 的树窗口，没有则 0。副作用:刷新 s_winid 备忘,使得所有
# "先 WinValid() 再用 s_winid" 的调用点自动指向当前 tab 的窗口。
def TreeWin(): number
  var rec = TabRecord()
  if rec.winid == 0 || win_id2win(rec.winid) <= 0 || winbufnr(rec.winid) != s_bufnr
    # 记录缺失或过期(例如窗口被 :only 关掉后又重开):按 buffer 重新认领。
    rec.winid = 0
    if s_bufnr > 0
      var tabnr = tabpagenr()
      for info in getwininfo()
        if info.bufnr == s_bufnr && get(info, 'tabnr', 0) == tabnr
          rec.winid = info.winid
          break
        endif
      endfor
    endif
    if rec.winid == 0
      rec.matchid = -1
    endif
  endif
  s_winid = rec.winid
  return rec.winid
enddef

def WinValid(): bool
  return TreeWin() != 0
enddef

def OtherWindowId(): number
  var cands = CandidateWindows()
  return len(cands) > 0 ? cands[0].winid : 0
enddef

def Log(msg: string, hl: string = 'None')
  if get(g:, 'simpletree_debug', 0) == 0
    return
  endif
  try
    echohl hl
    echom '[SimpleTree] ' .. msg
  catch
  finally
    echohl None
  endtry
enddef

def GetNodeState(path: string): dict<any>
  if !has_key(s_state, path)
    s_state[path] = {expanded: false}
  endif
  return s_state[path]
enddef

# =============================================================
# 后端（合并）
# =============================================================
def BNextId(): number
  s_bnext_id += 1
  return s_bnext_id
enddef

# Streaming list requests do not go through jvide#core#Request(): one logical
# reply is several list_chunk events, so the supervisor cannot know which one
# is final.  Give that stream its own deadline; otherwise a daemon that sends
# an early chunk and never sends done leaves s_loading/s_pending wedged forever.
def ScanRequestTimeout(): number
  var configured = get(g:, 'simpletree_scan_timeout', 15000)
  if type(configured) != v:t_number || configured <= 0
    return 0
  endif
  return min([600000, max([100, configured])])
enddef

def RemoveBackendCallback(id: number): dict<any>
  if id <= 0 || !has_key(s_bcbs, id)
    return {}
  endif
  var entry = remove(s_bcbs, string(id))
  var timer = get(entry, 'timer', 0)
  if timer > 0
    try | timer_stop(timer) | catch | endtry
  endif
  return entry
enddef

def ClearBackendCallbacks()
  for id in keys(s_bcbs)
    RemoveBackendCallback(str2nr(id))
  endfor
enddef

def ListRequestTimedOut(id: number)
  var entry = RemoveBackendCallback(id)
  if empty(entry)
    return
  endif
  if BIsRunning()
    BSend({type: 'cancel', id: id})
  endif
  try
    entry.OnError('directory scan timed out')
  catch
    Log('timeout callback failed: ' .. v:exception)
  endtry
enddef

def ArmListRequestTimeout(id: number)
  var timeout = ScanRequestTimeout()
  if timeout <= 0 || !has_key(s_bcbs, id)
    return
  endif
  s_bcbs[id].timer = timer_start(timeout, (_) => ListRequestTimedOut(id))
enddef

# 进程生命周期交给 JVide supervisor：job_status 真实存活判定、
# 代际守卫、指数退避自动重启与崩溃循环熔断。协议解码仍留在本文件，
# DispatchLine() 作为 headless 测试的注入点必须保持按行接收。
var s_core_ready: bool = false

def SetupCore()
  if s_core_ready
    return
  endif
  s_core_ready = true
  simpletree#core#Setup({
    name: 'SimpleTree',
    path_var: 'simpletree_daemon_path',
    debug_var: 'simpletree_debug',
    codec: 'raw',
    OnLine: DispatchLine,
    OnStart: OnBackendStart,
    OnExit: OnBackendExit,
  })
enddef

def BFindBackend(): string
  SetupCore()
  return simpletree#core#FindExe()
enddef

def BIsRunning(): bool
  return simpletree#core#IsRunning()
enddef

# 新进程没有任何会话状态：重新握手，pong 到达后补挂 watch 与 git 状态。
def OnBackendStart()
  ResetBackendSessionState()
  simpletree#core#Send({type: 'ping', id: BNextId()})
enddef

def OnBackendExit(code: number, restarting: bool)
  ClearBackendCallbacks()
  ResetBackendSessionState()
  # During VimLeavePre the open tree gets no Close() event. The job's
  # final callback must not render the sidebar or report a shutdown as a crash.
  if type(v:exiting) == v:t_none
    BackendCrashed(restarting)
  endif
enddef

def HasCap(name: string): bool
  return get(s_backend_caps, name, false)
enddef

def ApplyCapabilities(caps: list<any>, protocol: number)
  s_backend_caps = {}
  for cap in caps
    if type(cap) == v:t_string
      s_backend_caps[cap] = true
    endif
  endfor
  s_backend_protocol = protocol
  # 能力确认后补挂：已展开目录的 watch 与首次 git 状态查询。
  WatchExpandedDirs()
  GitStatusRefresh()
enddef

# 协议事件统一分发。独立成函数以便 headless 测试直接注入协议行。
export def DispatchLine(line: string)
  if line ==# ''
    return
  endif
  var ev: any
  try
    ev = json_decode(line)
  catch
    return
  endtry
  if type(ev) != v:t_dict || !has_key(ev, 'type')
    return
  endif
  if ev.type ==# 'list_chunk' || ev.type ==# 'search_chunk'
    var id = ev.id
    if has_key(s_bcbs, id)
      if has_key(ev, 'entries')
        try
          s_bcbs[id].OnChunk(ev.entries)
        catch
          Log('chunk callback failed: ' .. v:exception)
        endtry
      endif
      var warnings = get(ev, 'warnings', [])
      if type(warnings) == v:t_list && len(warnings) > 0
        Log('backend warnings: ' .. join(warnings[0 : 2], '; '))
      endif
      if get(ev, 'done', v:false)
        try
          s_bcbs[id].OnDone()
        catch
          Log('done callback failed: ' .. v:exception)
        endtry
        RemoveBackendCallback(id)
      endif
    endif
  elseif ev.type ==# 'fs_op_done'
    FinishFsOp(get(ev, 'id', 0), ev)
  elseif ev.type ==# 'error'
    var id = get(ev, 'id', 0)
    var msg2 = get(ev, 'message', '')
    if id != 0 && has_key(s_bcbs, id)
      try
        s_bcbs[id].OnError(msg2)
      catch
        Log('error callback failed: ' .. v:exception)
      endtry
      RemoveBackendCallback(id)
    endif
    # 被拒绝的搬运也必须结束作业链，否则粘贴会挂在那一项上。
    FinishFsOp(id, {message: msg2})
  elseif ev.type ==# 'ok'
    var id = get(ev, 'id', 0)
    if id != 0 && has_key(s_bcbs, id)
      try
        s_bcbs[id].OnDone()
      catch
        Log('ok callback failed: ' .. v:exception)
      endtry
      RemoveBackendCallback(id)
    endif
  elseif ev.type ==# 'pong'
    ApplyCapabilities(get(ev, 'capabilities', []), get(ev, 'protocol_version', 1))
  elseif ev.type ==# 'fs_event'
    var dirs = get(ev, 'dirs', [])
    if type(dirs) == v:t_list
      var scopes = get(ev, 'ignore_scopes', [])
      OnFsEvent(dirs, type(scopes) == v:t_list ? scopes : [])
    endif
  elseif ev.type ==# 'git_status'
    OnGitStatusEvent(ev)
  endif
enddef

def BackendCrashed(restarting: bool = false)
  FailPendingFsOps(restarting
    ? 'backend restarting; the operation did not finish'
    : 'backend exited; the operation did not finish')
  var failed_paths = keys(s_loading)
  try
    for [p, id] in items(s_pending)
      try | BCancel(id) | catch | endtry
    endfor
  catch
  endtry
  s_pending = {}
  s_loading = {}
  s_loading_has_metadata = {}
  for path in failed_paths
    if has_key(s_cache, path)
      call remove(s_cache, path)
    endif
    if has_key(s_cache_has_metadata, path)
      call remove(s_cache_has_metadata, path)
    endif
    s_scan_errors[path] = restarting
      ? 'backend restarting…'
      : 'backend exited; press R to retry'
    if isdirectory(path)
      s_dir_mtimes[path] = GetDirMtime(path)
    endif
  endfor
  if !s_open
    return
  endif
  if !restarting
    echohl ErrorMsg
    echom '[SimpleTree] backend exited. State cleared. Please retry.'
    echohl None
  endif
  Render()
enddef

def BEnsureBackend(cmd: string = ''): bool
  SetupCore()
  if cmd !=# ''
    simpletree#core#Configure('path_var', 'simpletree_daemon_path')
  endif
  return simpletree#core#Ensure()
enddef

def BStop(): void
  CancelGitFilter()
  SetupCore()
  FailPendingFsOps('backend stopped; the operation did not finish')
  simpletree#core#Stop()
  ClearBackendCallbacks()
  ResetBackendSessionState()
enddef

def BSend(req: dict<any>): bool
  return simpletree#core#Send(req)
enddef

def BList(path: string, show_hidden: bool, git_ignore: bool, max: number, with_metadata: bool, OnChunk: func, OnDone: func, OnError: func): number
  if !BEnsureBackend()
    try
      OnError('backend not available')
    catch
    endtry
    return 0
  endif
  var id = BNextId()
  s_bcbs[id] = {OnChunk: OnChunk, OnDone: OnDone, OnError: OnError, timer: 0}
  if !BSend({type: 'list', id: id, path: path, show_hidden: show_hidden,
      git_ignore: git_ignore, max: max, meta: with_metadata})
    RemoveBackendCallback(id)
    try
      OnError('failed to send request to backend')
    catch
    endtry
    return 0
  endif
  ArmListRequestTimeout(id)
  return id
enddef

# =============================================================
# fs-ops：把字节搬运交给守护进程
# =============================================================
# 复制的每一个字节过去都由 Vimscript 在主线程上搬：readblob 分块读、逐块
# writefile、每个目录一次 readdir。粘贴一个 target/ 或 node_modules/ 会把编辑器
# 冻住——不重绘、不响应 CTRL-C、没有进度——直到复制结束。守护进程恰好在这段
# 时间里闲着，所以工作属于那边。
#
# 留在这边的是策略：工作区包含性、未保存缓冲区拒绝、冲突提示，以及提示之后的
# 重新验证。它们依赖守护进程看不到的编辑器状态，一条也不能下放。
var s_fsop_cbs: dict<func> = {}   # 请求 id -> Done(outcome)

def FsOpsEnabled(): bool
  return HasCap('fs-ops') && !!get(g:, 'simpletree_async_fs_ops', 1) && BIsRunning()
enddef

# 协议里的布尔是 v:true/v:false，作业代码只想看 Vim 的 bool；同时补齐守护进程
# 在错误路径上不会发的字段，让调用方永远拿到同一个形状。
def NormalizeFsOutcome(ev: dict<any>): dict<any>
  return {
    installed: !!get(ev, 'installed', v:false),
    source_removed: !!get(ev, 'source_removed', v:false),
    backup: get(ev, 'backup', ''),
    message: get(ev, 'message', ''),
  }
enddef

def FinishFsOp(id: number, ev: dict<any>)
  if id == 0 || !has_key(s_fsop_cbs, id)
    return
  endif
  var Done = s_fsop_cbs[id]
  call remove(s_fsop_cbs, id)
  try
    Done(NormalizeFsOutcome(ev))
  catch
    Log('fs-op callback failed: ' .. v:exception)
  endtry
enddef

# 后端在一次搬运中途消失时，把还在等待的作业当作失败结束。否则粘贴链会静默
# 断在半路：剪贴板、标记和渲染都停在中间状态，而用户没有收到任何提示。
def FailPendingFsOps(reason: string)
  for id in keys(s_fsop_cbs)
    FinishFsOp(str2nr(id), {message: reason})
  endfor
enddef

def BFsOp(op: string, src: string, dst: string, Done: func): number
  if !FsOpsEnabled()
    return 0
  endif
  var id = BNextId()
  s_fsop_cbs[id] = Done
  if !BSend({type: 'fs_op', id: id, op: op, src: src, dst: dst})
    call remove(s_fsop_cbs, id)
    return 0
  endif
  return id
enddef

def BCancel(id: number): void
  if id <= 0
    return
  endif
  if has_key(s_bcbs, id)
    RemoveBackendCallback(id)
  endif
  if BIsRunning()
    BSend({type: 'cancel', id: id})
  endif
enddef

# 取消所有只属于当前前端会话的异步工作。完整缓存与展开状态保留，便于下次打开复用。
def CancelFrontendWork()
  if s_render_timer != 0
    try
      call timer_stop(s_render_timer)
    catch
    endtry
    s_render_timer = 0
  endif
  if s_reveal_timer != 0
    try
      call timer_stop(s_reveal_timer)
    catch
    endtry
    s_reveal_timer = 0
  endif
  s_reveal_target = ''
  s_reveal_generation += 1
  s_reveal_waiting = {}
  if s_fs_refresh_timer != 0
    try
      call timer_stop(s_fs_refresh_timer)
    catch
    endtry
    s_fs_refresh_timer = 0
  endif
  s_fs_pending_dirs = {}
  s_fs_pending_ignore = {}
  if s_git_timer != 0
    try
      call timer_stop(s_git_timer)
    catch
    endtry
    s_git_timer = 0
  endif
  # 会话结束后到达的搜索结果不能再写 quickfix。
  s_search_id = 0

  # 流式列表在 done 前写入的缓存只是半成品；取消后必须失效，避免下次打开当成完整结果。
  for p in keys(s_loading)
    if has_key(s_cache, p)
      call remove(s_cache, p)
    endif
    if has_key(s_cache_has_metadata, p)
      call remove(s_cache_has_metadata, p)
    endif
  endfor
  for [p, id] in items(s_pending)
    try
      BCancel(id)
    catch
    endtry
  endfor
  s_pending = {}
  s_loading = {}
  s_loading_has_metadata = {}
  # 也清掉尚未进入 s_pending 或已经脱离路径索引的旧请求回调。
  ClearBackendCallbacks()
enddef

def EndFrontendSession()
  ClosePath()
  if exists('#SimpleTreeMouse#KeyInputPre')
    autocmd! SimpleTreeMouse KeyInputPre
  endif
  if exists('#SimpleTreeReturn#WinClosed')
    autocmd! SimpleTreeReturn WinClosed
  endif
  s_disclosure_press = []
  s_last_disclosure = []
  if s_layout_timer != -1
    timer_stop(s_layout_timer)
    s_layout_timer = -1
  endif
  CancelGitFilter()
  if s_open
    # 关树是"这棵树今天长成什么样"最后一次还说得清的时刻：UnwatchAllDirs()
    # 之后展开集合还在，但会话已经不是会话了。
    PersistSessionState()
    UnwatchAllDirs()
    if FilterActive()
      ResetFilter()
      BumpRenderEpoch()
    endif
    s_open = false
    s_render_deferred = false
    s_session_generation += 1
    Emit('Close', {root: s_root})
  endif
  CancelFrontendWork()
enddef

# =============================================================
# 协议 v2：watch / git status / User 事件 / 过滤
# =============================================================
def ResetBackendSessionState()
  s_backend_caps = {}
  s_backend_protocol = 0
  s_policy_watch_root = ''
  s_watched = {}
  s_watch_failed = {}
  s_git_status = {}
  BumpRenderEpoch()
  s_git_repo_root = ''
  s_git_repo_roots = []
  s_git_last_error = ''
  s_git_last_ok = 0
enddef

# doautocmd User SimpleTree{name}；无监听零开销。数据经 g:simpletree_event 传递。
def Emit(name: string, data: dict<any> = {})
  if !exists('#User#SimpleTree' .. name)
    return
  endif
  g:simpletree_event = data
  try
    execute 'doautocmd <nomodeline> User SimpleTree' .. name
  catch
    Log('event handler failed for ' .. name .. ': ' .. v:exception)
  endtry
enddef

def WatcherEnabled(): bool
  return ConfFlag('simpletree_use_watcher', true) && s_root_opts.watch && HasCap('watch')
enddef

def WatchDir(path: string)
  if !WatcherEnabled() || path ==# ''
    return
  endif
  if has_key(s_watched, path) || has_key(s_watch_failed, path)
    return
  endif
  var id = BNextId()
  s_watched[path] = true
  var p = path
  s_bcbs[id] = {
    OnChunk: (_) => {
    },
    OnDone: () => {
    },
    OnError: (msg) => {
      # 该目录 watch 失败（如 inotify 上限），回退 mtime 轮询。
      if has_key(s_watched, p)
        call remove(s_watched, p)
      endif
      s_watch_failed[p] = true
      Log('watch failed for ' .. p .. ': ' .. msg)
    },
  }
  if !BSend({type: 'watch', id: id, path: path})
    if has_key(s_bcbs, id)
      call remove(s_bcbs, id)
    endif
    if has_key(s_watched, path)
      call remove(s_watched, path)
    endif
  endif
enddef

def UnwatchDir(path: string)
  if !has_key(s_watched, path)
    return
  endif
  call remove(s_watched, path)
  if !BIsRunning()
    return
  endif
  var id = BNextId()
  s_bcbs[id] = {
    OnChunk: (_) => {
    },
    OnDone: () => {
    },
    OnError: (_) => {
    },
  }
  if !BSend({type: 'unwatch', id: id, path: path}) && has_key(s_bcbs, id)
    call remove(s_bcbs, id)
  endif
enddef

def SyncPolicyWatch(root: string)
  if !HasCap('watch-ignore-policy') || root ==# s_policy_watch_root
    return
  endif
  var id = BNextId()
  s_bcbs[id] = {
    OnChunk: (_) => {
    },
    OnDone: () => {
    },
    OnError: (msg) => {
      Log('ignore policy watch failed: ' .. msg)
    },
  }
  if BSend({type: 'watch_policy', id: id, root: root ==# '' ? null : root})
    s_policy_watch_root = root
  else
    call remove(s_bcbs, id)
  endif
enddef

def WatchExpandedDirs()
  if !WatcherEnabled() || s_root ==# ''
    return
  endif
  WatchDir(s_root)
  SyncPolicyWatch(s_git_ignore ? s_root : '')
  # s_state 跨换根保留（旧根的展开状态在回到那棵树时还要用），所以这里必须按当前
  # 根过滤：否则换根后旧根下的目录会被重新 watch，事件推回来也没有对应的行。
  for [p, st] in items(s_state)
    if get(st, 'expanded', v:false) && IsSubPath(s_root, p) && isdirectory(p)
      WatchDir(p)
    endif
  endfor
enddef

def UnwatchAllDirs()
  SyncPolicyWatch('')
  for p in keys(s_watched)
    UnwatchDir(p)
  endfor
  s_watch_failed = {}
enddef

# fs_event 已在 daemon 侧去抖；这里再合并一拍，处理连续推送与展开状态过滤。
def OnFsEvent(dirs: list<any>, scopes: list<any>)
  if !s_open
    return
  endif
  for d in dirs
    if type(d) == v:t_string && d !=# ''
      s_fs_pending_dirs[d] = true
    endif
  endfor
  if s_git_ignore
    for scope in scopes
      if type(scope) == v:t_string && scope !=# '' && PathVisibleInTree(scope)
        s_fs_pending_ignore[scope] = true
      endif
    endfor
  endif
  if s_fs_refresh_timer != 0
    return
  endif
  var session_generation = s_session_generation
  s_fs_refresh_timer = timer_start(50, (id) => {
    if s_fs_refresh_timer == id
      s_fs_refresh_timer = 0
    endif
    if !s_open || session_generation != s_session_generation
      s_fs_pending_dirs = {}
      s_fs_pending_ignore = {}
      return
    endif
    var pending = s_fs_pending_dirs
    var ignore_scopes = keys(s_fs_pending_ignore)
    s_fs_pending_dirs = {}
    s_fs_pending_ignore = {}
    if s_git_ignore && !empty(ignore_scopes)
      # A collapsed child may have a cached listing even after UnwatchDir.
      # Expire only cached or in-flight entries underneath the changed rules.
      for path in keys(s_cache) + keys(s_loading) + keys(s_scan_errors)
        for scope in ignore_scopes
          if PathEq(scope, path) || IsSubPath(scope, path)
            pending[path] = true
            break
          endif
        endfor
      endfor
    endif
    RefreshDirs(keys(pending))
  })
enddef

# 定点失效并重扫一组目录，保持光标所在节点。轮询与 watch 共用此路径。
def RefreshDirs(dirs: list<string>)
  if !s_open || len(dirs) == 0
    return
  endif
  var touched = false
  for dir_path in dirs
    if !PathVisibleInTree(dir_path)
      continue
    endif
    touched = true
    if get(GetNodeState(dir_path), 'expanded', false)
      # 展开中的目录：保留旧缓存原地强制重扫。行数不抖动，光标不动，
      # 无需 RevealPath 拉回（旧实现先清缓存导致树身塌缩、光标来回闪）。
      ScanDirAsync(dir_path, true)
    else
      # 未展开的目录只失效缓存，等下次展开时再扫
      if has_key(s_cache, dir_path)
        call remove(s_cache, dir_path)
      endif
      if has_key(s_cache_has_metadata, dir_path)
        call remove(s_cache_has_metadata, dir_path)
      endif
      if has_key(s_scan_errors, dir_path)
        call remove(s_scan_errors, dir_path)
      endif
      CancelPending(dir_path)
      if has_key(s_loading, dir_path)
        call remove(s_loading, dir_path)
      endif
    endif
  endfor
  if !touched
    return
  endif
  s_filter_memo = {}
  BumpRenderEpoch()
  UpdateDirMtimes(dirs)
  GitStatusRefresh()
  ScheduleRender()
enddef

def PathVisibleInTree(path: string): bool
  if s_root ==# ''
    return false
  endif
  return PathEq(path, s_root) || IsSubPath(s_root, path)
enddef

# ---------------- git status ----------------
def GitStatusEnabled(): bool
  return ConfFlag('simpletree_git_status', true) && s_root_opts.git && HasCap('git-status')
enddef

# git_status 曾经是"发出去就不管"：DispatchLine() 只在 s_bcbs 里有对应 id 时
# 才分发 error，所以树根不在 git 仓库内、索引损坏这类失败连一行日志都没有,
# 而 :SimpleTreeHealth 还从能力位断言 "git status: active"。现在每个请求都带
# 一个真回调；成功路径由 OnGitStatusEvent() 按 id 摘除。
def SendGitStatus(force: bool)
  var req_id = BNextId()
  s_git_request_id = req_id
  # 一次请求可能覆盖多个仓库，回复因此是一串事件而不是一条。第一条到达时才清
  # 空旧结果：提前清会让树在整个查询期间丢掉所有标记。
  s_git_awaiting_first = true
  s_bcbs[req_id] = {
    OnChunk: (_) => {
    },
    OnDone: () => {
    },
    OnError: (msg) => {
      if req_id != s_git_request_id
        return
      endif
      s_git_last_error = msg
      # 一个仓库都没找到时旧标记就是错的：它们属于上一个根。
      if s_git_awaiting_first
        s_git_awaiting_first = false
        s_git_status = {}
        s_git_repo_roots = []
        s_git_repo_root = ''
        BumpRenderEpoch()
        ScheduleRender()
      endif
      Log('git status failed: ' .. msg, 'WarningMsg')
    },
  }
  if !BSend({type: 'git_status', id: req_id, path: s_root, force: force})
    if has_key(s_bcbs, req_id)
      call remove(s_bcbs, req_id)
    endif
    s_git_last_error = 'failed to send git_status request'
  endif
enddef

def GitStatusRefresh(force: bool = false)
  if !GitStatusEnabled() || s_root ==# '' || !s_open
    return
  endif
  if s_git_timer != 0
    try | call timer_stop(s_git_timer) | catch | endtry
    s_git_timer = 0
  endif
  var session_generation = s_session_generation
  s_git_timer = timer_start(200, (id) => {
    if s_git_timer == id
      s_git_timer = 0
    endif
    if !s_open || session_generation != s_session_generation
      return
    endif
    SendGitStatus(force)
  })
enddef

def OnGitStatusEvent(ev: dict<any>)
  var event_id = get(ev, 'id', 0)
  # 迟到的旧请求会把它那一批仓库的状态混进新的根里，所以按 id 丢弃。
  if event_id != 0 && event_id != s_git_request_id
    if has_key(s_bcbs, event_id)
      remove(s_bcbs, event_id)
    endif
    return
  endif
  # 一次请求发多条事件，只有最后一条带 done；提前摘掉回调会让后续仓库的错误
  # 无处可去。
  if get(ev, 'done', v:false) && event_id != 0 && has_key(s_bcbs, event_id)
    remove(s_bcbs, event_id)
  endif
  if !s_open
    return
  endif
  var statuses = get(ev, 'statuses', {})
  if type(statuses) != v:t_dict
    return
  endif
  if s_git_awaiting_first
    s_git_awaiting_first = false
    s_git_status = {}
    s_git_repo_roots = []
  endif
  s_git_last_error = ''
  s_git_last_ok = localtime()
  # 不同仓库的状态图路径不重叠，所以合并而不是覆盖：一个根下的第二个仓库过去
  # 会把第一个仓库的标记整个顶掉。
  call extend(s_git_status, statuses)
  BumpRenderEpoch()
  var repo_root = get(ev, 'repo_root', '')
  if repo_root !=# '' && index(s_git_repo_roots, repo_root) < 0
    s_git_repo_roots->add(repo_root)
  endif
  s_git_repo_root = repo_root
  if get(ev, 'truncated', v:false)
    Log('git status truncated for ' .. repo_root, 'WarningMsg')
  endif
  Emit('GitStatusUpdated', {repo_root: repo_root, count: len(s_git_status)})
  ScheduleRender()
enddef

var s_git_symbols_cache: dict<string> = {}
var s_git_symbols_sig: string = ''

def GitSymbols(): dict<string>
  var nerd = NFEnabled()
  var sig = (nerd ? 'nf' : 'ascii') .. string(get(g:, 'simpletree_git_status_symbols', {}))
  if sig ==# s_git_symbols_sig && !empty(s_git_symbols_cache)
    return s_git_symbols_cache
  endif
  var defaults = nerd
    ? {M: '', S: '', U: '', C: '', D: ''}
    : {M: 'M', S: 'S', U: '?', C: '!', D: 'D'}
  var override = get(g:, 'simpletree_git_status_symbols', {})
  if type(override) == v:t_dict
    defaults->extend(override)
  endif
  s_git_symbols_cache = defaults
  s_git_symbols_sig = sig
  return defaults
enddef

def BookmarksFile(): string
  var configured = get(g:, 'simpletree_bookmarks_file', '')
  if type(configured) == v:t_string && configured !=# ''
    return fnamemodify(expand(configured), ':p')
  endif
  # 跟随 XDG,回落到 ~/.cache。
  var base = exists('$XDG_STATE_HOME') && $XDG_STATE_HOME !=# ''
    ? $XDG_STATE_HOME : expand('~/.local/state')
  return base .. '/simpletree/bookmarks.json'
enddef

def LoadBookmarks()
  if s_bookmarks_loaded
    return
  endif
  s_bookmarks_loaded = true
  var file = BookmarksFile()
  if !filereadable(file)
    return
  endif
  var decoded: any
  try
    decoded = json_decode(join(readfile(file), "\n"))
  catch
    Log('bookmarks file is not valid JSON: ' .. file)
    return
  endtry
  if type(decoded) != v:t_list
    return
  endif
  for entry in decoded
    if type(entry) == v:t_string && entry !=# ''
      s_bookmarks[entry] = true
    endif
  endfor
enddef

def SaveBookmarks()
  var file = BookmarksFile()
  var dir = fnamemodify(file, ':h')
  if !isdirectory(dir)
    try
      mkdir(dir, 'p')
    catch
      Log('cannot create bookmarks directory: ' .. dir)
      return
    endtry
  endif
  try
    writefile([json_encode(sort(keys(s_bookmarks)))], file)
  catch
    Log('cannot write bookmarks: ' .. v:exception)
  endtry
enddef

# ─────────────────── 会话状态持久化 ───────────────────
#
# 宽度写在 .../simpletree/width，书签写在 .../simpletree/bookmarks.json；
# 展开集合走同一条 XDG 解析规则，只是换一个文件名。

def StateFile(): string
  var configured = get(g:, 'simpletree_state_file', '')
  if type(configured) == v:t_string && configured !=# ''
    return fnamemodify(expand(configured), ':p')
  endif
  var base = exists('$XDG_STATE_HOME') && $XDG_STATE_HOME !=# ''
    ? $XDG_STATE_HOME : expand('~/.local/state')
  return base .. '/simpletree/state.json'
enddef

def StatePersistEnabled(): bool
  return !!get(g:, 'simpletree_persist_state', 1)
enddef

# plugin/ 里已经钳过一次，但这两个上限也可以在运行时被改成任意东西，
# 而它们唯一的作用就是给文件封顶——读的时候必须自己再确认一遍。
def StateLimit(name: string, fallback: number, maximum: number): number
  var value = get(g:, name, fallback)
  if type(value) != v:t_number || value < 0
    return fallback
  endif
  return min([value, maximum])
enddef

# 磁盘上那份状态，解析成内存里的形状。手写坏了的文件不该让树开不起来：
# 形状对得上的部分收下，其余丢掉。
def ReadSessionStateFile(): dict<any>
  var empty_state: dict<any> = {roots: {}, last_root: ''}
  var file = StateFile()
  if !filereadable(file)
    return empty_state
  endif
  var decoded: any
  try
    decoded = json_decode(join(readfile(file), "\n"))
  catch
    Log('session state file is not valid JSON: ' .. file)
    return empty_state
  endtry
  if type(decoded) != v:t_dict
    return empty_state
  endif
  var roots: dict<any> = {}
  var raw_roots = get(decoded, 'roots', {})
  if type(raw_roots) == v:t_dict
    for [root, record] in items(raw_roots)
      if type(record) != v:t_dict
        continue
      endif
      var expanded: list<string> = []
      var raw_expanded = get(record, 'expanded', [])
      if type(raw_expanded) == v:t_list
        for p in raw_expanded
          if type(p) == v:t_string && p !=# ''
            add(expanded, p)
          endif
        endfor
      endif
      var saved_at = get(record, 'saved_at', 0)
      roots[root] = {
        expanded: expanded,
        saved_at: type(saved_at) == v:t_number ? saved_at : 0,
      }
    endfor
  endif
  var last_root = get(decoded, 'last_root', '')
  return {
    roots: roots,
    last_root: type(last_root) == v:t_string ? last_root : '',
  }
enddef

def LoadSessionState()
  if s_session_state_loaded
    return
  endif
  s_session_state_loaded = true
  s_session_state = ReadSessionStateFile()
enddef

# 一个 Vim 只知道自己那个根。文件却是所有 Vim 共用的，而它是被整份重写的：
# 会话开始时读进来的快照到落盘时可能已经是几小时前的了，直接写回去就把另一个
# 实例这期间记下的每一个根都抹掉——两个窗口开两个项目是常态，谁后退出谁赢。
# 所以落盘前重新读一遍，只把当前根这一条记录盖上去，别人的原样留着。
def MergeSessionStateFromDisk()
  var roots: dict<any> = get(ReadSessionStateFile(), 'roots', {})
  var mine: dict<any> = get(s_session_state, 'roots', {})
  if has_key(mine, s_root)
    roots[s_root] = mine[s_root]
  elseif has_key(roots, s_root)
    # 当前根这次没有任何可恢复的展开：那条旧记录已经作废，不能靠磁盘复活。
    remove(roots, s_root)
  endif
  s_session_state = {roots: CapSessionRoots(roots), last_root: s_root}
enddef

def SaveSessionState()
  var file = StateFile()
  var dir = fnamemodify(file, ':h')
  if !isdirectory(dir)
    try
      mkdir(dir, 'p')
    catch
      Log('cannot create state directory: ' .. dir)
      return
    endtry
  endif
  # 先写同目录临时文件再 rename：同一时刻读这个文件的另一个实例要么看到旧的
  # 完整内容，要么看到新的，绝不会看到写了一半的 JSON。
  var tmp = printf('%s.%d.tmp', file, getpid())
  try
    writefile([json_encode(s_session_state)], tmp)
    if rename(tmp, file) != 0
      call delete(tmp)
      writefile([json_encode(s_session_state)], file)
    endif
  catch
    call delete(tmp)
    Log('cannot write session state: ' .. v:exception)
  endtry
enddef

# 当前根的展开集合记进内存里的会话状态；什么时候落盘由调用者决定。
def CaptureSessionState()
  if s_root ==# ''
    return
  endif
  LoadSessionState()
  var expanded: list<string> = []
  for [p, st] in items(s_state)
    # 根自己永远是展开的，记它没有意义；只在这个根下面的、今天还存在的目录
    # 才值得写进文件——其余的下次恢复时也只会被丢掉。
    if p ==# s_root || !get(st, 'expanded', false)
      continue
    endif
    if !IsSubPath(s_root, p) || !isdirectory(p)
      continue
    endif
    add(expanded, p)
  endfor
  # 超出上限时留浅的：深处的一个展开对下次开树的观感贡献极小，而它的祖先
  # 都在更浅的层里——先丢祖先会让它自己也显示不出来。
  sort(expanded, (a, b) => {
    var da = count(a, '/')
    var db = count(b, '/')
    return da != db ? da - db : (a <# b ? -1 : (a ==# b ? 0 : 1))
  })
  var max_dirs = StateLimit('simpletree_state_max_dirs', 500, 20000)
  if len(expanded) > max_dirs
    expanded = max_dirs <= 0 ? [] : expanded[0 : max_dirs - 1]
  endif

  var roots: dict<any> = get(s_session_state, 'roots', {})
  if empty(expanded)
    # 全部折叠等于"没有什么可恢复的"：留一条空记录只会白占一个 LRU 名额。
    if has_key(roots, s_root)
      remove(roots, s_root)
    endif
  else
    roots[s_root] = {expanded: sort(expanded), saved_at: localtime()}
  endif

  s_session_state = {roots: CapSessionRoots(roots), last_root: s_root}
enddef

# 根的数量上限。和磁盘合并之后还要再钳一次，所以它必须是个能反复施加的纯函数。
def CapSessionRoots(roots: dict<any>): dict<any>
  var max_roots = StateLimit('simpletree_state_max_roots', 20, 1000)
  # 刚保存的这个根永远不参与淘汰：localtime() 只有秒的精度，同一秒里保存的
  # 两个根按 saved_at 分不出先后，而"此刻正看着的这棵树"是最不该被丢掉的。
  var others = filter(keys(roots), (_, k) => k !=# s_root)
  sort(others, (a, b) => get(roots[b], 'saved_at', 0) - get(roots[a], 'saved_at', 0))
  var keep = max([0, max_roots - (has_key(roots, s_root) ? 1 : 0)])
  if len(others) > keep
    for stale in others[keep : ]
      remove(roots, stale)
    endfor
  endif
  if max_roots <= 0 && has_key(roots, s_root)
    remove(roots, s_root)
  endif
  return roots
enddef

export def PersistSessionState()
  # 没有根就没有会话：这时写盘只会把别的会话刚记下的东西覆盖成空。
  if !StatePersistEnabled() || s_root ==# ''
    return
  endif
  CaptureSessionState()
  MergeSessionStateFromDisk()
  SaveSessionState()
enddef

# 恢复只写 s_state：目录内容照常按需扫描，WatchExpandedDirs() 会自己捡起
# 这些目录，和用户手动展开走的是同一条路径。
def RestoreSessionState(root: string): number
  if !StatePersistEnabled() || root ==# '' || get(s_state_restored, root, false)
    return 0
  endif
  s_state_restored[root] = true
  LoadSessionState()
  var record = get(get(s_session_state, 'roots', {}), root, {})
  if type(record) != v:t_dict
    return 0
  endif
  var expanded: list<any> = get(record, 'expanded', [])
  var restored = 0
  for entry in expanded
    var p: string = type(entry) == v:t_string ? entry : ''
    # 落盘之后目录可能已经不在了，或者已经不在这个根底下。
    if p ==# '' || !IsSubPath(root, p) || !isdirectory(p)
      continue
    endif
    # 本次会话已经动过的路径不覆盖：刚折叠掉的目录不该被文件里的旧状态顶回来。
    if has_key(s_state, p)
      continue
    endif
    s_state[p] = {expanded: true}
    restored += 1
  endfor
  return restored
enddef

# `:SimpleTree` 不带参数时的根。默认关闭：历史行为是用当前文件所在目录，
# 悄悄改掉它会让"打开一个文件再开树"落在一棵完全不相干的树上。
def PersistedLastRoot(): string
  if !StatePersistEnabled() || !get(g:, 'simpletree_restore_last_root', 0)
    return ''
  endif
  LoadSessionState()
  var last = get(s_session_state, 'last_root', '')
  if type(last) != v:t_string || last ==# '' || !IsDir(last)
    return ''
  endif
  return last
enddef

export def StateClear()
  var file = StateFile()
  s_session_state = {}
  s_session_state_loaded = true
  s_state_restored = {}
  if filereadable(file) && delete(file) != 0
    echohl ErrorMsg
    echom '[SimpleTree] cannot delete session state: ' .. file
    echohl None
    return
  endif
  echo '[SimpleTree] session state cleared: ' .. fnamemodify(file, ':~')
enddef

def IsBookmarked(path: string): bool
  return get(s_bookmarks, path, false)
enddef

export def BookmarkList(): list<string>
  LoadBookmarks()
  return sort(keys(s_bookmarks))
enddef

# 书签只对真实存在的路径有意义;删掉的文件在这里顺手清掉,免得列表越积越多。
def PruneBookmarks(): number
  LoadBookmarks()
  var gone: list<string> = []
  for path in keys(s_bookmarks)
    if !filereadable(path) && !isdirectory(path)
      add(gone, path)
    endif
  endfor
  for path in gone
    remove(s_bookmarks, path)
  endfor
  if !empty(gone)
    SaveBookmarks()
    BumpRenderEpoch()
  endif
  return len(gone)
enddef

export def OnBookmarkToggle()
  LoadBookmarks()
  var node = CursorNode()
  var path = get(node, 'path', '')
  if path ==# '' || get(node, 'loading', false) || get(node, 'error', false)
    return
  endif
  var added = false
  if has_key(s_bookmarks, path)
    remove(s_bookmarks, path)
  else
    s_bookmarks[path] = true
    added = true
  endif
  SaveBookmarks()
  # 行尾的书签标记属于行内容,缓存必须整体失效。
  BumpRenderEpoch()
  Render()
  Emit('BookmarkChanged', {path: path, bookmarked: added})
  echo printf('[SimpleTree] %s bookmark: %s',
    added ? 'added' : 'removed', fnamemodify(path, ':~'))
enddef

# Append after the newest list, even when inspecting history with :colder.
def PushResults(title: string, rows: list<dict<any>>): bool
  if setqflist([], ' ', {nr: '$', title: title, items: rows}) != 0
    echo '[SimpleTree] cannot update quickfix'
    return false
  endif
  if exists('#User#SimpleResultsChanged')
    try
      silent doautocmd <nomodeline> User SimpleResultsChanged
    catch
      # The list is already published. A failing listener must not abort the export.
    endtry
  endif
  return true
enddef

export def OnBookmarkJump()
  LoadBookmarks()
  PruneBookmarks()
  var marks = BookmarkList()
  if empty(marks)
    echo '[SimpleTree] no bookmarks'
    return
  endif
  var items: list<dict<any>> = []
  for path in marks
    if isdirectory(path)
      add(items, {filename: path, lnum: 1, text: 'directory'})
    else
      add(items, {filename: path, lnum: 1, text: 'file'})
    endif
  endfor
  if PushResults('SimpleTree bookmarks', items)
    copen
  endif
enddef

# Finder keeps a picker snapshot for :SimpleFinderResume. Recheck both the
# bookmark and its type before acting, even when the path still exists.
def AcceptBookmark(item: dict<any>, openmode: string)
  var path = item.path
  if !IsBookmarked(path) || !(item.directory ? isdirectory(path) : filereadable(path))
    echo '[SimpleTree] bookmark missing or changed. Run :SimpleTreePickBookmark again'
    return
  endif
  if item.directory
    if !WinValid()
      Toggle(s_open && s_root_locked ? s_root : path)
    endif
    if !WinValid()
      return
    endif
    win_gotoid(s_winid)
    if CanonDir(path) !=# s_root
      if s_root_locked
        RevealLocalTarget(path, true)
      else
        SetRoot(path, false, 'bookmark')
      endif
    endif
    return
  endif
  if IsTargetBuftype(&buftype)
    t:simpletree_target_winid = win_getid()
  endif
  OpenFile(path, openmode)
enddef

export def PickBookmark(query: string = '')
  if exists(':SimpleFinderFiles') != 2 && !exists('*simplefinder#Pick')
    echo '[SimpleTree] SimpleTreePickBookmark requires SimpleFinder. Use :SimpleTreeBookmarks for quickfix'
    return
  endif
  var rows: list<dict<any>> = []
  for path in BookmarkList()
    var directory = isdirectory(path)
    if !directory && !filereadable(path)
      continue
    endif
    var label = printf('%s%s  %s', fnamemodify(path, ':t'), directory ? '/' : '',
      fnamemodify(path, ':~:h'))
    var row: dict<any> = {display: strtrans(label), path: path, directory: directory}
    if directory
      row.preview_title = 'Directory'
      row.preview_lines = [strtrans(path)]
    endif
    add(rows, row)
  endfor
  if empty(rows)
    echo '[SimpleTree] no available bookmarks'
    return
  endif
  simplefinder#Pick({title: 'Bookmarks', query: query, items: rows, Accept: AcceptBookmark})
enddef

# 在当前树里循环跳到下一个/上一个书签。
def BookmarkStep(forward: bool)
  LoadBookmarks()
  if empty(s_bookmarks)
    echo '[SimpleTree] no bookmarks'
    return
  endif
  var lines: list<number> = []
  for i in range(len(s_line_index))
    if IsBookmarked(get(s_line_index[i], 'path', ''))
      add(lines, i + 1)
    endif
  endfor
  if empty(lines)
    echo '[SimpleTree] no bookmarks in the visible tree'
    return
  endif
  var cur = CursorLine()
  var target = forward ? lines[0] : lines[-1]
  if forward
    for l in lines
      if l > cur
        target = l
        break
      endif
    endfor
  else
    for l in reverse(copy(lines))
      if l < cur
        target = l
        break
      endif
    endfor
  endif
  if WinValid()
    win_execute(s_winid, 'call cursor(' .. target .. ', 1)')
    UpdateActiveHighlight()
  endif
enddef

export def OnBookmarkNext()
  BookmarkStep(true)
enddef

export def OnBookmarkPrev()
  BookmarkStep(false)
enddef

export def BookmarkClear()
  LoadBookmarks()
  var n = len(s_bookmarks)
  s_bookmarks = {}
  SaveBookmarks()
  BumpRenderEpoch()
  Render()
  echo printf('[SimpleTree] cleared %d bookmark%s', n, n == 1 ? '' : 's')
enddef

# ─────────────────── 标记（批量操作）───────────────────
#
# 书签是持久的"我关心这个路径"；标记是一次性的"下一个操作作用于这些路径"。
# 剪贴板本来就是 {mode, items: [...]}，OnPaste() 也早就在 items 上循环，只是
# 一直只放一个元素——标记只是把那条已有的路径喂满。
#
# 标记会改变行内容（行尾多一个符号），所以每次增删都必须 BumpRenderEpoch()，
# 规则与书签相同；tests/vim_render_cache.vim 会在忘记时失败。
var s_marked: dict<bool> = {}

def MarkSymbol(): string
  var sym = get(g:, 'simpletree_mark_symbol', '✓')
  return type(sym) == v:t_string && sym !=# '' ? sym : '✓'
enddef

def IsMarked(path: string): bool
  return get(s_marked, path, false)
enddef

# 已标记的路径，按路径排序——批量操作的顺序必须与树的显示顺序无关，否则
# 同一批标记在不同展开状态下会得到不同的结果。
def MarkedPaths(): list<string>
  return sort(keys(s_marked))
enddef

# 丢掉指向已消失路径的标记。整表清空会让 H / I（它们走 Refresh()）把辛苦
# 建起来的标记集合一起抹掉，那是比幽灵路径更烦人的行为。
def PruneMarks()
  var dropped = 0
  for path in keys(s_marked)
    if !PathExists(path)
      remove(s_marked, path)
      dropped += 1
    endif
  endfor
  if dropped > 0
    BumpRenderEpoch()
  endif
enddef

def ClearMarks(render: bool = false)
  if empty(s_marked)
    return
  endif
  s_marked = {}
  BumpRenderEpoch()
  if render
    Render()
  endif
enddef

# 批量操作的目标集合：有标记时用标记，否则用光标所在节点。
# 返回空表示没有可操作的目标，调用方负责给出提示。
def ActionTargets(): list<string>
  if !empty(s_marked)
    return MarkedPaths()
  endif
  var node = CursorNode()
  return IsActionableNode(node) ? [node.path] : []
enddef

# 最多列出 max 个名字，其余折叠成 "(and N more)"。破坏性操作的确认框必须
# 让人一眼看清作用范围，但不能长到把屏幕顶掉。
def SummarizePaths(paths: list<string>, maximum: number = 5): string
  var names = paths->copy()->map((_, p) => fnamemodify(RStripSlash(p), ':t'))
  if len(names) <= maximum
    return join(names, ', ')
  endif
  return join(names[0 : maximum - 1], ', ')
    .. printf(' (and %d more)', len(names) - maximum)
enddef

def MarkPath(path: string): bool
  if path ==# '' || PathEq(path, s_root)
    return false
  endif
  s_marked[path] = true
  return true
enddef

export def OnMarkToggle()
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] nothing to mark'
    return
  endif
  if get(node, 'is_root', v:false) || PathEq(node.path, s_root)
    echo '[SimpleTree] the workspace root cannot be marked'
    return
  endif
  if has_key(s_marked, node.path)
    remove(s_marked, node.path)
  else
    s_marked[node.path] = true
  endif
  BumpRenderEpoch()
  Render()
  # 与书签一致：标记后往下走一行，连续标记不用手动移动光标。
  var lnum = CursorLine()
  if lnum > 0 && lnum < len(s_line_index) && WinValid()
    try | call win_execute(s_winid, 'normal! ' .. (lnum + 1) .. 'G') | catch | endtry
  endif
  echo printf('[SimpleTree] %d marked', len(s_marked))
enddef

# 可视模式下对选区内的每一行做标记。整段全部已标记时取消标记，否则补齐——
# 这样重复按同一个键在同一段选区上是可逆的。
export def OnMarkRange()
  if !WinValid()
    return
  endif
  var first = line("'<")
  var last = line("'>")
  if first <= 0 || last <= 0
    return
  endif
  var paths: list<string> = []
  for lnum in range(max([1, first]), min([last, len(s_line_index)]))
    var node = s_line_index[lnum - 1]
    if !IsActionableNode(node) || PathEq(get(node, 'path', ''), s_root)
      continue
    endif
    paths->add(node.path)
  endfor
  if empty(paths)
    echo '[SimpleTree] nothing to mark'
    return
  endif
  var all_marked = paths->copy()->filter((_, p) => !IsMarked(p))->empty()
  for p in paths
    if all_marked
      if has_key(s_marked, p)
        remove(s_marked, p)
      endif
    else
      MarkPath(p)
    endif
  endfor
  BumpRenderEpoch()
  Render()
  echo printf('[SimpleTree] %d marked', len(s_marked))
enddef

# 标记光标节点的全部可见同级节点（同一父目录、同一缩进层）。
export def OnMarkSiblings()
  if !WinValid()
    return
  endif
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] nothing to mark'
    return
  endif
  var parent = fnamemodify(RStripSlash(node.path), ':h')
  var depth = get(node, 'depth', -1)
  var added = 0
  for entry in s_line_index
    if !IsActionableNode(entry) || get(entry, 'depth', -2) != depth
      continue
    endif
    if fnamemodify(RStripSlash(entry.path), ':h') !=# parent
      continue
    endif
    if !IsMarked(entry.path) && MarkPath(entry.path)
      added += 1
    endif
  endfor
  if added == 0
    echo '[SimpleTree] no new siblings to mark'
    return
  endif
  BumpRenderEpoch()
  Render()
  echo printf('[SimpleTree] %d marked', len(s_marked))
enddef

export def OnMarkClear()
  if empty(s_marked)
    echo '[SimpleTree] no marks'
    return
  endif
  var n = len(s_marked)
  ClearMarks(true)
  echo printf('[SimpleTree] cleared %d mark%s', n, n == 1 ? '' : 's')
enddef

def GitCodeFor(path: string): string
  if empty(s_git_status)
    return ''
  endif
  return get(s_git_status, path, '')
enddef

# ---------------- 树内过滤 ----------------
# 文件名过滤有两种数据来源。quickfix 和位置列表则直接提供一组路径快照。
#
# 'loaded'：只看 s_cache，也就是用户手动展开过的部分。刚打开一棵树时那部分是
# 空的，于是 F + router 什么也找不到——看起来像功能坏了，而不像一条有文档的
# 限制。这是历史行为，保留为回退。
#
# 'daemon'：把同一条递归 search 请求（quickfix 搜索用的那条）的结果当成过滤
# 集合。匹配到的路径显示，通往它们的目录也显示并在渲染期强制展开——强制展开
# 不写进 s_state，清掉过滤之后用户自己的展开状态原样回来。
def FilterMode(): string
  var mode = get(g:, 'simpletree_filter_mode', 'auto')
  if type(mode) != v:t_string || index(['auto', 'loaded', 'daemon'], mode) < 0
    mode = 'auto'
  endif
  return mode ==# 'auto' ? (HasCap('search') ? 'daemon' : 'loaded') : mode
enddef

def FilterMaxResults(): number
  var maximum = get(g:, 'simpletree_filter_max_results', 500)
  if type(maximum) != v:t_number || maximum < 1
    return 500
  endif
  return maximum > 5000 ? 5000 : maximum
enddef

export def FilterSource(): string
  return s_filter_source
enddef

export def GitFilterPending(): bool
  return !empty(s_git_filter)
enddef

def FilterActive(): bool
  return s_filter_source !=# ''
enddef

def NameMatchesFilter(name: string): bool
  return stridx(tolower(name), tolower(s_filter_query)) >= 0
enddef

# 只检查已加载缓存中的后代；未加载的目录在过滤态默认隐藏。
def DirHasFilterMatch(path: string): bool
  if has_key(s_filter_memo, path)
    return s_filter_memo[path]
  endif
  var found = false
  if has_key(s_cache, path)
    for e in s_cache[path]
      if NameMatchesFilter(e.name)
        found = true
        break
      endif
      if e.is_dir && DirHasFilterMatch(e.path)
        found = true
        break
      endif
    endfor
  endif
  s_filter_memo[path] = found
  return found
enddef

def FilterAllowsEntry(e: dict<any>): bool
  if !FilterActive()
    return true
  endif
  if s_filter_source !=# 'loaded'
    # Daemon searches, result lists and Git snapshots provide explicit paths.
    return has_key(s_filter_hits, e.path)
      || (e.is_dir && has_key(s_filter_ancestors, e.path))
  endif
  if NameMatchesFilter(e.name)
    return true
  endif
  return e.is_dir && DirHasFilterMatch(e.path)
enddef

# 通往匹配项的目录必须在渲染时展开，否则深层匹配没有一条能走到它的路。刻意
# 不落到 s_state：清掉过滤之后，用户自己的展开状态必须原样回来。
def FilterForcesExpand(path: string): bool
  return has_key(s_filter_ancestors, path)
enddef

def NodeExpanded(path: string): bool
  return GetNodeState(path).expanded || FilterForcesExpand(path)
enddef

# 记下从匹配项到根之间的每一级目录。往上走时碰到已经记过的那一级就可以停：
# 它上面的祖先必然也已经记过，深树下这把 O(命中数 × 深度) 摊成接近线性。
def RecordFilterAncestors(path: string)
  # Files in the same directory can reuse the validated ancestor chain
  # without resolving paths or consulting the filesystem again.
  if has_key(s_filter_ancestors, fnamemodify(path, ':h'))
    return
  endif
  var parent = ParentDir(path)
  while parent !=# '' && !has_key(s_filter_ancestors, parent)
      && !PathEq(parent, s_root) && IsSubPath(s_root, parent)
    s_filter_ancestors[parent] = true
    var next = ParentDir(parent)
    if PathEq(next, parent)
      return
    endif
    parent = next
  endwhile
enddef

def CancelFilterSearch()
  if s_filter_search_id != 0
    try | BCancel(s_filter_search_id) | catch | endtry
    s_filter_search_id = 0
  endif
  s_filter_pending = false
enddef

def ClearFilterHits()
  s_filter_focus = {}
  CancelGitFilter()
  CancelFilterSearch()
  s_filter_hits = {}
  s_filter_ancestors = {}
  s_filter_truncated = false
enddef

def ResetFilter()
  ClearFilterHits()
  s_filter_query = ''
  s_filter_source = ''
  s_filter_memo = {}
enddef

def StartFilterSearch(query: string)
  ClearFilterHits()
  if query ==# '' || s_root ==# '' || !BEnsureBackend() || !HasCap('search')
    return
  endif
  var id = BNextId()
  s_filter_search_id = id
  s_filter_pending = true
  var maximum = FilterMaxResults()
  s_bcbs[id] = {
    OnChunk: (entries) => {
      # 上一次过滤的分块迟到时必须丢掉：它属于一个用户已经不再看的查询。
      if id != s_filter_search_id
        return
      endif
      var added = false
      for e in entries
        if has_key(s_filter_hits, e.path)
          continue
        endif
        s_filter_hits[e.path] = true
        RecordFilterAncestors(e.path)
        added = true
      endfor
      if added
        # 结果是流式到达的，每一批都会改变可见集合；不失效渲染缓存的话，先到
        # 的几条会一直是屏幕上的全部内容。
        BumpRenderEpoch()
        ScheduleRender()
      endif
    },
    OnDone: () => {
      if id != s_filter_search_id
        return
      endif
      s_filter_search_id = 0
      s_filter_pending = false
      s_filter_truncated = len(s_filter_hits) >= maximum
      BumpRenderEpoch()
      ScheduleRender()
    },
    OnError: (msg) => {
      if id != s_filter_search_id
        return
      endif
      s_filter_search_id = 0
      s_filter_pending = false
      echohl WarningMsg
      echom '[SimpleTree] filter search failed: ' .. msg
      echohl None
      ScheduleRender()
    },
  }
  if !BSend({type: 'search', id: id, root: s_root, query: query, mode: 'substring',
      max_results: maximum, show_hidden: !s_hide_dotfiles, git_ignore: s_git_ignore})
    if has_key(s_bcbs, id)
      call remove(s_bcbs, id)
    endif
    s_filter_search_id = 0
    s_filter_pending = false
  endif
enddef

# 所有设置过滤的入口都走这里，包括测试钩子：模式判定、命中集合和渲染失效必须
# 只有一份。
def ApplyFilter(query: string, source: string = '', files: dict<bool> = {})
  s_filter_query = query
  s_filter_memo = {}
  s_filter_source = query ==# '' ? source : FilterMode()
  if s_filter_source ==# 'daemon'
    StartFilterSearch(query)
  else
    ClearFilterHits()
    if !empty(files)
      s_filter_hits = files
      s_filter_ancestors[s_root] = true
      for path in keys(files)
        RecordFilterAncestors(path)
      endfor
      if source ==# 'git' || source ==# 'staged'
        # Newly created files can predate the watcher's next refresh.
        for dir in keys(s_filter_ancestors)
          if has_key(s_cache, dir) || has_key(s_loading, dir)
            ScanDirAsync(dir, true)
          endif
        endfor
      endif
    endif
  endif
  BumpRenderEpoch()
  Emit('FilterChanged', {query: query, source: s_filter_source, count: len(files)})
  Render()
enddef

export def ClearFilter()
  if !WinValid()
    return
  endif
  CancelGitFilter()
  if FilterActive()
    ApplyFilter('')
  endif
enddef

# A preview is local to the tree owning input(). Scan its row index, never
# re-run the daemon search or change a committed filter while typing.
var s_prompt: dict<any> = {}

def PromptActive(): bool
  return !empty(s_prompt) && s_prompt.win == win_getid() && s_bufnr == bufnr()
      && s_prompt.session == s_session_generation && s_prompt.root ==# s_root
enddef

def RestorePrompt()
  var view = copy(s_prompt.view)
  # A filesystem notification can insert rows while the prompt is open.
  if get(get(s_line_index, view.lnum - 1, {}), 'path', '') !=# s_prompt.path
    var row = PathLine(s_prompt.path)
    if row > 0
      view.topline = max([1, view.topline + row - view.lnum])
      view.lnum = row
    endif
  endif
  winrestview(view)
enddef

def ClearPromptMatch()
  if s_prompt.match > 0
    silent! matchdelete(s_prompt.match, s_prompt.win)
    s_prompt.match = 0
  endif
enddef

def PreviewName(step: number = 0)
  if getcmdtype() !=# '@' || !PromptActive()
    return
  endif
  var needle = tolower(getcmdline())
  var state = s_prompt
  ClearPromptMatch()
  if state.gen != s_line_index_gen || state.needle !=# needle
    # As a query grows, only the previous matches can still qualify.
    var narrow = state.gen == s_line_index_gen && state.needle !=# ''
        && stridx(needle, state.needle) == 0
    var rows: list<number> = []
    if needle !=# ''
      rows = narrow ? state.rows : range(1, len(s_line_index))
      filter(rows, (_, row) => stridx(tolower(get(s_line_index[row - 1], 'name', '')), needle) >= 0)
    endif
    state.gen = s_line_index_gen
    state.needle = needle
    state.rows = rows
    var anchor = PathLine(state.path)
    state.at = 0
    for i in range(len(rows))
      if rows[i] > anchor || (state.filtering && rows[i] == anchor)
        state.at = i
        break
      endif
    endfor
  endif
  var count = len(state.rows)
  if count == 0
    RestorePrompt()
  else
    state.at = (state.at + step + count) % count
    var row = state.rows[state.at]
    cursor(row, 1)
    # A name elided in a narrow sidebar still matches its full index entry.
    var hit = matchstrpos(getline(row), '\c\V' .. escape(needle, '\'))
    if hit[1] >= 0 && hit[2] > hit[1]
      state.match = matchaddpos('IncSearch', [[row, hit[1] + 1, hit[2] - hit[1]]])
    endif
  endif
  redrawstatus
  redraw
enddef

# Keep timers from legacy plugins working while Vim waits for input.
# An unqualified function('Callback') otherwise resolves in this Vim9 script.
function ReadName(prompt, text)
  return inputdialog(a:prompt, a:text, "\<Esc>")
endfunction

def LiveNamePrompt(filtering: bool)
  if !empty(s_prompt)
    return
  endif
  var keys: list<string> = []
  var query = "\<Esc>"
  s_prompt = {win: win_getid(), root: s_root, session: s_session_generation,
    path: ExternalSelectedPath(), view: winsaveview(), filtering: filtering,
    needle: '', gen: -1, rows: [], at: 0, match: 0, keys: keys}
  try
    augroup SimpleTreePrompt
      autocmd!
      autocmd CmdlineChanged @ call PreviewName()
    augroup END
    for [key, step] in [['<C-G>', '1'], ['<C-T>', '-1']]
      if empty(mapcheck(key, 'c'))
        execute 'cnoremap <silent> <buffer> ' .. key .. ' <ScriptCmd>PreviewName(' .. step .. ')<CR>'
        add(keys, key)
      endif
    endfor
    redrawstatus
    query = ReadName(filtering ? '过滤 / ' : '查找 / ', filtering ? s_filter_query : '')
    if !PromptActive()
      return
    endif
  finally
    autocmd! SimpleTreePrompt
    for key in keys
      if bufnr() == s_bufnr && maparg(key, 'c') =~# '^<ScriptCmd>PreviewName('
        execute 'cunmap <buffer> ' .. key
      endif
    endfor
    ClearPromptMatch()
    if PromptActive() && (query ==# "\<Esc>" || query ==# '' || empty(s_prompt.rows))
      RestorePrompt()
    endif
    s_prompt = {}
    redrawstatus
  endtry
  if query ==# "\<Esc>"
    return
  elseif filtering
    var target = ExternalSelectedPath()
    ApplyFilter(query)
    if s_filter_pending && !empty(target)
      # The first render after starting a daemon search can contain just
      # the root. Resume the previewed file as its result arrives.
      s_filter_focus = {win: win_getid(), target: target, origin: ExternalSelectedPath()}
    endif
  elseif query !=# ''
    s_find_query = query
    if stridx(tolower(get(CursorNode(), 'name', '')), tolower(query)) < 0
      echo '[SimpleTree] 无匹配'
    endif
  endif
enddef

def UseLivePrompt(): bool
  return TerminalUI() && !has('gui_running') && win_getid() == TreeWin()
    && ConfFlag('simpletree_live_find', true)
enddef

export def OnFilter()
  if UseLivePrompt()
    LiveNamePrompt(true)
    return
  endif
  var q = ''
  try
    q = input('Filter (empty to clear): ', s_filter_query)
  catch
    return
  endtry
  ApplyFilter(q)
  if q ==# ''
    echo '[SimpleTree] filter cleared'
  endif
enddef

# ---------------- 跳转式查找 ----------------
export def OnFind()
  if UseLivePrompt()
    LiveNamePrompt(false)
    return
  endif
  var q = ''
  try
    q = input('Find: ', s_find_query)
  catch
    return
  endtry
  if q ==# ''
    return
  endif
  s_find_query = q
  FindJump(1)
enddef

export def OnFindNext()
  if s_find_query ==# ''
    echo '[SimpleTree] no previous find; press / first'
    return
  endif
  FindJump(1)
enddef

export def OnFindPrev()
  if s_find_query ==# ''
    echo '[SimpleTree] no previous find; press / first'
    return
  endif
  FindJump(-1)
enddef

def FindJump(direction: number)
  if !WinValid() || len(s_line_index) == 0
    return
  endif
  var total = len(s_line_index)
  var pos = getcurpos(s_winid)
  var start = len(pos) > 1 ? pos[1] : 1
  var needle = tolower(s_find_query)
  var i = 1
  while i <= total
    var lnum = ((start - 1 + direction * i) % total + total) % total + 1
    var name = get(s_line_index[lnum - 1], 'name', '')
    if name !=# '' && stridx(tolower(name), needle) >= 0
      try | call win_execute(s_winid, 'normal! ' .. lnum .. 'G') | catch | endtry
      return
    endif
    i += 1
  endwhile
  echo '[SimpleTree] no match: ' .. s_find_query
enddef

# =============================================================
# 前端 <-> 后端
# =============================================================
def CancelPending(path: string)
  if has_key(s_pending, path)
    try
      var pid = s_pending[path]
      BCancel(pid)
    catch
    endtry
    call remove(s_pending, path)
  endif
  if has_key(s_loading_has_metadata, path)
    call remove(s_loading_has_metadata, path)
  endif
enddef

def ScheduleRender()
  if !s_open
    return
  endif
  if !exists('*timer_start')
    Render()
    return
  endif
  if s_render_timer != 0
    return
  endif
  try
    var session_generation = s_session_generation
    s_render_timer = timer_start(20, (id) => {
      if s_render_timer == id
        s_render_timer = 0
      endif
      if !s_open || session_generation != s_session_generation
        return
      endif
      Render()
    })
  catch
    Render()
  endtry
enddef

# force = true：跳过缓存/错误守卫强制重扫。旧缓存保留到本次扫描完成后原子
# 替换，避免中间 Render 出现子项消失、树身抖动、光标被顶走的闪烁。
def ScanDirAsync(path: string, force: bool = false)
  if !s_open
    return
  endif
  if force
    if has_key(s_loading, path)
      call remove(s_loading, path)
    endif
    if has_key(s_scan_errors, path)
      call remove(s_scan_errors, path)
    endif
  elseif has_key(s_cache, path) || has_key(s_scan_errors, path) || get(s_loading, path, v:false)
    return
  endif

  CancelPending(path)

  s_loading[path] = true
  var keep_stale = has_key(s_cache, path)
  var acc: list<dict<any>> = []
  var p = path
  var req_id: number = 0
  var session_generation = s_session_generation
  var request_has_metadata = RequiresMetadata()
  s_loading_has_metadata[path] = request_has_metadata

  req_id = BList(
    p,
    !s_hide_dotfiles,
    s_git_ignore,
    PageSize(),
    request_has_metadata,
    (entries) => {
      if !s_open || session_generation != s_session_generation
        return
      endif
      acc += entries
      if has_key(s_scan_errors, p)
        call remove(s_scan_errors, p)
      endif
      # 刷新已有目录时不发布中间结果，保留旧内容直到 OnDone 一次性替换
      # Only the daemon's native name/ascending order can stream directly.
      # Publishing every chunk in another mode would re-sort the entire growing
      # directory after each batch (near O(chunks * n log n)); publish those
      # modes atomically from OnDone instead.
      if !keep_stale && SortMode() ==# 'name' && !get(g:, 'simpletree_sort_reverse', 0)
        s_cache[p] = acc
        s_cache_has_metadata[p] = request_has_metadata
        ScheduleRender()
      endif
    },
    () => {
      if !s_open || session_generation != s_session_generation
        return
      endif
      if has_key(s_loading, p)
        call remove(s_loading, p)
      endif
      if has_key(s_loading_has_metadata, p)
        call remove(s_loading_has_metadata, p)
      endif
      s_cache[p] = acc
      s_cache_has_metadata[p] = request_has_metadata
      if has_key(s_pending, p) && s_pending[p] == req_id
        call remove(s_pending, p)
      endif
      # 更新目录修改时间缓存
      if isdirectory(p)
        s_dir_mtimes[p] = GetDirMtime(p)
      endif
      # 列表成功后订阅该目录的文件系统事件（能力可用时）。
      WatchDir(p)
      s_filter_memo = {}
      BumpRenderEpoch()
      # A reveal may attach its current token to a scan that was already in
      # flight. Only that registered token may complete it; unrelated/stale
      # scans still populate cache but cannot move selection.
      var reveal_generation = get(s_reveal_waiting, p, 0)
      if has_key(s_reveal_waiting, p)
        remove(s_reveal_waiting, p)
      endif
      if reveal_generation > 0 && reveal_generation == s_reveal_generation
          && s_reveal_target !=# ''
        # Render synchronously for this explicit user action so a slow
        # pre-existing scan cannot outlive the bounded fallback timer and lose
        # the reveal. This branch replaces (rather than duplicates) the normal
        # scheduled render, keeping render statistics honest.
        Render()
        if FocusIfPresent(s_reveal_target)
          s_reveal_target = ''
          s_reveal_waiting = {}
          if s_reveal_timer != 0
            try | call timer_stop(s_reveal_timer) | catch | endtry
            s_reveal_timer = 0
          endif
        endif
      else
        ScheduleRender()
      endif
    },
    (msg) => {
      if !s_open || session_generation != s_session_generation
        return
      endif
      if has_key(s_loading, p)
        call remove(s_loading, p)
      endif
      if has_key(s_loading_has_metadata, p)
        call remove(s_loading_has_metadata, p)
      endif
      if has_key(s_pending, p) && s_pending[p] == req_id
        call remove(s_pending, p)
      endif
      if has_key(s_reveal_waiting, p)
        remove(s_reveal_waiting, p)
      endif
      if has_key(s_cache, p)
        call remove(s_cache, p)
      endif
      if has_key(s_cache_has_metadata, p)
        call remove(s_cache_has_metadata, p)
      endif
      s_scan_errors[p] = type(msg) == v:t_string && msg !=# '' ? msg : 'unknown scan error'
      if isdirectory(p)
        s_dir_mtimes[p] = GetDirMtime(p)
      endif
      if type(msg) == v:t_string && msg !=# ''
        echohl WarningMsg
        echom '[SimpleTree] backend error: ' .. msg
        echohl None
      endif
      ScheduleRender()
    }
  )

  if req_id > 0
    s_pending[path] = req_id
  else
    if has_key(s_loading, path)
      call remove(s_loading, path)
    endif
    if has_key(s_loading_has_metadata, path)
      call remove(s_loading_has_metadata, path)
    endif
    if has_key(s_reveal_waiting, path)
      remove(s_reveal_waiting, path)
    endif
  endif
enddef

# =============================================================
# 语法高亮（SimpleTree / SimpleTree Help）
# =============================================================
var s_syntax_sig: string = ''
def ComputeSyntaxSig(): string
  # 如果 icon 版本未变，直接返回缓存签名
  if s_cached_syntax_sig_ver == s_icon_version && s_cached_syntax_sig !=# ''
    return s_cached_syntax_sig
  endif
  # 将影响语法的关键配置进行签名
  SetupFileIconMap()
  var parts: list<string> = []
  parts->add('NF=' .. (NFEnabled() ? '1' : '0'))
  parts->add('show_icons=' .. (get(g:, 'simpletree_show_file_icons', 1) ? '1' : '0'))
  for [k, v] in items(s_icons)
    parts->add(k .. '=' .. v)
  endfor
  for [k, v] in items(s_file_icon_map)
    parts->add('file:' .. k .. '=' .. v)
  endfor
  s_cached_syntax_sig = join(parts, '|')
  s_cached_syntax_sig_ver = s_icon_version
  return s_cached_syntax_sig
enddef

def EnsureSyntaxTree(): void
  if !WinValid()
    return
  endif
  var sig = ComputeSyntaxSig() .. (PlainTerminal() ? '|plain-terminal' : '')
  if s_syntax_sig !=# sig
    s_syntax_sig = sig
    SetupSyntaxTree()
  endif
enddef

def SetupSyntaxTree(): void
  if !WinValid()
    return
  endif
  try
    var cmds: list<string> = []

    # 文件树缓冲区只包含本插件语法，整体清理可避免不存在的组触发 E28。
    cmds->add('syntax clear')

    # 基础匹配
    cmds->add('syntax match SimpleTreeHidden "^\s*.\{-}\s\zs\.\S\+"')
    cmds->add('syntax match SimpleTreeLoading "Loading\.\.\."')
    var modified_pat = escape(get(g:, 'simpletree_modified_symbol', '●'), '\')
    cmds->add('syntax match SimpleTreeModified "\V' .. modified_pat .. '\m$"')
    # 标记符号总是装饰串的最后一段，所以锚在行尾即可。
    cmds->add('syntax match SimpleTreeMark "\V' .. escape(MarkSymbol(), '\') .. '\m$"')

    # 目录：图标 -> 名称 -> 斜杠（nextgroup + contained）
    var dir1 = s_icons.dir
    var dir2 = s_icons.dir_open
    var dir_pat = '\%(' .. '\V' .. escape(dir1, '\') .. '\m' .. '\|' .. '\V' .. escape(dir2, '\') .. '\m' .. '\)'
    cmds->add('syntax match SimpleTreeIconDir "^\s*\zs' .. dir_pat .. '\ze\s" nextgroup=SimpleTreeDirName,SimpleTreeDirSlash skipwhite')
    cmds->add('syntax match SimpleTreeDirName "[^/]\+" contained nextgroup=SimpleTreeDirSlash')
    cmds->add('syntax match SimpleTreeDirSlash "/$" contained')

    # 文件 icon 分色（仅当启用 Nerd Font 且显示文件图标）
    if NFEnabled() && !!get(g:, 'simpletree_show_file_icons', 1)
      SetupFileIconMap()
      # 用 dict 做 O(1) 分类查找，替代 index() 的 O(n) 扫描
      var cat_map: dict<string> = {}
      for ext in ['vim', 'lua', 'py', 'rb', 'go', 'rs', 'js', 'ts', 'jsx', 'tsx', 'c', 'h', 'cpp', 'hpp', 'java', 'kt']
        cat_map[ext] = 'SimpleTreeIconLang'
      endfor
      for ext in ['sh', 'bash', 'zsh']
        cat_map[ext] = 'SimpleTreeIconScript'
      endfor
      for ext in ['html', 'css', 'scss']
        cat_map[ext] = 'SimpleTreeIconWeb'
      endfor
      for ext in ['json', 'toml', 'yml', 'yaml', 'ini', 'lock']
        cat_map[ext] = 'SimpleTreeIconData'
      endfor
      for ext in ['md', 'txt', 'pdf']
        cat_map[ext] = 'SimpleTreeIconDoc'
      endfor
      for ext in ['png', 'jpg', 'jpeg', 'gif', 'svg', 'webp']
        cat_map[ext] = 'SimpleTreeIconImage'
      endfor
      for ext in ['zip', 'tar', 'gz', '7z']
        cat_map[ext] = 'SimpleTreeIconArchive'
      endfor

      for [ext, ico] in items(s_file_icon_map)
        var grp = get(cat_map, ext, 'SimpleTreeIconFileDefault')
        var pat = '^\s*\zs\V' .. escape(ico, '\') .. '\m\ze\s'
        cmds->add('syntax match ' .. grp .. ' "' .. pat .. '"')
      endfor
    elseif PlainTerminal()
      # The plain file icon is blank. Matching the first word as an
      # icon would instead steal the directory arrow and its nextgroup.
      cmds->add('syntax match SimpleTreeGuide "^ *│" nextgroup=SimpleTreeIconDir,SimpleTreeHidden skipwhite')
      cmds->add('syntax match SimpleTreeIconDir "' .. dir_pat .. '\ze\s" contained nextgroup=SimpleTreeDirName,SimpleTreeDirSlash skipwhite')
      cmds->add('syntax match SimpleTreeHidden "\.\S\+" contained')
      cmds->add('highlight default link SimpleTreeGuide NonText')
    else
      cmds->add('syntax match SimpleTreeIconFileDefault "^\s*\zs\S\+\ze\s"')
    endif

    # 隐藏文件/目录的图标置灰（优先生效，放在分色匹配之后）
    cmds->add('syntax match SimpleTreeIconHidden "^\s*\zs\S\+\ze\s\."')
    cmds->add('highlight default SimpleTreeIconHidden ctermfg=245 guifg=#6a6a6a')

    # 自定义目录颜色组
    var dir_cterm = get(g:, 'simpletree_dir_ctermfg', 75)
    var dir_gui   = get(g:, 'simpletree_dir_guifg', '#61afef')
    cmds->add('highlight default SimpleTreeDirColor ctermfg=' .. dir_cterm .. ' guifg=' .. dir_gui)
    cmds->add('highlight default link SimpleTreeDirName SimpleTreeDirColor')
    cmds->add('highlight default link SimpleTreeIconDir SimpleTreeDirColor')
    cmds->add('highlight default link SimpleTreeDirSlash SimpleTreeDirColor')

    # 其他高亮链接
    cmds->add('highlight default link SimpleTreeHidden Comment')
    cmds->add('highlight default link SimpleTreeLoading WarningMsg')
    cmds->add('highlight default link SimpleTreeModified WarningMsg')
    cmds->add('highlight default link SimpleTreeMark Statement')
    cmds->add('highlight default link SimpleTreeColumn Comment')
    cmds->add('highlight default link SimpleTreeActiveFile CursorLine')
    cmds->add('highlight default link SimpleTreeIconLang Type')
    cmds->add('highlight default link SimpleTreeIconScript Statement')
    cmds->add('highlight default link SimpleTreeIconWeb PreProc')
    cmds->add('highlight default link SimpleTreeIconData Constant')
    cmds->add('highlight default link SimpleTreeIconDoc Identifier')
    cmds->add('highlight default link SimpleTreeIconImage Special')
    cmds->add('highlight default link SimpleTreeIconArchive WarningMsg')
    cmds->add('highlight default link SimpleTreeIconFileDefault Special')
    cmds->add('highlight default link SimpleTreeGitModified WarningMsg')
    cmds->add('highlight default link SimpleTreeGitStaged DiffAdd')
    cmds->add('highlight default link SimpleTreeGitUntracked Comment')
    cmds->add('highlight default link SimpleTreeGitConflict ErrorMsg')
    cmds->add('highlight default link SimpleTreeGitDeleted DiffDelete')

    # :syntax clear 会吞掉命令分隔符后的内容，逐条执行才能可靠建立高亮组。
    for cmd in cmds
      call win_execute(s_winid, cmd)
    endfor
  catch
  endtry
enddef

def SetupSyntaxHelp(): void
  if s_help_winid == 0 || win_id2win(s_help_winid) <= 0
    return
  endif
  # 仅对分屏帮助缓冲区设置（浮窗不做细粒度语法，以免依赖 popup_getbuf）
  try
    call win_execute(s_help_winid, 'silent! syntax clear SimpleTreeHelpTitle SimpleTreeHelpSep SimpleTreeHelpKey')
    call win_execute(s_help_winid, 'syntax match SimpleTreeHelpTitle ''^SimpleTree.*$''')
    call win_execute(s_help_winid, 'syntax match SimpleTreeHelpSep ''^-\{2,}$''')
    # 匹配行首的快捷键（以至少两个空格与说明分隔）
    call win_execute(s_help_winid, 'syntax match SimpleTreeHelpKey ''^\zs\S\+\ze\s\{2,}''')

    call win_execute(s_help_winid, 'highlight default link SimpleTreeHelpTitle Title')
    call win_execute(s_help_winid, 'highlight default link SimpleTreeHelpSep Comment')
    call win_execute(s_help_winid, 'highlight default link SimpleTreeHelpKey Identifier')
  catch
  endtry
enddef

# =============================================================
# 渲染
# =============================================================
# action 名 -> autoload 函数名。g:simpletree_mappings 以 {键: action} 覆盖默认表，
# 值为空字符串表示禁用该键。
const KEY_ACTIONS: dict<string> = {
  open: 'OnEnter',
  expand: 'OnExpand',
  collapse: 'OnCollapse',
  collapse_all: 'OnCollapseAll',
  refresh: 'OnRefresh',
  toggle_hidden: 'OnToggleHidden',
  toggle_git_ignore: 'OnToggleGitIgnore',
  close: 'OnClose',
  root_here: 'OnRootHere',
  root_up: 'OnRootUp',
  root_prompt: 'OnRootPrompt',
  root_cwd: 'OnRootCwd',
  root_current: 'OnRootCurrent',
  toggle_root_lock: 'OnToggleRootLock',
  copy: 'OnCopy',
  cut: 'OnCut',
  paste: 'OnPaste',
  new_file: 'OnNewFile',
  new_folder: 'OnNewFolder',
  rename: 'OnRename',
  delete: 'OnDelete',
  help: 'ShowHelp',
  open_vsplit: 'OnOpenVSplit',
  open_split: 'OnOpenSplit',
  open_tab: 'OnOpenTab',
  preview: 'OnPreview',
  show_path: 'OnShowPath',
  reveal_active: 'OnRevealActive',
  yank_name: 'OnYankPath',
  yank_path: 'OnYankAbsPath',
  system_open: 'OnSystemOpen',
  filter: 'OnFilter',
  filter_quickfix: 'FilterQuickfix',
  filter_git: 'FilterGit',
  filter_staged: 'FilterStaged',
  clear_filter: 'ClearFilter',
  find: 'OnFind',
  find_next: 'OnFindNext',
  find_prev: 'OnFindPrev',
  bookmark_toggle: 'OnBookmarkToggle',
  bookmark_list: 'OnBookmarkJump',
  bookmark_next: 'OnBookmarkNext',
  bookmark_prev: 'OnBookmarkPrev',
  sort_cycle: 'OnSortCycle',
  sort_reverse: 'ToggleSortReverse',
  mark_toggle: 'OnMarkToggle',
  mark_siblings: 'OnMarkSiblings',
  mark_clear: 'OnMarkClear',
}

# action -> 可视模式下的函数名。装在与普通模式同一个键上，所以重绑
# mark_toggle 会把可视映射一起带走，不会留下一个指向旧键的孤儿。
const VISUAL_ACTIONS: dict<string> = {
  mark_toggle: 'OnMarkRange',
}

const DEFAULT_KEYS: dict<string> = {
  '<CR>': 'open',
  'o': 'open',
  '<2-LeftMouse>': 'open',
  'l': 'expand',
  '<Right>': 'expand',
  'h': 'collapse',
  '<Left>': 'collapse',
  '<BS>': 'collapse',
  'R': 'refresh',
  'H': 'toggle_hidden',
  'I': 'toggle_git_ignore',
  'q': 'close',
  'e': 'root_here',
  'U': 'root_up',
  'C': 'root_prompt',
  '.': 'root_cwd',
  'd': 'root_current',
  'L': 'toggle_root_lock',
  'c': 'copy',
  'x': 'cut',
  'p': 'paste',
  'a': 'new_file',
  'n': 'new_file',
  'A': 'new_folder',
  'N': 'new_folder',
  'r': 'rename',
  'D': 'delete',
  'z': 'collapse_all',
  '?': 'help',
  'V': 'open_vsplit',
  'S': 'open_split',
  't': 'open_tab',
  '<C-v>': 'open_vsplit',
  '<C-x>': 'open_split',
  '<C-t>': 'open_tab',
  'P': 'preview',
  'K': 'show_path',
  'f': 'reveal_active',
  'y': 'yank_name',
  'Y': 'yank_path',
  'gx': 'system_open',
  'F': 'filter',
  'gQ': 'filter_quickfix',
  'gG': 'filter_git',
  'gS': 'filter_staged',
  'gF': 'clear_filter',
  '/': 'find',
  ']f': 'find_next',
  '[f': 'find_prev',
  'm': 'bookmark_toggle',
  "'": 'bookmark_list',
  ']b': 'bookmark_next',
  '[b': 'bookmark_prev',
  's': 'sort_cycle',
  'gs': 'sort_reverse',
  '<Space>': 'mark_toggle',
  'gm': 'mark_siblings',
  'gM': 'mark_clear',
}

# g:simpletree_mappings 的值除了 KEY_ACTIONS 里的 action 名，还接受
# 'call:g:Func' / 'call:plugin#Func'：按键映射成 <Cmd>call Func()<CR>，供别的
# 插件（SimpleRemote 的 gu 上传等）往树里挂自己的动作，而且会出现在 ? 帮助里。
# 只校验名字的形状；函数本身允许是稍后才加载的 autoload 函数。
# 名字必须自带作用域：g: 全局函数，或至少一个 # 的 autoload 函数。裸名字
# （'call:Foo'）在这里是够不着的——脚本局部函数不在其中——装上去只会在每次
# 按键时抛 E117，所以按"未知动作"处理，配置时就丢掉并告警。
const CUSTOM_ACTION_PATTERN: string = '^call:\%(g:\h\w*\|\%(g:\)\=\%(\h\w*#\)\+\h\w*\)$'

def CustomActionFunc(action: string): string
  return action =~# CUSTOM_ACTION_PATTERN ? strpart(action, len('call:')) : ''
enddef

# 合并默认表、g:simpletree_collapse_all_key 兼容别名与 g:simpletree_mappings。
export def EffectiveKeymap(): dict<string>
  var mapped = copy(DEFAULT_KEYS)
  var ca_key = get(g:, 'simpletree_collapse_all_key', 'z')
  if type(ca_key) == v:t_string && ca_key !=# '' && ca_key !=# 'z'
    if get(mapped, 'z', '') ==# 'collapse_all'
      call remove(mapped, 'z')
    endif
    mapped[ca_key] = 'collapse_all'
  endif
  var override = get(g:, 'simpletree_mappings', {})
  if type(override) == v:t_dict
    for [key, action] in items(override)
      if type(action) != v:t_string
        continue
      endif
      if action ==# ''
        if has_key(mapped, key)
          call remove(mapped, key)
        endif
      elseif has_key(KEY_ACTIONS, action) || CustomActionFunc(action) !=# ''
        mapped[key] = action
      else
        Log('unknown mapping action: ' .. action, 'WarningMsg')
      endif
    endfor
  endif
  return mapped
enddef

# Keep Vim's native selection and drag. The press can arrive while a
# different split still has focus, before any tree-local mapping applies.
def DisclosureAt(point: dict<number>): list<any>
  if point.line <= 0 || point.line > len(s_line_index) || point.winid != TreeWin()
    return []
  endif
  var node = s_line_index[point.line - 1]
  if point.column <= 0 || point.column != get(node, 'disclosure_col', 0)
    return []
  endif
  return [point.winid, point.screenrow, point.screencol, point.line, point.column, node.path]
enddef

def MouseKey()
  if v:char ==# "\<LeftDrag>"
    s_disclosure_press = []
    return
  endif
  if !get(v:event, 'typed', false) || v:char ==# "\<CursorHold>"
    return
  endif
  if v:char ==# "\<LeftMouse>"
    s_last_disclosure = []
    s_disclosure_press = getcharmod() == 0 ? DisclosureAt(getmousepos()) : []
  elseif !empty(s_disclosure_press) && v:char !=# "\<LeftRelease>"
    s_disclosure_press = []
  endif
enddef

# Called after JVide has delivered a native, unmodified LeftRelease.
export def OnDisclosure()
  var pressed = s_disclosure_press
  s_disclosure_press = []
  if empty(pressed) || !TerminalUI() || mode(1) !=# 'n'
      || !empty(maparg('<LeftMouse>', 'n'))
      || maparg('<2-LeftMouse>', 'n') !=# 'simpletree#DoubleClick()'
    return
  endif
  var point = getmousepos()
  if point.winid == win_getid() && point.line == line('.') && point.column == col('.')
      && pressed ==# DisclosureAt(point)
    s_last_disclosure = pressed
    OnEnter()
  endif
enddef

export def DoubleClick(): string
  var point = getmousepos()
  if point.winid != win_getid() || point.winid != TreeWin() || point.line <= 0
    return "\<2-LeftMouse>"
  endif
  # The first click already toggled this arrow. Ignore padding and rows
  # below the last node, which Vim can clamp to the last buffer line.
  if point.line > len(s_line_index) || point.column <= 0
      || point.column > strlen(getline(point.line))
      || get(screenpos(point.winid, point.line, point.column), 'row', 0) != point.screenrow
      || (!empty(s_last_disclosure) && s_last_disclosure ==# DisclosureAt(point))
    return ''
  endif
  return "\<Cmd>call cursor(" .. point.line .. ", " .. point.column .. ")\<CR>"
    .. "\<Cmd>call simpletree#OnEnter()\<CR>"
enddef

def InstallKeymaps()
  var cmds: list<string> = []
  var overrides = get(g:, 'simpletree_mappings', {})
  for [key, action] in items(EffectiveKeymap())
    if key ==# '<2-LeftMouse>' && action ==# 'open' && TerminalUI()
        && !(type(overrides) == v:t_dict && has_key(overrides, key))
      if !empty(maparg(key, 'n')) && maparg(key, 'n') !=# 'simpletree#DoubleClick()'
        continue
      endif
      cmds->add('nnoremap <nowait> <silent> <buffer> <expr> <2-LeftMouse> simpletree#DoubleClick()')
      if exists('##KeyInputPre')
        augroup SimpleTreeMouse
          autocmd!
          autocmd KeyInputPre n call MouseKey()
        augroup END
      endif
      continue
    endif
    var Custom = CustomActionFunc(action)
    if Custom !=# ''
      cmds->add('nnoremap <nowait> <silent> <buffer> ' .. key .. ' <Cmd>call ' .. Custom .. '()<CR>')
      continue
    endif
    var Fn = get(KEY_ACTIONS, action, '')
    if Fn ==# ''
      continue
    endif
    cmds->add('nnoremap <nowait> <silent> <buffer> ' .. key .. ' <Cmd>call simpletree#' .. Fn .. '()<CR>')
    var VFn = get(VISUAL_ACTIONS, action, '')
    if VFn !=# ''
      # `:<C-u>` 而不是 `<Cmd>`：'< 和 '> 只有在离开可视模式后才更新，
      # <Cmd> 保持可视模式，读到的会是上一次选区。
      cmds->add('xnoremap <nowait> <silent> <buffer> ' .. key
        .. ' :<C-u>call simpletree#' .. VFn .. '()<CR>')
    endif
  endfor
  # A space before an Ex bar becomes part of :map's RHS. The stray key
  # used to move the cursor after tree actions, even in a newly opened file.
  call win_execute(s_winid, join(cmds, "\n"))
enddef

def RegisterGitPropTypes()
  for type_name in ['SimpleTreeGitModified', 'SimpleTreeGitStaged', 'SimpleTreeGitUntracked', 'SimpleTreeGitConflict', 'SimpleTreeGitDeleted', 'SimpleTreeColumn']
    try
      call prop_type_add(type_name, {bufnr: s_bufnr, highlight: type_name, combine: true})
    catch
      # 已注册（重复打开同一 buffer）时忽略。
    endtry
  endfor
enddef

def EnsureWindowAndBuffer()
  if !s_open
    return
  endif
  if WinValid()
    try
      g:SimpleTreeFitWidth(s_winid)
    catch
    endtry
    return
  endif

  noautocmd execute 'topleft vertical vsplit'
  s_winid = win_getid()

  # 已经有树 buffer 时（在别的 tab 里开着）复用它:一个 buffer 多个窗口,
  # 渲染只写一次两个 tab 就都更新了。以前这里无条件 enew + `file SimpleTree`,
  # 第二个 tab 会撞上 E95 "Buffer with this name already exists" 并留下一个
  # 没有 filetype 的空窗口。
  if BufValid()
    noautocmd execute 'silent buffer ' .. s_bufnr
  else
    noautocmd call win_execute(s_winid, 'silent enew')
    s_bufnr = winbufnr(s_winid)
    call win_execute(s_winid, 'file SimpleTree')
  endif
  var rec = TabRecord()
  rec.winid = s_winid

  g:SimpleTreeFitWidth(s_winid)

  var opts = [
    'setlocal buftype=nofile',
    'setlocal bufhidden=wipe',
    'setlocal nobuflisted',
    'setlocal noswapfile',
    'setlocal nowrap',
    'setlocal nonumber',
    'setlocal norelativenumber',
    'setlocal foldcolumn=0',
    'setlocal signcolumn=no',
    'setlocal cursorline',
    'setlocal winfixwidth',
    'setlocal filetype=simpletree'
  ]
  for cmd in opts
    call win_execute(s_winid, cmd)
  endfor
  call SetupSyntaxTree()

  InstallKeymaps()
  RegisterGitPropTypes()

  call win_execute(s_winid, 'augroup SimpleTreeBuf | autocmd! | autocmd BufWipeout <buffer> ++once call simpletree#OnBufWipe() | autocmd WinClosed <buffer> call simpletree#OnAutoClose() | augroup END')

  if TerminalUI()
    augroup SimpleTreeReturn
      autocmd!
      autocmd WinClosed * call RememberEditor(str2nr(expand('<amatch>')))
    augroup END
  endif

  # 状态栏显示当前根路径
  call win_execute(s_winid, 'setlocal statusline=%{simpletree#StatusLine()}')
enddef

# ─────────────────── 子树渲染缓存 ───────────────────
#
# Render() 过去每次展开/折叠都要把整棵可见树重建一遍：对每个可见节点做字符串
# 拼接与字典构造，11k 行时约 60ms,而这发生在每一次按键上。现在按目录缓存已
# 渲染好的切片,只重建真正变化的那部分,其余用 extend() 拼接。
#
# 正确性只依赖一条规则:BuildLines 读到的每一样状态,要么进入下面的
# SubtreeValid() 校验,要么调用 BumpRenderEpoch()。
# tests/vim_render_cache.vim 通过对比 "走缓存" 与 "禁用缓存" 两种渲染结果来
# 钉死这条规则。
#
# path -> {depth, epoch, entries, count, dirs, lines, idx}
# 明细列和缩略文件名依赖窗口宽度。拖动分隔线时只在宽度稳定后重新排版。
var s_render_width: number = 0
var s_layout_timer: number = -1
var s_subtree_cache: dict<dict<any>> = {}
var s_render_epoch: number = 0
var s_render_cfg_sig: string = ''
# 测试用:置 true 后完全绕过缓存,用于产出参照渲染。
var s_render_cache_off: bool = false

# 轻量常驻统计只记录已经发生的渲染工作；读取与重置绝不能触碰 epoch 或缓存，
# 因而 :SimpleTreeStats 本身不会改变下一次渲染的 hit/miss。
var s_render_stats: dict<any> = {
  renders: 0,
  cache_hits: 0,
  cache_misses: 0,
  invalidations: 0,
  invalidated_subtrees: 0,
  total_ms: 0.0,
  last_ms: 0.0,
  max_ms: 0.0,
  visible_lines: 0,
  last_changed_lines: 0,
  total_changed_lines: 0,
  buffer_writes: 0,
}

def ResetRenderStats()
  s_render_stats = {
    renders: 0,
    cache_hits: 0,
    cache_misses: 0,
    invalidations: 0,
    invalidated_subtrees: 0,
    total_ms: 0.0,
    last_ms: 0.0,
    max_ms: 0.0,
    visible_lines: 0,
    last_changed_lines: 0,
    total_changed_lines: 0,
    buffer_writes: 0,
  }
enddef

def RenderStatsSnapshot(): dict<any>
  var snapshot = deepcopy(s_render_stats)
  # Before Vim 9.0.1108 arithmetic on values read directly from dict<any>
  # could fail with E1012. Keep the mixed Number/Float storage, but narrow
  # every operand before doing timing or cache-rate arithmetic.
  var renders: number = get(snapshot, 'renders', 0)
  var total_ms: float = get(snapshot, 'total_ms', 0.0)
  var cache_hits: number = get(snapshot, 'cache_hits', 0)
  var cache_misses: number = get(snapshot, 'cache_misses', 0)
  var lookups: number = cache_hits + cache_misses
  snapshot.avg_ms = renders > 0 ? total_ms / renders : 0.0
  snapshot.cache_hit_percent = lookups > 0 ? cache_hits * 100.0 / lookups : 0.0
  snapshot.cache_entries = len(s_subtree_cache)
  snapshot.epoch = s_render_epoch
  return snapshot
enddef

# 任何不由 SubtreeValid() 覆盖的状态变化都必须走这里:git 状态、未保存标记、
# 过滤条件、根目录切换、整表重置。
def BumpRenderEpoch()
  var invalidations: number = get(s_render_stats, 'invalidations', 0)
  var invalidated_subtrees: number = get(s_render_stats, 'invalidated_subtrees', 0)
  s_render_stats.invalidations = invalidations + 1
  s_render_stats.invalidated_subtrees = invalidated_subtrees + len(s_subtree_cache)
  s_render_epoch += 1
  s_subtree_cache = {}
enddef

# 影响行内容的配置项。每次 Render() 比对一次,变了就整体失效——O(1) 且不会
# 因为用户运行时改配置而渲染出陈旧的图标或后缀。
def RenderConfigSig(): string
  return string([
    !!get(g:, 'simpletree_show_file_icons', 1),
    !!get(g:, 'simpletree_folder_suffix', 1),
    !!get(g:, 'simpletree_show_modified', 1),
    get(g:, 'simpletree_modified_symbol', '●'),
    !!get(g:, 'simpletree_use_nerdfont', 0),
    PlainTerminal(),
    &ambiwidth,
    !!get(g:, 'simpletree_show_bookmarks', 1),
    get(g:, 'simpletree_bookmark_symbol', '★'),
    MarkSymbol(),
    len(s_marked),
    ColumnList(),
    !!get(g:, 'simpletree_fit_names', 0),
    !empty(ColumnList()) || get(g:, 'simpletree_fit_names', 0) ? s_render_width : 0,
    ColumnTimeFormat(),
    ColumnSep(),
    SortMode(),
    !!get(g:, 'simpletree_sort_reverse', 0),
    GitStatusEnabled(),
    GitSymbols(),
    s_icons,
  ])
enddef

def SubtreeValidPath(path: string, depth: number): bool
  # 没有目录缓存时渲染的是 loading/error 占位行,那种情况从不进缓存。
  if !has_key(s_cache, path)
    return false
  endif
  return SubtreeValid(path, depth, s_cache[path])
enddef

def SubtreeValid(path: string, depth: number, entries: list<dict<any>>): bool
  if !has_key(s_subtree_cache, path)
    return false
  endif
  var rec = s_subtree_cache[path]
  if rec.depth != depth || rec.epoch != s_render_epoch
    return false
  endif
  # 目录列表必须是同一个 list 对象且长度未变:流式扫描是往同一个 list 里追加,
  # 只比对象身份会漏掉增量到达的条目。
  if rec.entries isnot entries || rec.count != len(entries)
    return false
  endif
  # 只需要检查目录子节点:文件行的内容完全由 entries 与 epoch 决定。
  for pair in rec.dirs
    # NodeExpanded()，不是 s_state：过滤强制展开的目录也必须参与有效性判断，
    # 否则清掉过滤之后缓存里还留着被强制展开的那棵子树。
    if NodeExpanded(pair[0]) != pair[1]
      return false
    endif
    if pair[1] && !SubtreeValidPath(pair[0], depth + 1)
      return false
    endif
  endfor
  return true
enddef

def BuildLines(path: string, depth: number, lines: list<string>, idx: list<dict<any>>)
  var rec = BuildSubtree(path, depth)
  if !empty(rec.lines)
    lines->extend(rec.lines)
    idx->extend(rec.idx)
  endif
enddef

def BuildSubtree(path: string, depth: number): dict<any>
  var want = NodeExpanded(path)
  if !want
    return {lines: [], idx: []}
  endif

  var hasCache = has_key(s_cache, path)
  var isLoading = get(s_loading, path, v:false)

  if !hasCache
    # 占位行随扫描进度频繁变化,不值得缓存,也只有一行。
    if has_key(s_scan_errors, path)
      var message = strcharpart(substitute(s_scan_errors[path], '[\r\n]', ' ', 'g'), 0, 100)
      return {
        lines: [repeat('  ', depth) .. '! ' .. message],
        idx: [{path: '', is_dir: false, name: '', depth: depth, error: true}],
      }
    endif
    if !isLoading
      ScanDirAsync(path)
    endif
    return {
      lines: [repeat('  ', depth) .. s_icons.loading .. ' Loading...'],
      idx: [{path: '', is_dir: false, name: '', depth: depth, loading: true}],
    }
  endif

  var entries = s_cache[path]
  if !s_render_cache_off && SubtreeValid(path, depth, entries)
    var cache_hits: number = get(s_render_stats, 'cache_hits', 0)
    s_render_stats.cache_hits = cache_hits + 1
    return s_subtree_cache[path]
  endif
  if !s_render_cache_off
    var cache_misses: number = get(s_render_stats, 'cache_misses', 0)
    s_render_stats.cache_misses = cache_misses + 1
  endif

  var lines: list<string> = []
  var idx: list<dict<any>> = []
  var dirs: list<list<any>> = []

  var show_icons = !!get(g:, 'simpletree_show_file_icons', 1)
  var show_suffix = !!get(g:, 'simpletree_folder_suffix', 1)
  var show_modified = !!get(g:, 'simpletree_show_modified', 1)
  var git_symbols = GitSymbols()
  var modified_symbol = get(g:, 'simpletree_modified_symbol', '●')
  var show_bookmarks = !!get(g:, 'simpletree_show_bookmarks', 1)
  var bookmark_symbol = get(g:, 'simpletree_bookmark_symbol', '★')
  var has_marks = !empty(s_marked)
  var mark_symbol = MarkSymbol()
  var columns = ColumnList()
  var column_time_format = ColumnTimeFormat()
  var column_sep = ColumnSep()
  var fit_names = !!get(g:, 'simpletree_fit_names', 0)
  var step = fit_names && s_render_width < 32 ? ' ' : '  '
  var indent = repeat(step, depth)
  if depth > (get(g:, 'simpletree_show_root', 1) ? 1 : 0)
      && PlainTerminal() && strdisplaywidth('│') == 1
    # Show the parent connection without consuming another display cell.
    indent = repeat(step, depth - 1) .. '│' .. strpart(step, 1)
  endif
  if show_bookmarks
    LoadBookmarks()
  endif
  for e in SortedEntries(entries)
    if !FilterAllowsEntry(e)
      continue
    endif
    var expanded = false
    var icon = ''
    if e.is_dir
      expanded = NodeExpanded(e.path)
      icon = expanded ? s_icons.dir_open : s_icons.dir
      dirs->add([e.path, expanded])
    else
      icon = show_icons ? FileIcon(e.name) : s_icons.file
      if fit_names && icon ==# '  '
        # Match the single-cell disclosure arrow in the plain font profile.
        icon = ' '
      endif
    endif
    var suffix = (e.is_dir && show_suffix) ? '/' : ''
    # 未保存标记走事件维护的 path 字典，渲染期零 buffer 查询。
    var modified = !e.is_dir && show_modified && get(s_modified_paths, e.path, v:false)
    var decoration = modified ? (' ' .. modified_symbol) : ''
    var git_code = GitCodeFor(e.path)
    if git_code !=# ''
      decoration ..= ' ' .. get(git_symbols, git_code[0], git_code[0])
    endif
    var bookmarked = show_bookmarks && IsBookmarked(e.path)
    if bookmarked
      decoration ..= ' ' .. bookmark_symbol
    endif
    var marked = has_marks && IsMarked(e.path)
    if marked
      decoration ..= ' ' .. mark_symbol
    endif

    var column_text = empty(columns) ? '' : ColumnText(e, columns, column_time_format, column_sep)
    var prefix = indent .. icon .. ' '
    var label = e.name
    if fit_names
      # Only the painted label is shortened. Find, yank, open and file
      # operations always read the complete name and path from the index.
      var room = s_render_width - strdisplaywidth(suffix .. decoration)
      if !empty(column_text)
        var detail_width = strdisplaywidth(column_text) + 2
        if room - detail_width >= strdisplaywidth(icon) + 8
          room -= detail_width
        else
          # Never reduce a filename to a lone ellipsis to fit size/time.
          column_text = ''
        endif
      endif
      # Deep nodes should still show a name and its extension. Sacrifice
      # indentation before sacrificing the last few cells of the filename.
      var available = room - strdisplaywidth(prefix)
      if available < 7 && depth > 0
        prefix = repeat(' ', max([0, room - strdisplaywidth(icon) - 8])) .. icon .. ' '
        available = room - strdisplaywidth(prefix)
      endif
      if strlen(label) > available
        label = jvide#display#Elide(label, max([1, available]))
      endif
    endif
    var body = prefix .. label .. suffix
    var entry = {path: e.path, is_dir: e.is_dir, name: e.name, depth: depth,
      modified: modified, git: git_code, bookmarked: bookmarked, marked: marked,
      clipped: label !=# e.name}
    if e.is_dir && !empty(icon)
      entry.disclosure_col = strlen(prefix) - strlen(icon)
    endif
    if empty(column_text)
      lines->add(body .. decoration)
    else
      # 明细列插在名字和装饰之间：● / ★ / ✓ 的语法匹配全部锚在行尾，把列放到
      # 它们后面会让那些高亮整体失效。
      var used = strdisplaywidth(body) + strdisplaywidth(column_text)
        + strdisplaywidth(decoration)
      var gap = max([2, s_render_width - used])
      var padding = repeat(' ', gap)
      lines->add(body .. padding .. column_text .. decoration)
      # 列没有可靠的行内锚点（名字里什么字符都可能出现），所以高亮走文本属性：
      # 渲染时的字节偏移是精确的，正则只能是猜。
      entry.column_col = strlen(body) + gap + 1
      entry.column_end = entry.column_col + strlen(column_text)
    endif
    idx->add(entry)

    if expanded
      var sub = BuildSubtree(e.path, depth + 1)
      if !empty(sub.lines)
        lines->extend(sub.lines)
        idx->extend(sub.idx)
      endif
    endif
  endfor

  var rec = {
    depth: depth,
    epoch: s_render_epoch,
    entries: entries,
    count: len(entries),
    dirs: dirs,
    lines: lines,
    idx: idx,
  }
  if !s_render_cache_off
    s_subtree_cache[path] = rec
  endif
  return rec
enddef

def RootLabel(): string
  var label = fnamemodify(RStripSlash(s_root), ':t')
  if label ==# ''
    label = s_root
  endif
  return label
enddef

# matchaddpos() 是窗口局部的,所以每个显示这棵树的窗口都要各自维护一个
# match id;只更新当前 tab 会让别的 tab 停留在旧的高亮行上。
def UpdateActiveHighlight()
  PruneTabs()
  if empty(s_tabs)
    return
  endif
  for rec in values(s_tabs)
    var tabnr = win_id2tabwin(rec.winid)[0]
    var path = ActivePath(tabnr)
    var lnum = empty(path) ? 0 : PathLine(NormPath(path))
    if rec.matchid > 0
      try
        call matchdelete(rec.matchid, rec.winid)
      catch
      endtry
      rec.matchid = -1
    endif
    if lnum > 0
      try
        rec.matchid = matchaddpos('SimpleTreeActiveFile', [[lnum]], 5, -1, {window: rec.winid})
      catch
        rec.matchid = -1
      endtry
    endif
  endfor
enddef

# path -> 行号索引。渲染期不再预先构建，第一次查询时按当前 s_line_index 建好
# 并缓存，直到下一次渲染换掉索引为止。
def EnsurePathLines()
  if s_path_lines_gen == s_line_index_gen
    return
  endif
  var pl: dict<number> = {}
  for i in range(len(s_line_index))
    var p = get(s_line_index[i], 'path', '')
    if p !=# '' && !has_key(pl, p)
      pl[p] = i + 1
    endif
  endfor
  s_path_lines = pl
  s_path_lines_gen = s_line_index_gen
enddef

# path -> 行号 O(1)；未命中时回退到规范化比较，兼容大小写/斜杠差异。
def PathLine(path: string): number
  if path ==# ''
    return 0
  endif
  EnsurePathLines()
  var lnum = get(s_path_lines, path, 0)
  if lnum > 0
    return lnum
  endif
  var np = NormPath(path)
  lnum = get(s_path_lines, np, 0)
  if lnum > 0
    return lnum
  endif
  for i in range(len(s_line_index))
    var ep = get(s_line_index[i], 'path', '')
    if ep !=# '' && (ep ==# np || NormPath(ep) ==# np)
      return i + 1
    endif
  endfor
  return 0
enddef

# git 状态用 text properties 按行染色；随 diff 写入后统一重建，避免错位。
def ApplyGitHighlights(out: list<string>)
  if !BufValid()
    return
  endif
  try
    call prop_clear(1, max([1, len(out)]), {bufnr: s_bufnr})
  catch
    return
  endtry
  # 明细列和 git 标记共用这一次属性重建：prop_clear() 已经把整块清掉了，分两处
  # 加就会互相抹掉对方。
  for i in range(len(s_line_index))
    var column_col = get(s_line_index[i], 'column_col', 0)
    if column_col > 0
      try
        call prop_add(i + 1, column_col, {bufnr: s_bufnr, type: 'SimpleTreeColumn',
          end_col: get(s_line_index[i], 'column_end', column_col)})
      catch
      endtry
    endif
  endfor
  if empty(s_git_status) || !GitStatusEnabled()
    return
  endif
  for i in range(len(s_line_index))
    var code = get(s_line_index[i], 'git', '')
    if code ==# ''
      continue
    endif
    var type_name = GitPropType(code[0])
    if type_name ==# ''
      continue
    endif
    try
      call prop_add(i + 1, 1, {bufnr: s_bufnr, type: type_name, end_col: strlen(get(out, i, '')) + 1})
    catch
    endtry
  endfor
enddef

def GitPropType(code: string): string
  if code ==# 'M'
    return 'SimpleTreeGitModified'
  elseif code ==# 'S'
    return 'SimpleTreeGitStaged'
  elseif code ==# 'U'
    return 'SimpleTreeGitUntracked'
  elseif code ==# 'C'
    return 'SimpleTreeGitConflict'
  elseif code ==# 'D'
    return 'SimpleTreeGitDeleted'
  endif
  return ''
enddef

# Write `out` into the tree buffer touching only the lines that actually
# changed. The previous approach rewrote every line via setbufline(buf, 1, out)
# on each render — including every streamed chunk during a directory scan and
# every expand/collapse — forcing Vim to re-render and re-syntax the whole
# buffer. Diffing means unchanged rows aren't marked modified, so large trees
# and streaming updates stay smooth.
# 上一次写进树 buffer 的内容。buffer 由本插件独占且 nomodifiable，所以可以拿
# 它当 diff 基准，省掉每次渲染都把上万行读回来的开销；行数对不上就退回真读，
# 保证外部把 buffer 换掉时不会写错。
var s_rendered_lines: list<string> = []
var s_rendered_bufnr: number = -1

def BufferLineCount(): number
  var info = getbufinfo(s_bufnr)
  return len(info) > 0 ? get(info[0], 'linecount', -1) : -1
enddef

def UpdateBufferDiff(out: list<string>)
  var cur: list<string>
  if s_rendered_bufnr == s_bufnr && len(s_rendered_lines) == BufferLineCount()
    cur = s_rendered_lines
  else
    cur = getbufline(s_bufnr, 1, '$')
  endif
  var n_new = len(out)
  var n_cur = len(cur)
  var changed_lines = 0
  var successful_writes = 0
  var all_writes_succeeded = true
  var i = 0
  while i < n_new
    if i < n_cur && cur[i] ==# out[i]
      i += 1
      continue
    endif
    # Start of a run of changed (or newly added) lines; extend until the next
    # line that already matches, then write the whole run in one call.
    var j = i
    while j < n_new && !(j < n_cur && cur[j] ==# out[j])
      j += 1
    endwhile
    try
      var write_result: number = setbufline(s_bufnr, i + 1, out[i : j - 1])
      if write_result == 0
        changed_lines += j - i
        successful_writes += 1
      else
        all_writes_succeeded = false
      endif
    catch
      all_writes_succeeded = false
    endtry
    i = j
  endwhile
  if n_cur > n_new
    try
      if deletebufline(s_bufnr, n_new + 1, n_cur) == 0
        changed_lines += n_cur - n_new
        successful_writes += 1
      else
        all_writes_succeeded = false
      endif
    catch
      all_writes_succeeded = false
    endtry
  endif
  # copy(): 调用方后面还会把 out 交给别的函数，缓存必须是当时的快照。
  # A failed API call means the requested output is not a valid future diff
  # baseline. Read the actual buffer once in that rare path instead.
  s_rendered_lines = all_writes_succeeded ? copy(out) : getbufline(s_bufnr, 1, '$')
  s_rendered_bufnr = s_bufnr
  s_render_stats.last_changed_lines = changed_lines
  var total_changed_lines: number = get(s_render_stats, 'total_changed_lines', 0)
  var buffer_writes: number = get(s_render_stats, 'buffer_writes', 0)
  s_render_stats.total_changed_lines = total_changed_lines + changed_lines
  s_render_stats.buffer_writes = buffer_writes + successful_writes
enddef

export def ScheduleLayout()
  if s_render_deferred && s_open && WinValid()
    ScheduleRender()
  endif
  if !s_open || (!get(g:, 'simpletree_fit_names', 0) && empty(ColumnList()))
    return
  endif
  if s_layout_timer != -1
    timer_stop(s_layout_timer)
    s_layout_timer = -1
  endif
  # Tabs share the buffer. Fit it to the visible tree on return, even
  # if the layout of the other tab had a different sidebar width.
  if WinValid() && winwidth(s_winid) != s_render_width
    s_layout_timer = timer_start(65, (_) => {
      s_layout_timer = -1
      if s_open && WinValid() && winwidth(s_winid) != s_render_width
        Render()
      endif
    })
  endif
enddef

def Render()
  if !s_open || s_root ==# ''
    return
  endif
  # A timer or daemon reply may arrive after a tab change. Only an
  # explicit open can create a tree in the new tab. Repaint the shared
  # buffer on return to a tab that actually displays it.
  s_render_deferred = !WinValid()
  if s_render_deferred
    return
  endif
  var render_started = reltime()
  EnsureWindowAndBuffer()

  call EnsureSyntaxTree()

  var tree_winid = TreeWin()
  s_render_width = tree_winid > 0 ? winwidth(tree_winid) : 0
  if s_render_width <= 0
    var configured = get(g:, 'simpletree_width', 45)
    s_render_width = type(configured) == v:t_number && configured > 0 ? configured : 45
  endif

  # 运行时改了图标/后缀之类的配置,整棵缓存作废。O(1),每次渲染只比一次。
  var cfg_sig = RenderConfigSig()
  if cfg_sig !=# s_render_cfg_sig
    s_render_cfg_sig = cfg_sig
    BumpRenderEpoch()
  endif

  var selected = CursorNode()
  var selected_path = get(selected, 'path', '')
  var selected_lnum = CursorLine()
  var lines: list<string> = []
  var idx: list<dict<any>> = []

  var show_root = !!get(g:, 'simpletree_show_root', 1)
  if show_root
    var root_icon = NodeExpanded(s_root) ? s_icons.dir_open : s_icons.dir
    var root_suffix = !!get(g:, 'simpletree_folder_suffix', 1) ? '/' : ''
    var root_name = RootLabel()
    if get(g:, 'simpletree_fit_names', 0)
      root_name = jvide#display#Elide(root_name, s_render_width - strdisplaywidth(root_icon .. ' ' .. root_suffix))
    endif
    lines->add(root_icon .. ' ' .. root_name .. root_suffix)
    idx->add({path: s_root, is_dir: true, name: RootLabel(), depth: 0, is_root: true,
      clipped: root_name !=# RootLabel(), disclosure_col: empty(root_icon) ? 0 : 1})
    BuildLines(s_root, 1, lines, idx)
  else
    var stroot = GetNodeState(s_root)
    stroot.expanded = true
    BuildLines(s_root, 0, lines, idx)
  endif

  if len(lines) == 0 && get(s_loading, s_root, v:false)
    lines = [s_icons.loading .. ' Loading...']
    idx = [{path: '', is_dir: false, name: '', depth: 0, loading: true}]
  endif

  if !BufValid()
    return
  endif

  try
    call setbufvar(s_bufnr, '&modifiable', 1)
  catch
  endtry

  var out = len(lines) == 0 ? [''] : lines
  UpdateBufferDiff(out)

  try
    call setbufvar(s_bufnr, '&modifiable', 0)
  catch
  endtry

  var maxline = max([1, len(out)])
  for winid in TreeWindows()
    try
      call win_execute(winid, 'if line(".") > ' .. maxline .. ' | call cursor(' .. maxline .. ', 1) | endif')
    catch
    endtry
  endfor

  s_line_index = idx
  if s_path_popup > 0 && get(CursorNode(), 'path', '') !=# s_path_shown
    ClosePath()
  endif
  # path -> 行号的字典按需构建：一次渲染通常只查一次(恢复光标)，为此建一个
  # 上万条的字典纯属浪费。PathLine() 真要用时才建。
  s_line_index_gen += 1
  ApplyGitHighlights(out)
  if selected_path !=# ''
    # 展开/折叠光标所在目录时它自己的行号不变，先做 O(1) 校验；命中就完全
    # 不必构建 path->行号 字典。
    if selected_lnum <= 0 || selected_lnum > len(idx)
        || get(idx[selected_lnum - 1], 'path', '') !=# selected_path
      FocusPath(selected_path)
    endif
  endif
  if !empty(s_filter_focus)
    var focus = s_filter_focus
    if win_getid() != focus.win || !empty(s_prompt) || selected_path !=# focus.origin
      s_filter_focus = {}
    elseif has_key(s_filter_hits, focus.target)
      FocusPath(focus.target)
      s_filter_focus = {}
    elseif !s_filter_pending
      s_filter_focus = {}
    endif
  endif
  UpdateActiveHighlight()

  var last_ms: float = reltimefloat(reltime(render_started)) * 1000.0
  var renders: number = get(s_render_stats, 'renders', 0)
  var total_ms: float = get(s_render_stats, 'total_ms', 0.0)
  var max_ms: float = get(s_render_stats, 'max_ms', 0.0)
  s_render_stats.renders = renders + 1
  s_render_stats.total_ms = total_ms + last_ms
  s_render_stats.last_ms = last_ms
  # max({list<Float>}) only became available in Vim 9.1.1684. SimpleTree still
  # supports Vim 9.0, so keep all newly added timing math on explicit Float
  # comparisons instead of depending on the newer aggregate behavior.
  if last_ms > max_ms
    s_render_stats.max_ms = last_ms
  endif
  s_render_stats.visible_lines = len(out)
enddef

# =============================================================
# 根路径切换与锁定
# =============================================================
# 换根时必须丢掉的、只对旧根有意义的状态。SetRoot() 之外 Toggle() 也会换根
# (`:SimpleTree {dir}`)，两条路径必须做同样的清理，否则 c/x/D 会作用在换根后
# 已经看不见的路径上，旧根还会一直被 watch 着。
def DiscardRootScopedState()
  UnwatchAllDirs()
  # 提供方为旧根关掉的 watch/git 只属于旧根；SetRoot() 会紧接着按新的 opts
  # 重新赋值，其余换根入口回到默认全开。
  s_root_opts = RootOptsFrom({})
  # 命中集合是按根算出来的：换根之后它们指向的是一批屏幕上看不见的路径。
  ResetFilter()
  # 换根后旧根下的标记不再可见，留着只会让下一次批量操作作用在看不见的路径上。
  ClearMarks()
  s_git_status = {}
  s_git_repo_root = ''
  s_git_repo_roots = []
  # 一次查询已经在路上时换根，它算的是旧根下的仓库。把 id 作废，否则那批结果
  # 会在新根下重新落盘，直到下一次查询才被顶掉。
  s_git_request_id = 0
  s_git_awaiting_first = false
  BumpRenderEpoch()
enddef

# ExternalSetRoot() 的 opts 归一成布尔表：缺省全开。
def RootOptsFrom(opts: dict<any>): dict<bool>
  return {watch: !!get(opts, 'watch', true), git: !!get(opts, 'git', true)}
enddef

def SetRoot(new_root: string, lock: bool = false, source: string = 'api',
    opts: dict<any> = {})
  var nr = CanonDir(new_root)
  if !IsDir(nr)
    echohl ErrorMsg
    echom '[SimpleTree] invalid root: ' .. nr
    echohl None
    return
  endif
  var old_root = s_root
  # 换根之前把旧根记下来：这一步之后 s_root 就再也指不回它了，而它的展开
  # 集合此刻还完整地留在 s_state 里。
  PersistSessionState()
  DiscardRootScopedState()
  s_root = nr
  s_root_opts = RootOptsFrom(opts)
  if lock
    s_root_locked = true
  endif

  EnsureWindowAndBuffer()
  if !BEnsureBackend()
    echohl ErrorMsg
    echom '[SimpleTree] backend not available'
    echohl None
    return
  endif

  RestoreSessionState(s_root)
  var st = GetNodeState(s_root)
  st.expanded = true
  # 换根之后再存一次，这次记的是新根。否则文件里的 last_root 一直落后一次
  # 换根，而它正是 g:simpletree_restore_last_root 下次开树要读的东西。
  PersistSessionState()

  for [p, id] in items(s_pending)
    try
      BCancel(id)
    catch
    endtry
  endfor
  s_pending = {}
  s_loading = {}
  s_cache = {}
  s_cache_has_metadata = {}
  s_loading_has_metadata = {}
  s_scan_errors = {}
  s_dir_mtimes = {}

  SyncPolicyWatch(WatcherEnabled() && s_git_ignore ? s_root : '')
  ScanDirAsync(s_root)
  GitStatusRefresh()
  # `path` keeps RootChanged consistent with the rest of the filesystem event
  # surface, while `root` remains the canonical, documented field.  `source`
  # lets suite integrations distinguish a user action from their own echo.
  Emit('RootChanged', {
    root: s_root,
    path: s_root,
    old_root: old_root,
    source: source,
  })
  Render()
enddef

export def OnToggleRootLock()
  s_root_locked = !s_root_locked
  echo '[SimpleTree] root lock: ' .. (s_root_locked ? 'ON' : 'OFF')
enddef

def GuardRootLock(): bool
  if s_root_locked
    echo '[SimpleTree] root is locked. Press L to unlock.'
    return true
  endif
  return false
enddef

export def OnRootHere()
  if GuardRootLock()
    return
  endif
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  var p = node.is_dir ? node.path : fnamemodify(node.path, ':h')
  SetRoot(p, false, 'here')
enddef

export def OnRootUp()
  if GuardRootLock()
    return
  endif
  if s_root ==# ''
    return
  endif

  var cur = CanonDir(s_root)
  var up = ParentDir(cur)

  if RStripSlash(up) ==# RStripSlash(cur)
    return
  endif

  SetRoot(up, false, 'up')
enddef

export def OnRootPrompt()
  if GuardRootLock()
    return
  endif
  var start = s_root !=# '' ? s_root : getcwd()
  var inp = input('SimpleTree new root: ', start, 'dir')
  if inp ==# ''
    return
  endif
  SetRoot(inp, false, 'prompt')
enddef

export def OnRootCwd()
  if GuardRootLock()
    return
  endif
  SetRoot(getcwd(), false, 'cwd')
enddef

export def OnRootCurrent()
  if s_root_locked
    echo '[SimpleTree] root is locked. Press L to unlock.'
    return
  endif

  var ap = ''
  # 最近使用的编辑窗口优先，然后是本 tab 的其余候选窗口（含 acwrite 的
  # remote:// 缓冲区：投影模式下它们能映射回本地路径）。
  var cands = CandidateWindows()
  var ordered: list<dict<any>> = []
  for w in cands
    if w.winid == TargetWindow()
      ordered->add(w)
    endif
  endfor
  for w in cands
    if w.winid != TargetWindow()
      ordered->add(w)
    endif
  endfor
  for w in ordered
    var cand = LocalPathForBufname(bufname(w.bufnr))
    if cand !=# '' && filereadable(cand)
      ap = cand
      break
    endif
  endfor

  if ap ==# ''
    var cur = LocalPathForBufname(bufname('%'))
    if cur !=# '' && filereadable(cur)
      ap = cur
    endif
  endif

  var p = (ap ==# '') ? getcwd() : fnamemodify(ap, ':h')
  SetRoot(p, false, 'current')
enddef

# 打印当前上下文：当前根/锁、树窗口、另一个窗口及其文件
def DebugContext(tag: string): void
  var curbuf = bufnr('%')
  var curbufname = bufname(curbuf)
  var other = OtherWindowId()
  Log(printf('CTX[%s] root="%s" locked=%s tree_win=%d curbuf=%d curbufname="%s" other_win=%d',
    tag, s_root, (s_root_locked ? 'true' : 'false'), s_winid, curbuf, curbufname, other), 'MoreMsg')
  if other != 0
    var w = getwininfo(other)
    if len(w) > 0
      var obuf = w[0].bufnr
      var oname = bufname(obuf)
      var ap = fnamemodify(oname, ':p')
      Log(printf('CTX[%s] other: bufnr=%d name="%s" abs="%s" readable=%s',
        tag, obuf, oname, ap, (filereadable(ap) ? 'true' : 'false')), 'MoreMsg')
    endif
  endif
enddef

# =============================================================
# 用户交互（导出）
# =============================================================
# Remember which editor group owns a tab even when returning to a file that
# is already visible. BufEnter alone misses switches between two windows of
# the same buffer, and entering a saved tree must not borrow another tab's file.
export def OnWindowEnter()
  if !s_open || !IsTargetBuftype(&buftype) || !WinValid()
    return
  endif
  # BufEnter owns file tracking, including the user's auto-follow preference.
  t:simpletree_target_winid = win_getid()
enddef

# 自动跟随当前 buffer：在切换到普通文件缓冲区时，若树已打开则 Reveal
export def AutoFollow()
  # 树未打开或未设置根则忽略
  if !WinValid() || s_root ==# ''
    return
  endif

  # 当前在树窗口内，不跟随
  if win_getid() == s_winid
    return
  endif

  # 只跟随普通缓冲区（buftype 为空）。acwrite 窗口（remote:// 缓冲区）算作
  # 最近使用的编辑窗口——从树里打开文件会落进去——但它的名字不是本地文件，
  # 没有可以定位的行。
  var bt = &buftype
  if !IsTargetBuftype(bt)
    return
  endif
  if bt !=# ''
    t:simpletree_target_winid = win_getid()
    return
  endif

  var curf = expand('%:p')
  if curf ==# '' || !filereadable(curf)
    t:simpletree_active_path = ''
    UpdateActiveHighlight()
    return
  endif
  var ap = AbsPath(curf)
  t:simpletree_active_path = ap
  t:simpletree_target_winid = win_getid()

  # 若文件在根之下，直接 Reveal
  if IsSubPath(s_root, ap)
    RevealPath(ap)
    return
  endif

  # 文件不在当前根下：根据配置决定是否自动切根
  UpdateActiveHighlight()
  if !!get(g:, 'simpletree_auto_follow_change_root', 0)
    if s_root_locked
      Log('AutoFollow: root locked; skip changing root', 'WarningMsg')
      return
    endif
    # 切根到当前文件所在目录，并 Reveal 到文件
    var new_root = fnamemodify(ap, ':h')
    if IsDir(new_root)
      SetRoot(new_root, false, 'auto-follow')
      RevealPath(ap)
    endif
  else
    # 不切根时，若文件超出当前根，仅在日志中提示（debug 模式）
    Log('AutoFollow: file outside root; no change', 'Comment')
  endif
enddef

def CursorLine(): number
  if !WinValid()
    return 0
  endif
  var pos = getcurpos(s_winid)
  return len(pos) > 1 ? pos[1] : 0
enddef

def CursorNode(): dict<any>
  if !WinValid()
    return {}
  endif
  var pos = getcurpos(s_winid)
  var lnum = len(pos) > 1 ? pos[1] : 0
  if lnum <= 0 || lnum > len(s_line_index)
    return {}
  endif
  var node = s_line_index[lnum - 1]
  return node
enddef

# 不再在找不到目标时跳到顶部，保持当前位置
# 后台渲染也会恢复焦点；直接移动 cursor 避免 :normal 把合成按键
# 放入 typeahead、使 Vim 离开 SafeState，进而阻塞宿主的下一次动作。
def FocusPath(path: string): void
  if !WinValid() || path ==# ''
    return
  endif
  var target = PathLine(path)
  if target > 0
    try | call win_execute(s_winid, 'call cursor(' .. target .. ', 1)') | catch | endtry
  endif
enddef

def FocusFirstChild(dir_path: string): void
  if !WinValid()
    return
  endif
  var idx_dir = -1
  var dir_depth = -1
  for i in range(len(s_line_index))
    if get(s_line_index[i], 'path', '') ==# dir_path
      idx_dir = i
      dir_depth = get(s_line_index[i], 'depth', -1)
      break
    endif
  endfor
  if idx_dir < 0
    return
  endif
  var next_idx = idx_dir + 1
  if next_idx < len(s_line_index)
    var next = s_line_index[next_idx]
    if get(next, 'depth', -1) == dir_depth + 1
      try
        call win_execute(s_winid, 'call cursor(' .. (next_idx + 1) .. ', 1)')
      catch
      endtry
    endif
  endif
enddef

# 折叠最近的已展开祖先
def CollapseNearestExpandedAncestor(path: string): void
  var p = fnamemodify(path, ':h')
  while p !=# ''
    if p ==# s_root
      return
    endif
    if GetNodeState(p).expanded
      ToggleDir(p)
      FocusPath(p)
      return
    endif
    var nextp = fnamemodify(p, ':h')
    if nextp ==# p
      break
    endif
    p = nextp
  endwhile
  var parent = fnamemodify(path, ':h')
  if parent !=# '' && parent !=# s_root
    FocusPath(parent)
  endif
enddef

def ToggleDir(path: string)
  var st = GetNodeState(path)
  st.expanded = !st.expanded
  if st.expanded
    if !has_key(s_cache, path) && !get(s_loading, path, v:false)
      ScanDirAsync(path)
    else
      WatchDir(path)
    endif
    Emit('DirExpanded', {path: path})
  else
    UnwatchDir(path)
    Emit('DirCollapsed', {path: path})
  endif
  Render()
enddef

# 在当前窗口旁新开一个分屏并在里面打开 p；新窗口成为此后的编辑目标。
def OpenInNewSplit(p: string)
  if !!get(g:, 'simpletree_split_force_right', 1)
    execute 'belowright vsplit'
  else
    execute 'vsplit'
  endif
  execute 'edit ' .. fnameescape(p)
  t:simpletree_target_winid = win_getid()
enddef

def OpenFile(p: string, openmode: string = 'edit', Place: func = null_function)
  if p ==# ''
    return
  endif
  # keep_in_file = 1 表示打开后保持在文件窗口
  var keep_in_file = !!get(g:, 'simpletree_keep_focus', 1)

  var target_win = openmode ==# 'tabedit' ? 0 : ResolveTargetWindow(openmode ==# 'edit' ? p : '')
  if target_win < 0
    return
  endif

  if index(['split', 'vsplit', 'tabedit'], openmode) >= 0
    if target_win > 0
      win_gotoid(target_win)
    endif
    if openmode ==# 'tabedit' && Place != null_function && exists('*g:VimrcOpenFileTab')
      g:VimrcOpenFileTab(p)
    else
      execute openmode .. ' ' .. fnameescape(p)
    endif
    t:simpletree_target_winid = win_getid()
  elseif target_win != 0
    call win_gotoid(target_win)
    var switched = false
    try
      if expand('%:p') !=# p
        execute 'edit ' .. fnameescape(p)
        switched = true
      endif
    catch
      # 目标窗口里的缓冲区改过还没存，而 'hidden' 关着（Vim 默认）：:edit 抛
      # E37 / E162。remote:// 这类 acwrite 缓冲区在编辑期间天然是 modified 的，
      # 从前它们根本不是候选窗口、这一步会走分屏；现在别让整个打开动作失败，
      # 也别把用户丢在那个窗口里，就地另开一个分屏。
      Log('cannot reuse target window (' .. v:exception .. '); opening a split', 'WarningMsg')
      OpenInNewSplit(p)
    endtry
    if switched && TerminalUI() && win_getid() == target_win && expand('%:p') ==# p
        && exists('*g:VimrcRestoreBufferView')
      g:VimrcRestoreBufferView()
    endif
  else
    # 无候选或选择了“新建分屏”时，右侧新建分屏并打开
    OpenInNewSplit(p)
  endif
  # Apply an explicit preview location in the actual editor even when
  # simpletree_keep_focus returns keyboard focus to the sidebar.
  if Place != null_function
    Place()
  endif
  t:simpletree_active_path = AbsPath(p)
  Emit('NodeOpened', {path: ActivePath()})

  # 只有在不需要保持在文件窗口时，才回到树窗口
  if !keep_in_file && WinValid()
    call win_gotoid(s_winid)
  endif
enddef

export def OnEnter()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  if node.is_dir
    ToggleDir(node.path)
  else
    OpenFile(node.path)
  endif
enddef

# l：目录上展开并定位第一个子项；文件上打开文件
export def OnExpand()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  if node.is_dir
    if !GetNodeState(node.path).expanded
      ToggleDir(node.path)
    endif
    FocusFirstChild(node.path)
  else
    OpenFile(node.path)
  endif
enddef

# h：目录已展开时折叠当前；目录已折叠或文件时折叠最近的已展开父目录
export def OnCollapse()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  if node.is_dir
    if GetNodeState(node.path).expanded
      ToggleDir(node.path)
    else
      var parent = fnamemodify(node.path, ':h')
      if parent ==# s_root
        return
      endif
      CollapseNearestExpandedAncestor(node.path)
    endif
  else
    CollapseNearestExpandedAncestor(node.path)
  endif
enddef

# 一键折叠根下所有目录
export def OnCollapseAll()
  if s_root ==# ''
    echo '[SimpleTree] root not set'
    return
  endif
  var count = 0
  # 关闭所有已展开（不含 root）
  for [p, st] in items(s_state)
    if p !=# s_root && get(st, 'expanded', v:false)
      s_state[p].expanded = false
      count += 1
    endif
  endfor
  # 取消所有非 root 的挂起请求与加载标记
  for [p, id] in items(s_pending)
    if p !=# s_root
      try | BCancel(id) | catch | endtry
    endif
  endfor
  s_pending = filter(s_pending, (k, _) => k ==# s_root)
  s_loading = filter(s_loading, (k, _) => k ==# s_root)
  s_loading_has_metadata = filter(s_loading_has_metadata, (k, _) => k ==# s_root)
  for p in keys(s_watched)
    if p !=# s_root
      UnwatchDir(p)
    endif
  endfor

  Render()
  echo '[SimpleTree] collapsed all under root (' .. count .. ' dirs)'
enddef

export def OnRefresh()
  Refresh()
enddef

export def OnToggleHidden()
  s_hide_dotfiles = !s_hide_dotfiles
  g:simpletree_hide_dotfiles = s_hide_dotfiles ? 1 : 0
  Refresh()
enddef

export def OnToggleGitIgnore()
  s_git_ignore = !s_git_ignore
  g:simpletree_git_ignore = s_git_ignore ? 1 : 0
  SyncPolicyWatch(WatcherEnabled() && s_git_ignore ? s_root : '')
  Refresh()
enddef

export def CompleteSort(arglead: string, _cmdline: string, _cursorpos: number): list<string>
  var lead = tolower(arglead)
  return SORT_MODES->copy()->filter((_, mode) => stridx(mode, lead) == 0)
enddef

export def SetSort(requested: string = '')
  var old_mode = SortMode()
  var mode = tolower(trim(requested))
  if mode ==# ''
    mode = SORT_MODES[(index(SORT_MODES, old_mode) + 1) % len(SORT_MODES)]
  elseif index(SORT_MODES, mode) < 0
    echohl WarningMsg
    echom '[SimpleTree] unknown sort mode: ' .. requested .. ' (use name, extension, mtime or size)'
    echohl None
    return
  endif
  g:simpletree_sort = mode
  BumpRenderEpoch()
  if RequiresMetadata(mode) && !CachedSnapshotsHaveMetadata()
    # 当前快照确实缺 metadata 时才重扫；rich snapshot 在模式间切换时复用。
    Refresh()
  else
    Render()
  endif
  echo '[SimpleTree] sort: ' .. mode .. (get(g:, 'simpletree_sort_reverse', 0) ? ' (reversed)' : '')
enddef

export def CompleteColumns(arglead: string, _cmdline: string, _cursorpos: number): list<string>
  return (COLUMN_NAMES + ['none'])->copy()->filter((_, name) => stridx(name, arglead) == 0)
enddef

# :SimpleTreeColumns [size|mtime|symlink]...  空参数在"全开"和"全关"之间切换。
# 开启需要 metadata，走的是 SetSort() 那条一模一样的"缺了才重扫"逻辑。
export def SetColumns(requested: string = '')
  var wanted: list<string> = []
  var words = split(trim(requested), '\s\+')
  if empty(words)
    wanted = empty(ColumnList()) ? ['size', 'mtime'] : []
  elseif len(words) == 1 && (words[0] ==# 'none' || words[0] ==# 'off')
    wanted = []
  else
    for name in words
      if index(COLUMN_NAMES, name) < 0
        echohl WarningMsg
        echom '[SimpleTree] unknown column: ' .. name .. ' (use size, mtime, symlink or none)'
        echohl None
        return
      endif
      if index(wanted, name) < 0
        wanted->add(name)
      endif
    endfor
  endif

  g:simpletree_columns = wanted
  BumpRenderEpoch()
  if RequiresMetadata() && !CachedSnapshotsHaveMetadata()
    Refresh()
  else
    Render()
  endif
  echo '[SimpleTree] columns: ' .. (empty(wanted) ? 'none' : join(wanted, ' '))
enddef

export def OnSortCycle()
  SetSort()
enddef

export def ToggleSortReverse()
  g:simpletree_sort_reverse = get(g:, 'simpletree_sort_reverse', 0) ? 0 : 1
  BumpRenderEpoch()
  Render()
  echo '[SimpleTree] sort reverse: ' .. (g:simpletree_sort_reverse ? 'on' : 'off')
enddef

export def OnClose()
  Close()
enddef

# 树 buffer 只有一个,被 wipe 说明最后一个窗口也没了——整个会话结束,
# 所有 tab 的记录一起作废。
export def OnBufWipe()
  EndFrontendSession()
  s_tabs = {}
  s_winid = 0
  s_bufnr = -1
enddef

# ===== 文件操作：复制/剪切/粘贴/新建/重命名/删除 =====
export def OnCopy()
  var targets = ActionTargets()
  if empty(targets)
    echo '[SimpleTree] nothing to copy'
    return
  endif
  s_clipboard = {mode: 'copy', items: targets}
  echo len(targets) == 1
    ? ('[SimpleTree] copy: ' .. targets[0])
    : printf('[SimpleTree] copy %d items: %s', len(targets), SummarizePaths(targets))
enddef

export def OnCut()
  var targets = ActionTargets()
  if empty(targets)
    echo '[SimpleTree] nothing to cut'
    return
  endif
  # 标记集合里根目录已经被 MarkPath() 挡住了，这里挡的是光标落在根节点上。
  if targets->copy()->filter((_, p) => PathEq(p, s_root))->len() > 0
    echo '[SimpleTree] workspace root cannot be moved'
    return
  endif
  s_clipboard = {mode: 'cut', items: targets}
  echo len(targets) == 1
    ? ('[SimpleTree] cut: ' .. targets[0])
    : printf('[SimpleTree] cut %d items: %s', len(targets), SummarizePaths(targets))
enddef

# 这一项被跳过。cut 模式下它必须留在剪贴板里：用户还没有得到这次移动，
# 下一次 p 应该还能重试。
def PasteSkip(ctx: dict<any>, src: string): dict<any>
  if ctx.mode ==# 'cut'
    ctx.remaining->add(src)
  endif
  return {}
enddef

# 计划一项粘贴：所有策略校验和冲突询问都在这里完成，返回一个已批准的搬运作业，
# 空字典表示跳过。
#
# 计划整批发生在任何字节移动之前，这是异步执行带来的约束：搬运一旦交给守护
# 进程，用户就不应该再被一个提示打断，作业也不能建立在一个已经过时的回答上。
def PlanPasteJob(ctx: dict<any>, src: string, reserved: dict<bool>): dict<any>
  var mode = ctx.mode
  var destDir = ctx.destDir
  if !PathExists(src)
    echo '[SimpleTree] skip missing: ' .. src
    return PasteSkip(ctx, src)
  endif
  var base = fnamemodify(src, ':t')
  var source_type = getftype(src)
  var source_is_link = source_type ==# 'link'
  # A directory symlink is still a link object for copy/move semantics.
  var source_subtree = source_type ==# 'dir'
  if !WorkspaceContainsOperationPath(src, true)
    echohl ErrorMsg | echom '[SimpleTree] source resolves outside the workspace' | echohl None
    return PasteSkip(ctx, src)
  endif
  if source_type ==# 'dir'
    && IsSubPath(ResolvedNormPath(src), ResolvedNormPath(destDir))
    echohl WarningMsg | echom '[SimpleTree] cannot paste a directory into itself' | echohl None
    return PasteSkip(ctx, src)
  endif
  if mode ==# 'cut'
      && RefuseModifiedBuffers(src, source_subtree, 'move', !source_is_link)
    return PasteSkip(ctx, src)
  endif

  var proposed = PathJoin(destDir, base)
  var dst = ''
  var same_target = PathEq(src, proposed)
    || PathEq(ResolvedNormPath(src), ResolvedNormPath(proposed))
  if same_target
    if mode ==# 'cut'
      echo '[SimpleTree] source is already in the target directory'
      return PasteSkip(ctx, src)
    endif
    dst = AskUniqueName(destDir, base .. ' copy', reserved)
  else
    dst = ResolveConflict(destDir, base, reserved)
  endif
  if dst ==# ''
    echo '[SimpleTree] skip: ' .. base
    return PasteSkip(ctx, src)
  endif
  if !IsSubPath(destDir, dst) || PathEq(destDir, dst)
    echohl ErrorMsg | echom '[SimpleTree] target must stay inside destination directory' | echohl None
    return PasteSkip(ctx, src)
  endif
  var target_is_link = getftype(dst) ==# 'link'
  var target_was_dir = getftype(dst) ==# 'dir'
  var destination_buffer_subtree = source_subtree || target_was_dir
  if RefuseModifiedBuffers(dst, destination_buffer_subtree, 'replace', !target_is_link)
    return PasteSkip(ctx, src)
  endif

  return {
    src: src,
    dst: dst,
    base: base,
    source_is_link: source_is_link,
    source_subtree: source_subtree,
    target_is_link: target_is_link,
    destination_buffer_subtree: destination_buffer_subtree,
    rename_plan: mode ==# 'cut' ? BufferRenamePlan(src, dst, source_subtree) : [],
  }
enddef

# 一次搬运结束后的编辑器侧收尾。transfer 的形状对同步实现和守护进程是同一个，
# 所以这里不需要知道是谁做的活。
def PasteApply(ctx: dict<any>, job: dict<any>, transfer: dict<any>)
  var mode = ctx.mode
  var installed = get(transfer, 'installed', false)
  # 备份路径必须先于失败分支上报。搬运失败时旧目标已经被挪到一个点开头的兄弟
  # 名字下（默认 g:simpletree_hide_dotfiles 还让它在树里看不见），这条路径是
  # 用户找回自己文件的唯一线索——恰恰是最不能吞掉它的时候。
  var backup = get(transfer, 'backup', '')
  if backup !=# ''
    echohl WarningMsg
    echom '[SimpleTree] ' .. (installed
      ? 'operation succeeded; old target backup remains at: '
      : 'the old target could not be restored; it is preserved at: ') .. backup
    echohl None
  endif
  if !installed
    var why = get(transfer, 'message', '')
    echohl ErrorMsg
    echom '[SimpleTree] failed to ' .. (mode ==# 'copy' ? 'copy' : 'move') .. ': ' .. job.src
      .. (why ==# '' ? '' : ' (' .. why .. ')')
    echohl None
    if mode ==# 'cut'
      ctx.remaining->add(job.src)
    endif
    if backup !=# ''
      # The failed rollback left the old destination displaced.
      Emit('PathsChanged', {paths: [job.dst]})
    endif
    return
  endif

  var source_removed = mode ==# 'cut' && get(transfer, 'source_removed', false)
  # 关闭被替换目标的未修改缓冲区，再把成功移动的源缓冲区改到新路径。
  WipeBuffersForPath(job.dst, job.destination_buffer_subtree,
    !job.target_is_link && !job.source_is_link)
  if source_removed
    ApplyBufferRenamePlan(job.rename_plan)
  endif
  ctx.focused = job.dst
  InvalidateAndRescan(ctx.destDir)
  if mode ==# 'cut'
    var sp = fnamemodify(job.src, ':h')
    if sp !=# ctx.destDir
      InvalidateAndRescan(sp)
    endif
    if source_removed
      echo '[SimpleTree] moved: ' .. job.base .. ' -> ' .. ctx.destDir
    else
      ctx.remaining->add(job.src)
      echohl WarningMsg
      echom '[SimpleTree] copied safely, but source was not fully removed: ' .. job.src
      echohl None
    endif
  else
    echo '[SimpleTree] copied: ' .. job.base .. ' -> ' .. ctx.destDir
  endif
  # One exact notification per transfer. A cross-device cut that installed a
  # copy kept the source intact; only a completed move changes both entries.
  Emit('PathsChanged', {paths: source_removed ? [job.src, job.dst] : [job.dst]})
enddef

# 作业一项一项地跑，而不是一次全部发给守护进程：并发搬运会让失败报告的顺序和
# 同名目标的判定都变得不确定，而排队的代价只是延迟——一次复制本来就吃满守护
# 进程的一个阻塞线程。
#
# 循环 + 回调而不是递归：同步回退路径下每项递归一层，一个上百项的标记集合会
# 撞上 'maxfuncdepth'。异步分支在派发后直接返回，栈由 DispatchLine 重新起。
def PasteStep(ctx: dict<any>)
  while ctx.index < len(ctx.jobs)
    var job = ctx.jobs[ctx.index]
    if ctx.mode ==# 'cut' && !PathExists(job.dst)
        && !empty(globpath(&runtimepath, 'autoload/simplecc/files.vim'))
        && simplecc#core#IsRunning()
      simplecc#files#Begin(job.src, job.dst, job.source_subtree,
        () => CompleteIntegratedMove(ctx, job))
      return
    endif
    if BFsOp(ctx.mode ==# 'cut' ? 'move' : 'copy', job.src, job.dst,
        function(PasteStepDone, [ctx])) > 0
      return
    endif
    # 没有 fs-ops 能力，或请求发不出去：退回 Vim 内的同步实现，绝不丢掉这一项。
    PasteApply(ctx, job, ctx.mode ==# 'cut'
      ? MovePathSafely(job.src, job.dst)
      : CopyPathSafely(job.src, job.dst))
    ctx.index += 1
  endwhile
  PasteFinish(ctx)
enddef

# The preview is deferred; only this callback may advance its cut queue.
# A cross-device rename is rejected instead of silently becoming a copy while
# the server/import edits assume the old URI has ceased to exist.
def CompleteIntegratedMove(ctx: dict<any>, job: dict<any>): bool
  if PathExists(job.dst) || !WorkspaceContainsOperationPath(job.src, true)
      || !WorkspaceContainsOperationPath(fnamemodify(job.dst, ':h'))
      || RefuseModifiedBuffers(job.src, job.source_subtree, 'move', !job.source_is_link)
      || rename(job.src, job.dst) != 0
    echohl ErrorMsg | echom '[SimpleTree] move failed; source retained and imports were not changed' | echohl None
    return false
  endif
  job.rename_plan = BufferRenamePlan(job.src, job.dst, job.source_subtree)
  PasteApply(ctx, job, {installed: true, source_removed: true, backup: ''})
  ctx.index += 1
  s_clipboard = {mode: 'cut', items: mapnew(ctx.jobs[ctx.index :], (_, item) => item.src) + ctx.remaining}
  timer_start(0, (_) => PasteStep(ctx))
  return true
enddef

def PasteStepDone(ctx: dict<any>, transfer: dict<any>)
  PasteApply(ctx, ctx.jobs[ctx.index], transfer)
  ctx.index += 1
  PasteStep(ctx)
enddef

def PasteFinish(ctx: dict<any>)
  # 粘贴成功后标记就过期了：源路径在 cut 之后已经不存在，留着只会让下一个
  # 操作作用在一批幽灵路径上。
  if ctx.focused !=# ''
    ClearMarks()
  endif
  Render()
  if ctx.focused !=# ''
    RevealPath(ctx.focused)
  endif

  if ctx.mode ==# 'cut'
    s_clipboard = len(ctx.remaining) == 0
      ? {mode: '', items: []}
      : {mode: 'cut', items: ctx.remaining}
  endif
enddef

export def OnPaste()
  if type(s_clipboard) != v:t_dict || get(s_clipboard, 'mode', '') ==# '' || len(get(s_clipboard, 'items', [])) == 0
    echo '[SimpleTree] clipboard empty'
    return
  endif
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] no target selected'
    return
  endif
  var destDir = TargetDirForNode(node)
  if destDir ==# '' || !isdirectory(destDir)
    echo '[SimpleTree] invalid target directory'
    return
  endif
  if !WorkspaceContainsOperationPath(destDir)
    echohl ErrorMsg | echom '[SimpleTree] refusing to write through a directory link outside the workspace' | echohl None
    return
  endif

  var ctx: dict<any> = {
    mode: s_clipboard.mode,
    destDir: destDir,
    jobs: [],
    index: 0,
    remaining: [],
    focused: '',
  }
  var reserved: dict<bool> = {}
  for src in copy(s_clipboard.items)
    var job = PlanPasteJob(ctx, src, reserved)
    if !empty(job)
      reserved[job.dst] = true
      ctx.jobs->add(job)
    endif
  endfor
  PasteStep(ctx)
enddef

export def OnNewFile()
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] no target selected'
    return
  endif
  var destDir = TargetDirForNode(node)
  if destDir ==# '' || !isdirectory(destDir)
    echo '[SimpleTree] invalid target directory'
    return
  endif
  if !WorkspaceContainsOperationPath(destDir)
    echohl ErrorMsg | echom '[SimpleTree] refusing to create through a directory link outside the workspace' | echohl None
    return
  endif
  var raw_name = input('New file name: ', '')
  if trim(raw_name) ==# ''
    return
  endif
  var name = SafeRelativeName(raw_name)
  if name ==# ''
    echohl ErrorMsg | echom '[SimpleTree] enter a relative path without . or .. segments' | echohl None
    return
  endif
  var dst = AskUniqueName(destDir, name)
  if dst ==# ''
    return
  endif
  var parent = fnamemodify(dst, ':h')
  if !EnsureWorkspaceDirectory(parent)
    echohl ErrorMsg
    echom '[SimpleTree] refusing to create through a path that leaves the workspace'
    echohl None
    return
  endif
  try
    if writefile([], dst, 'b') != 0
      echohl ErrorMsg | echom '[SimpleTree] create file failed: ' .. dst | echohl None
      return
    endif
  catch
    echohl ErrorMsg | echom '[SimpleTree] create file exception: ' .. v:exception | echohl None
    return
  endtry
  echo '[SimpleTree] created file: ' .. dst
  Emit('FileCreated', {path: dst, is_dir: false})
  InvalidateAndRescan(destDir)
  Render()
  RevealPath(dst)
  if !!get(g:, 'simpletree_open_on_create', 1)
    OpenFile(dst)
  endif
enddef

export def OnNewFolder()
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] no target selected'
    return
  endif
  var destDir = TargetDirForNode(node)
  if destDir ==# '' || !isdirectory(destDir)
    echo '[SimpleTree] invalid target directory'
    return
  endif
  if !WorkspaceContainsOperationPath(destDir)
    echohl ErrorMsg | echom '[SimpleTree] refusing to create through a directory link outside the workspace' | echohl None
    return
  endif
  var raw_name = input('New folder name: ', '')
  if trim(raw_name) ==# ''
    return
  endif
  var name = SafeRelativeName(raw_name)
  if name ==# ''
    echohl ErrorMsg | echom '[SimpleTree] enter a relative path without . or .. segments' | echohl None
    return
  endif
  var dst = AskUniqueName(destDir, name)
  if dst ==# ''
    return
  endif
  if !EnsureWorkspaceDirectory(dst)
    echohl ErrorMsg
    echom '[SimpleTree] refusing to create through a path that leaves the workspace'
    echohl None
    return
  endif
  echo '[SimpleTree] created folder: ' .. dst
  Emit('FileCreated', {path: dst, is_dir: true})
  InvalidateAndRescan(destDir)
  Render()
  RevealPath(dst)
enddef

export def OnRename()
  var node = CursorNode()
  if !IsActionableNode(node)
    echo '[SimpleTree] nothing to rename'
    return
  endif
  if get(node, 'is_root', v:false)
    echo '[SimpleTree] workspace root cannot be renamed here'
    return
  endif
  var src = node.path
  if !WorkspaceContainsOperationPath(src, true)
    echohl ErrorMsg | echom '[SimpleTree] refusing to rename a path that resolves outside the workspace' | echohl None
    return
  endif
  var parent = fnamemodify(src, ':h')
  var base = fnamemodify(src, ':t')
  var newname = input('Rename to: ', base)
  if newname ==# ''
    return
  endif
  if SafeLeafName(newname) ==# ''
    echohl ErrorMsg | echom '[SimpleTree] enter a single safe file name (not . or ..)' | echohl None
    return
  endif
  var dst = PathJoin(parent, newname)
  if dst ==# src
    return
  endif
  if !IsSubPath(parent, dst) || PathEq(parent, dst) || !PathEq(fnamemodify(dst, ':h'), parent)
    echohl ErrorMsg | echom '[SimpleTree] rename target must stay in the same directory' | echohl None
    return
  endif

  var source_type = getftype(src)
  var source_is_link = source_type ==# 'link'
  var subtree = source_type ==# 'dir'
  if RefuseModifiedBuffers(src, subtree, 'rename', !source_is_link)
    return
  endif
  var target_is_link = getftype(dst) ==# 'link'
  var target_was_dir = getftype(dst) ==# 'dir'
  var destination_buffer_subtree = subtree || target_was_dir
  if !PathEq(src, dst)
      && RefuseModifiedBuffers(dst, destination_buffer_subtree, 'replace', !target_is_link)
    return
  endif
  var rename_plan = BufferRenamePlan(src, dst, subtree)

  var replacing = PathExists(dst) && !PathEq(src, dst)
  if replacing
    var ans = input('Target exists. Overwrite? [y]es/[n]o: ')
    if ans !=# 'y' && ans !=# 'Y'
      echo '[SimpleTree] rename canceled'
      return
    endif
  endif

  if !empty(globpath(&runtimepath, 'autoload/simplecc/files.vim')) && !replacing && !PathEq(src, dst)
    simplecc#files#Begin(src, dst, subtree, () => CompleteTreeRename(src, dst, subtree,
      source_is_link, target_is_link, destination_buffer_subtree, rename_plan))
    return
  endif
  CompleteTreeRename(src, dst, subtree, source_is_link, target_is_link,
    destination_buffer_subtree, rename_plan)
enddef

def CompleteTreeRename(src: string, dst: string, subtree: bool, source_is_link: bool,
    target_is_link: bool, destination_buffer_subtree: bool, rename_plan: list<dict<any>>): bool
  if !WorkspaceContainsOperationPath(src, true)
      || RefuseModifiedBuffers(src, subtree, 'rename', !source_is_link)
    return false
  endif
  if RenamePathSafely(src, dst)
    echo '[SimpleTree] renamed: ' .. fnamemodify(src, ':t') .. ' -> ' .. fnamemodify(dst, ':t')
    if !PathEq(src, dst)
      WipeBuffersForPath(dst, destination_buffer_subtree,
        !target_is_link && !source_is_link)
    endif
    ApplyBufferRenamePlan(BufferRenamePlan(src, dst, subtree))
    Emit('FileRenamed', {old: src, new: dst})
    InvalidateAndRescan(fnamemodify(src, ':h'))
    Render()
    RevealPath(dst)
    return true
  else
    echohl ErrorMsg | echom '[SimpleTree] rename failed' | echohl None
  endif
  return false
enddef

# 删除单个已确认的路径。确认框可能开了任意长时间，所以每一条破坏性守卫都在
# 这里对活的条目重新验证一次——批量删除让这段间隔更长，不是更短。
# 返回 {removed, trashed, parent, reason}；reason 非空表示这一项被拒绝或失败，
# 批量路径把它们汇总后一次性报出来。
def DeleteOneConfirmed(path: string, can_trash: bool): dict<any>
  var result = {removed: false, trashed: false, parent: fnamemodify(path, ':h'), reason: ''}
  if !PathExists(path) || !WorkspaceContainsOperationPath(path, true)
    result.reason = 'path changed; refusing to delete'
    return result
  endif
  var path_type = getftype(path)
  var path_is_link = path_type ==# 'link'
  var subtree = path_type ==# 'dir'
  if RefuseModifiedBuffers(path, subtree, 'delete', !path_is_link)
    result.reason = 'unsaved buffer'
    return result
  endif

  var trashed = can_trash && MoveToTrash(path)
  var removed = trashed
  if can_trash && !trashed
    var fallback = exists('*confirm')
      ? confirm('Move to trash failed. Permanently delete instead?', "&Delete\n&Cancel", 2) == 1
      : input('Move to trash failed. Permanently delete? [y/N]: ') =~? '^y'
    if !fallback
      result.reason = 'canceled'
      return result
    endif
    # The fallback confirmation is another unbounded pause. Do not apply the
    # earlier decision to a path that was replaced while the prompt was open.
    if !PathExists(path) || !WorkspaceContainsOperationPath(path, true)
      result.reason = 'path changed; refusing permanent delete'
      return result
    endif
    path_type = getftype(path)
    path_is_link = path_type ==# 'link'
    subtree = path_type ==# 'dir'
    if RefuseModifiedBuffers(path, subtree, 'delete', !path_is_link)
      result.reason = 'unsaved buffer'
      return result
    endif
  endif
  if !removed
    removed = DeletePathRecursive(path)
    if !removed
      result.reason = 'delete failed'
      return result
    endif
  endif
  # 只关闭未修改缓冲区；modified 已在操作前硬性拒绝。
  WipeBuffersForPath(path, subtree, !path_is_link)
  Emit('FileDeleted', {path: path, trashed: trashed})
  result.removed = true
  result.trashed = trashed
  return result
enddef

# 确认之前先筛一遍：根目录、已消失的路径、解析后跑出工作区的路径和带未保存缓冲区
# 的路径都不进提示框，否则用户是在为一份他不会得到的清单点 Yes。
# 拆成独立函数是因为这层过滤在 headless 下无法经由 confirm() 观察——测试只能直接
# 调它，见 tests/vim_marks.vim。
def DeletableTargets(targets: list<string>): list<string>
  var deletable: list<string> = []
  for p in targets
    if p ==# '' || PathEq(p, s_root)
      echohl WarningMsg | echom '[SimpleTree] refusing to delete workspace root' | echohl None
      continue
    endif
    if !PathExists(p)
      echo '[SimpleTree] path not exists: ' .. p
      continue
    endif
    if !WorkspaceContainsOperationPath(p, true)
      echohl ErrorMsg | echom '[SimpleTree] refusing to delete a path that resolves outside the workspace: ' .. p | echohl None
      continue
    endif
    if RefuseModifiedBuffers(p, getftype(p) ==# 'dir', 'delete', getftype(p) !=# 'link')
      continue
    endif
    deletable->add(p)
  endfor
  return deletable
enddef

export def OnDelete()
  var targets = ActionTargets()
  if empty(targets)
    echo '[SimpleTree] nothing to delete'
    return
  endif

  var deletable = DeletableTargets(targets)
  if empty(deletable)
    return
  endif

  var can_trash = len(TrashCommand(deletable[0])) > 0
  var action = can_trash ? 'Move to trash' : 'Permanently delete'
  var msg = len(deletable) == 1
    ? printf('%s %s "%s" ?', action,
        (getftype(deletable[0]) ==# 'dir' ? 'directory' : 'file'), deletable[0])
    : printf('%s %d items: %s ?', action, len(deletable), SummarizePaths(deletable))
  var ok = 0
  if exists('*confirm')
    ok = (confirm(msg, "&Yes\n&No", 2) == 1) ? 1 : 0
  else
    ok = (input(msg .. ' [y/N]: ') =~? '^y') ? 1 : 0
  endif
  if !ok
    echo '[SimpleTree] delete canceled'
    return
  endif

  var parents: dict<bool> = {}
  var removed: list<string> = []
  var trashed_count = 0
  var failures: list<string> = []
  for p in deletable
    var outcome = DeleteOneConfirmed(p, can_trash)
    if outcome.removed
      removed->add(p)
      if outcome.trashed
        trashed_count += 1
      endif
      if has_key(s_marked, p)
        remove(s_marked, p)
        BumpRenderEpoch()
      endif
      if outcome.parent !=# ''
        parents[outcome.parent] = true
      endif
    else
      failures->add(fnamemodify(RStripSlash(p), ':t') .. ': ' .. outcome.reason)
    endif
  endfor

  for parent in keys(parents)
    InvalidateAndRescan(parent)
  endfor
  Render()

  if !empty(failures)
    echohl ErrorMsg
    echom printf('[SimpleTree] %d of %d not deleted: %s',
      len(failures), len(deletable), join(failures[0 : 4], '; '))
    echohl None
  endif
  if empty(removed)
    return
  endif
  if len(removed) == 1
    echo '[SimpleTree] ' .. (trashed_count > 0 ? 'moved to trash: ' : 'deleted: ') .. removed[0]
  else
    echo printf('[SimpleTree] deleted %d items (%d to trash)', len(removed), trashed_count)
  endif
  var focus = fnamemodify(removed[0], ':h')
  if focus !=# ''
    RevealPath(focus)
  endif
enddef

# ====== 帮助面板（?）======
def BuildHelpLines(): list<string>
  var ca_key = get(g:, 'simpletree_collapse_all_key', 'z')
  var lines: list<string> = [
    'SimpleTree 快捷键说明',
    '----------------------------------------',
    '<CR>/o/双击  打开文件 / 展开或折叠目录',
    'l/→           展开目录 / 打开文件',
    'h/←/<BS>      折叠当前目录或最近的已展开祖先',
    'R     刷新树（仅重扫缓存）',
    'H     显示/隐藏点文件',
    'I     切换 Git / .ignore 过滤（点文件显示由 H 单独控制）',
    's     循环排序：name / extension / mtime / size',
    'gs    反转当前排序',
    'q     关闭树窗口',
    'e     将当前节点设为根（目录；文件取父目录））',
    'U     根上移一层',
    'C     输入路径作为根',
    '.     使用当前工作目录作为根',
    'd     使用当前文件所在目录作为根',
    'L     切换根锁定',
    'c     复制当前节点（文件/目录）',
    'x     剪切当前节点（文件/目录）',
    'p     粘贴到当前选中目录（或文件的父目录）',
    'a     在目标目录中新建文件',
    'n     在目标目录中新建文件',
    'A     在目标目录中新建文件夹',
    'N     在目标目录中新建文件夹',
    'r     重命名当前节点',
    'D     删除当前节点（目录为递归删除）',
    'V     垂直分屏打开文件',
    'S     水平分屏打开文件',
    't     在新标签页打开文件',
    'P     预览文件并保持树焦点',
    'K     查看完整名称和目录，再按 K 或换行关闭',
    'f     定位当前编辑文件',
    'y     复制文件名到寄存器',
    'Y     复制完整路径到寄存器',
    'gx    用系统默认程序打开',
    ca_key .. '     一键折叠根下所有目录',
    'F     按名称过滤文件树（空串清除）',
    'gQ    仅显示 quickfix 文件及上级目录',
    'gG    仅显示 Git 改动和未跟踪文件',
    'gS    仅显示已暂存的文件',
    'gF    清除过滤',
    '/     按名称查找并跳转；]f/[f 下一个/上一个匹配',
    '<Space> 标记/取消标记当前节点（可视模式下按整段选区标记）',
    'gm    标记当前节点的全部可见同级节点',
    'gM    清除全部标记',
    '?     显示/关闭本帮助面板',
  ]
  if UseLivePrompt()
    add(lines, '/ 或 F 输入时预览，回车确认，Esc 还原位置')
    if empty(mapcheck('<C-G>', 'c')) && empty(mapcheck('<C-T>', 'c'))
      add(lines, 'Ctrl-G / Ctrl-T 预览下一个或上一个匹配')
    endif
  endif
  # g:simpletree_mappings 里 'call:Func' 形式的自定义动作（别的插件挂进来的键，
  # 比如 SimpleRemote 的 gu 上传）也列出来，否则 ? 面板对这些键一无所知。
  var custom: list<string> = []
  var mapped = EffectiveKeymap()
  for key in sort(keys(mapped))
    var Fn = CustomActionFunc(mapped[key])
    if Fn !=# ''
      custom->add(printf('%-5s 自定义动作：call %s()', key, Fn))
    endif
  endfor
  if !empty(custom)
    lines->add('----------------------------------------')
    lines->extend(custom)
  endif
  lines->extend([
    '----------------------------------------',
    '提示：新建支持 foo/bar.ext；删除优先移到系统回收站；剪切成功后自动清空剪贴板。',
    '有标记时 c/x/D 作用于整个标记集合，否则作用于光标所在节点。',
    '按键可用 g:simpletree_mappings 自定义；此帮助显示默认键位。',
  ])
  return lines
enddef

def HelpWinValid(): bool
  return s_help_winid != 0 && win_id2win(s_help_winid) > 0
enddef

# 关闭帮助：同时支持浮窗和分屏
def CloseHelp()
  if s_help_popupid != 0 && exists('*popup_close')
    try
      call popup_close(s_help_popupid)
    catch
    endtry
    s_help_popupid = 0
    s_help_bufnr = -1
    return
  endif

  if s_help_winid != 0 && win_id2win(s_help_winid) > 0
    try
      call win_execute(s_help_winid, 'close')
    catch
    endtry
  endif
  s_help_winid = 0
  s_help_bufnr = -1
enddef

# 浮窗优先的帮助显示（不使用 popup_getbuf，修复 E117）
export def ShowHelp()
  if s_help_popupid != 0 && exists('*popup_close')
    CloseHelp()
    return
  endif

  var lines = BuildHelpLines()

  if exists('*popup_create')
    var width = 0
    for l in lines
      width = max([width, strdisplaywidth(l)])
    endfor
    var height = min([max([10, len(lines) + 2]), 30])
    width += 6

    var popid = popup_create(lines, {
      title: NFEnabled() ? '󰙎 SimpleTree Help' : 'SimpleTree Help',
      pos: 'center',
      minwidth: width,
      minheight: height,
      padding: [0, 2, 0, 2],
      border: [1, 1, 1, 1],
      borderchars: ['─', '│', '─', '│', '┌', '┐', '┘', '└'],
      zindex: 200,
      mapping: 0,
      filter: (id, key) => {
        if key ==# 'q' || key ==# "\<Esc>"
          try
            popup_close(id)
          catch
          endtry
          s_help_popupid = 0
          s_help_bufnr = -1
          return 1
        endif
        return 0
      }
    })

    s_help_popupid = popid
    s_help_bufnr = -1

    if exists('*popup_setoptions')
      try
        call popup_setoptions(popid, {
          highlight: 'Normal',
          borderhighlight: ['FloatBorder']
        })
      catch
      endtry
    endif

    if WinValid()
      call win_gotoid(s_winid)
    endif
    return
  endif

  var height = min([max([10, len(lines) + 2]), 30])
  execute 'botright split'
  execute printf('resize %d', height)
  s_help_winid = win_getid()
  call win_execute(s_help_winid, 'silent enew')
  s_help_bufnr = winbufnr(s_help_winid)
  call win_execute(s_help_winid, 'file SimpleTree Help')
  var opts = [
    'setlocal buftype=nofile',
    'setlocal bufhidden=wipe',
    'setlocal nobuflisted',
    'setlocal noswapfile',
    'setlocal nowrap',
    'setlocal nonumber',
    'setlocal norelativenumber',
    'setlocal signcolumn=no',
    'setlocal foldcolumn=0',
    'setlocal winfixheight',
    'setlocal cursorline',
    'setlocal filetype=simpletreehelp'
  ]
  for cmd in opts
    call win_execute(s_help_winid, cmd)
  endfor
  call SetupSyntaxHelp()

  call setbufline(s_help_bufnr, 1, lines)
  var bi = getbufinfo(s_help_bufnr)
  if len(bi) > 0
    var lc = get(bi[0], 'linecount', 0)
    if lc > len(lines)
      call deletebufline(s_help_bufnr, len(lines) + 1, lc)
    endif
  endif
  call win_execute(s_help_winid, 'setlocal nomodifiable')
  call win_execute(s_help_winid, 'nnoremap <silent> <buffer> q :close<CR>')
  if WinValid()
    call win_gotoid(s_winid)
  endif
enddef

# ====== Reveal：展开并定位到目标路径 ======
def FocusIfPresent(path: string): bool
  var np = NormPath(path)
  for i in range(len(s_line_index))
    var ep = get(s_line_index[i], 'path', '')
    if ep ==# np || (ep !=# '' && NormPath(ep) ==# np)
      FocusPath(path)
      return true
    endif
  endfor
  return false
enddef

def RevealTimerCb(id: number, session_generation: number, reveal_generation: number)
  if !s_open || session_generation != s_session_generation
      || reveal_generation != s_reveal_generation || s_reveal_target ==# ''
    return
  endif
  if FocusIfPresent(s_reveal_target)
    s_reveal_target = ''
    s_reveal_waiting = {}
    if s_reveal_timer == id
      try
        call timer_stop(id)
      catch
      endtry
      s_reveal_timer = 0
    endif
  endif
enddef

def HasHiddenRelativeComponent(root: string, path: string): bool
  if !IsSubPath(root, path)
    return false
  endif
  var cur = NormPath(path)
  var root_path = NormPath(root)
  var guard = 0
  while !PathEq(cur, root_path) && guard < 500
    var base = fnamemodify(cur, ':t')
    if base =~# '^\.' && base !=# '.' && base !=# '..'
      return true
    endif
    var parent = NormPath(fnamemodify(cur, ':h'))
    if PathEq(parent, cur)
      break
    endif
    cur = parent
    guard += 1
  endwhile
  return false
enddef

def RevealPathIsContained(path: string, root: string = s_root): bool
  var root_path = NormPath(root)
  var candidate = NormPath(path)
  if !IsSubPath(root_path, candidate)
    return false
  endif

  # Checking only resolve(candidate) is insufficient: a lexical ancestor may
  # escape through a symlink and a deeper symlink may re-enter the workspace.
  # Validate every spelling prefix before any reveal/cache state is touched.
  var resolved_root = ResolvedNormPath(root_path)
  var current = candidate
  var guard = 0
  while guard < 500
    if !IsSubPath(resolved_root, ResolvedNormPath(current))
      return false
    endif
    if PathEq(current, root_path)
      return true
    endif
    var parent = NormPath(fnamemodify(current, ':h'))
    if PathEq(parent, current) || !IsSubPath(root_path, parent)
      return false
    endif
    current = parent
    guard += 1
  endwhile
  return false
enddef

def AttachRevealScan(path: string, reveal_generation: number)
  # A streaming scan may already have published a partial cache. Keep its
  # request intact, but attach the current reveal token so its final chunk can
  # complete the selection after the bounded fallback timer has expired.
  if !has_key(s_cache, path) || get(s_loading, path, false)
    s_reveal_waiting[path] = reveal_generation
    ScanDirAsync(path)
  endif
enddef

def RevealPath(path: string, restoring: bool = false)
  if !s_open || path ==# '' || s_root ==# ''
    return
  endif

  var ap = NormPath(path)
  # Fail before generation, expansion, cache or pending-request mutation.
  if !RevealPathIsContained(ap)
    Log('RevealPath: target outside root; skipped: ' .. ap, 'WarningMsg')
    return
  endif
  s_reveal_generation += 1
  var reveal_generation = s_reveal_generation
  s_reveal_target = ap
  s_reveal_waiting = {}
  if s_reveal_timer != 0
    try | call timer_stop(s_reveal_timer) | catch | endtry
    s_reveal_timer = 0
  endif

  # 目标本身或相对根路径中的任一祖先是点目录时，都必须先显示隐藏项。
  if s_hide_dotfiles && HasHiddenRelativeComponent(s_root, ap)
    # Restoring the cursor after H must respect the user's new setting.
    if restoring
      s_reveal_target = ''
      return
    endif
    s_hide_dotfiles = false
    g:simpletree_hide_dotfiles = 0
    echo '[SimpleTree] dotfiles hidden => OFF (auto). Showing hidden to reveal target.'
    Refresh()
    RevealPath(ap)
    return
  endif

  # Symlink leaves are revealed as entries, never traversed. Directories use
  # their own cache so an explicit directory target can also expand normally.
  var cur_dir = getftype(ap) ==# 'dir' ? ap : fnamemodify(ap, ':h')
  var r = s_root
  var guard = 0
  var chain: list<string> = []
  while cur_dir !=# '' && cur_dir !=# r && guard < 500
    chain->insert(cur_dir, 0)
    var nextp = fnamemodify(cur_dir, ':h')
    if nextp ==# cur_dir
      break
    endif
    cur_dir = nextp
    guard += 1
  endwhile

  # Restoring a selection on refresh must not persist expansion that came
  # solely from a temporary filter.
  for d in chain
    if !restoring || !FilterForcesExpand(d)
      var d_state = GetNodeState(d)
      d_state.expanded = true
    endif
    AttachRevealScan(d, reveal_generation)
  endfor
  if !restoring || !FilterForcesExpand(r)
    var r_state = GetNodeState(r)
    r_state.expanded = true
  endif
  # The root is excluded from chain. Attach the token explicitly when its
  # first scan predates this reveal; otherwise a top-level target could miss
  # the bounded timer and never be selected after a slow root response.
  AttachRevealScan(r, reveal_generation)
  var parent = fnamemodify(ap, ':h')
  var containing_dir = getftype(ap) ==# 'dir' ? ap : parent
  if containing_dir !=# '' && IsSubPath(s_root, containing_dir)
    AttachRevealScan(containing_dir, reveal_generation)
  endif
  Render()

  # 改动点：如果目标行已在当前渲染中出现，立刻定位并结束（不给用户可见跳动）
  if FocusIfPresent(ap)
    s_reveal_target = ''
    s_reveal_waiting = {}
    return
  endif

  # 用少量重试的定时器作为回退（主要靠 ScanDirAsync OnDone 回调触发）
  if exists('*timer_start')
    try
      if s_reveal_timer != 0
        call timer_stop(s_reveal_timer)
      endif
    catch
    endtry
    try
      var session_generation = s_session_generation
      s_reveal_timer = timer_start(150,
        (id) => RevealTimerCb(id, session_generation, reveal_generation), {repeat: 5})
    catch
      FocusPath(ap)
    endtry
  else
    FocusPath(ap)
  endif
enddef
# =============================================================
# 导出 API（供命令调用）
# =============================================================
# A project marker lets the first tree show siblings of src/ too. Only
# widen a local source's root within its own path, never to an entire
# home directory or volume, or through an escaping symlink.
def InitialFileRoot(file: string): string
  var parent = fnamemodify(file, ':h')
  if !TerminalUI() || !exists('*g:VimrcProjectRoot')
      || !exists('*g:VimrcLocalProjectSource') || !g:VimrcLocalProjectSource()
    return parent
  endif
  var root = g:VimrcProjectRoot(file, true)
  if empty(root) || root ==# parent || !isdirectory(root)
      || PathEq(root, fnamemodify(root, ':h')) || PathEq(root, expand('~'))
      || !RevealPathIsContained(file, root)
    return parent
  endif
  return root
enddef

export def Toggle(root: string = '')
  if WinValid()
    Close()
    return
  endif

  var source_winid = win_getid()
  if IsTargetBuftype(&buftype)
    t:simpletree_target_winid = source_winid
  endif
  var curf0 = expand('%:p')
  var curf_abs = ''
  if curf0 !=# '' && filereadable(curf0)
    curf_abs = fnamemodify(curf0, ':p')
    t:simpletree_active_path = curf_abs
  endif

  var rootArg = root
  if rootArg ==# ''
    if (s_open || s_root_locked) && s_root !=# '' && IsDir(s_root)
      # 会话已经在别的 tab 里开着:这里加的是同一棵树的第二个窗口,
      # 不能拿当前文件重新定根,否则会把另一个 tab 的视图也换掉。
      rootArg = s_root
    else
      var last_root = PersistedLastRoot()
      if last_root !=# ''
        rootArg = last_root
      elseif curf_abs ==# ''
        rootArg = getcwd()
      else
        rootArg = InitialFileRoot(curf_abs)
      endif
    endif
  endif

  var new_root = CanonDir(rootArg)
  if !IsDir(new_root)
    echohl ErrorMsg
    echom '[SimpleTree] invalid root: ' .. new_root
    echohl None
    return
  endif
  # `:SimpleTree {dir}` 也是一次换根：和 SetRoot() 一样丢掉只对旧根有意义的状态。
  var old_root = s_root
  if s_root !=# '' && new_root !=# s_root
    PersistSessionState()
    DiscardRootScopedState()
  endif
  s_root = new_root

  # 会话代号只在真正新开一个会话时前进。给已有会话加第二个 tab 窗口时
  # 递增它会让所有在途扫描的回调静默作废，而 s_pending 还留着它们的 id。
  if !s_open
    s_session_generation += 1
    s_open = true
  endif
  SeedModifiedPaths()
  EnsureWindowAndBuffer()
  if !BEnsureBackend()
    echohl ErrorMsg
    echom '[SimpleTree] backend not available'
    echohl None
    return
  endif

  # 展开集合要在第一次扫描/渲染之前回到 s_state，否则恢复出来的目录会在树
  # 已经画完之后才一个个弹开。
  RestoreSessionState(s_root)
  var st = GetNodeState(s_root)
  st.expanded = true
  WatchExpandedDirs()
  GitStatusRefresh()
  Emit('Open', {root: s_root})
  if old_root !=# s_root
    Emit('RootChanged', {
      root: s_root,
      path: s_root,
      old_root: old_root,
      source: empty(root) ? 'open' : 'command',
    })
  endif

  # 改动点：如果有当前文件，优先进行 Reveal，避免初始 Render 的闪烁
  if curf_abs !=# '' && filereadable(curf_abs) && IsSubPath(s_root, curf_abs)
    RevealPath(curf_abs)
  else
    # 无当前文件时再正常扫描并渲染
    ScanDirAsync(s_root)
    Render()
  endif
enddef

export def Refresh()
  # 保存当前光标位置
  var current_node = CursorNode()
  var current_path = get(current_node, 'path', '')

  PruneMarks()

  for [p, id] in items(s_pending)
    try
      BCancel(id)
    catch
    endtry
  endfor
  s_pending = {}
  s_loading = {}
  s_cache = {}
  s_cache_has_metadata = {}
  s_loading_has_metadata = {}
  s_scan_errors = {}
  # 清空修改时间缓存，强制重新检测
  s_dir_mtimes = {}
  # 后端过滤的命中集合是上一次遍历的快照。刷新的意思正是"磁盘变了"，所以它
  # 必须跟着重算，否则过滤视图会一直显示已经删掉的路径。
  if s_filter_source ==# 'daemon'
    StartFilterSearch(s_filter_query)
  endif
  if s_root !=# ''
    ScanDirAsync(s_root)
  endif
  Render()

  # 异步扫描期间目标行暂时不存在，用 Reveal 在扫描完成后恢复。
  if current_path !=# ''
    RevealPath(current_path, true)
  endif
enddef

# =============================================================
# 自动刷新相关
# =============================================================
# 上次刷新时间戳（避免过于频繁的刷新）
var s_last_refresh_time: float = 0.0
# 最小刷新间隔（毫秒）- 避免短时间内多次刷新
const MIN_REFRESH_INTERVAL_MS: float = 1000.0
# 目录修改时间缓存（用于检测文件变化）
var s_dir_mtimes: dict<number> = {}

def ShouldAutoRefresh(): bool
  # 检查是否应该进行自动刷新
  if !WinValid() || s_root ==# ''
    return false
  endif

  # 检查时间间隔
  var now = reltime()->reltimefloat() * 1000.0
  if (now - s_last_refresh_time) < MIN_REFRESH_INTERVAL_MS
    return false
  endif

  return true
enddef

# 获取目录的修改时间
def GetDirMtime(dir_path: string): number
  try
    return getftime(dir_path)
  catch
    return -1
  endtry
enddef

# 检测展开的目录是否有变化
def DetectChangesInExpandedDirs(): list<string>
  var changed: list<string> = []

  # 检查根目录
  if s_root !=# '' && isdirectory(s_root)
    var mtime = GetDirMtime(s_root)
    var cached_mtime = get(s_dir_mtimes, s_root, -1)
    if mtime != cached_mtime && mtime != -1
      changed->add(s_root)
    endif
  endif

  # 检查所有展开的目录
  for [path, state] in items(s_state)
    if get(state, 'expanded', false) && isdirectory(path)
      var mtime = GetDirMtime(path)
      var cached_mtime = get(s_dir_mtimes, path, -1)
      if mtime != cached_mtime && mtime != -1
        changed->add(path)
      endif
    endif
  endfor

  return changed
enddef

# 更新目录修改时间缓存
def UpdateDirMtimes(dirs: list<string> = [])
  if len(dirs) == 0
    # 更新所有展开的目录
    if s_root !=# '' && isdirectory(s_root)
      s_dir_mtimes[s_root] = GetDirMtime(s_root)
    endif
    for [path, state] in items(s_state)
      if get(state, 'expanded', false) && isdirectory(path)
        s_dir_mtimes[path] = GetDirMtime(path)
      endif
    endfor
  else
    # 只更新指定的目录
    for path in dirs
      if isdirectory(path)
        s_dir_mtimes[path] = GetDirMtime(path)
      endif
    endfor
  endif
enddef

# 智能刷新：只在有变化时刷新，并保持光标位置
def SmartRefresh()
  if !WinValid() || s_root ==# ''
    return
  endif
  # mtime 轮询检测变化，交给与 fs_event 相同的定点刷新路径。
  RefreshDirs(DetectChangesInExpandedDirs())
enddef

def DoAutoRefresh()
  # 执行自动刷新并更新时间戳
  if ShouldAutoRefresh()
    s_last_refresh_time = reltime()->reltimefloat() * 1000.0
    SmartRefresh()
  endif
enddef

export def AutoRefreshOnFocus()
  # 当 Vim 获得焦点时自动刷新
  # 这通常意味着用户从其他应用程序切换回来，可能有外部文件变化
  DoAutoRefresh()
enddef

export def AutoRefreshOnIdle()
  # 当光标停止移动一段时间后刷新
  # 仅当 simpletree 窗口可见时才刷新
  if !WinValid()
    return
  endif

  # daemon watch 生效时事件已经推送变更；空闲轮询只在无 watch 时兜底。
  # FocusGained 路径仍保留轮询，覆盖睡眠或网络盘丢事件的场景。
  if WatcherEnabled() && !empty(s_watched) && empty(s_watch_failed)
    return
  endif

  # 使用更长的间隔来避免在编辑时频繁刷新
  var now = reltime()->reltimefloat() * 1000.0
  if (now - s_last_refresh_time) < 3000
    return
  endif

  DoAutoRefresh()
enddef

# WinClosed still has the closing split's actual view. Keep it only on
# the tree left behind in that tab, not on the buffer shared across tabs.
def RememberEditor(id: number)
  if !TerminalUI() || !get(g:, 'jvide_terminal_views', true)
      || winnr('$') != 2 || win_id2win(id) == 0
    return
  endif
  var tree = bufwinid(s_bufnr)
  if tree <= 0 || tree == id
    return
  endif
  var buf = winbufnr(id)
  if !buflisted(buf) || !empty(getbufvar(buf, '&buftype')) || IsForeignName(bufname(buf))
      || !empty(win_gettype(id)) || getwinvar(id, '&previewwindow') || getwinvar(id, '&diff')
      || getwinvar(id, '&scrollbind') || getwinvar(id, '&cursorbind')
    return
  endif
  # :only from the sidebar closes an inactive editor.
  win_execute(id, 'call setwinvar(0, "simpletree_exit_view", winsaveview())')
  setwinvar(tree, 'simpletree_editor', {buf: buf, tick: getbufvar(buf, 'changedtick'),
    wrap: getwinvar(id, '&wrap'), view: getwinvar(id, 'simpletree_exit_view')})
enddef

# :close cannot remove Vim's last window. Reuse a real buffer by number
# (including a hidden, modified one) without rereading it or quitting Vim.
def RestoreEditor()
  var tree = win_getid()
  var saved = get(w:, 'simpletree_editor', {})
  unlet! w:simpletree_editor
  var active = ActivePath()
  var alternate = bufnr('#')
  var target = 0
  var last = -1
  for info in getbufinfo({buflisted: 1})
    if !empty(getbufvar(info.bufnr, '&buftype')) || IsForeignName(info.name)
        || (!info.loaded && !filereadable(info.name))
      continue
    endif
    if info.bufnr == get(saved, 'buf', -1)
      target = info.bufnr
      break
    endif
    if info.lastused > last || (info.lastused == last
        && (empty(active) ? info.bufnr == alternate : info.name ==# active))
      target = info.bufnr
      last = info.lastused
    endif
  endfor
  setlocal nowinfixwidth statusline<
  execute target > 0 ? 'buffer ' .. target : 'enew'
  if target == get(saved, 'buf', -1) && win_getid() == tree && bufnr() == target
      && b:changedtick == saved.tick && get(g:, 'jvide_terminal_views', true)
    # The sidebar started as a split and may retain an older wrap setting.
    if &wrap != !!saved.wrap
      &l:wrap = saved.wrap
    endif
    winrestview(saved.view)
  endif
enddef

# 只关掉当前 tabpage 的那个窗口;别的 tab 还开着时会话继续。从一个没有树的
# tab 调用 :SimpleTreeClose 仍然是"全部关掉",保持命令原来的语义。
# 最后一个窗口关闭时 bufhidden=wipe 会触发 OnBufWipe(),会话在那里结束。
export def Close()
  var here = TreeWin()
  if TerminalUI() && here == win_getid() && winnr('$') == 1 && tabpagenr('$') == 1
    RestoreEditor()
    return
  endif
  for winid in (here != 0 ? [here] : TreeWindows())
    try
      call win_execute(winid, 'close')
    catch
    endtry
  endfor
  PruneTabs()
  if empty(s_tabs)
    EndFrontendSession()
    s_bufnr = -1
  endif
  s_winid = 0
enddef

export def Stop()
  BStop()
enddef

export def DebugStatus()
  echo '[SimpleTree] status:'
  echo '  win_valid: ' .. (WinValid() ? 'yes' : 'no')
  echo '  buf_valid: ' .. (BufValid() ? 'yes' : 'no')
  echo '  root: ' .. s_root
  echo '  root_locked: ' .. (s_root_locked ? 'yes' : 'no')
  echo '  active_path: ' .. ActivePath()
  var active_line = 0
  if ActivePath() !=# ''
    for i in range(len(s_line_index))
      if PathEq(get(s_line_index[i], 'path', ''), ActivePath())
        active_line = i + 1
        break
      endif
    endfor
  endif
  echo '  active_line: ' .. active_line
  echo '  target_winid: ' .. TargetWindow()
  echo '  backend_running: ' .. (BIsRunning() ? 'yes' : 'no')
  echo '  pending: ' .. string(items(s_pending))
  echo '  loading: ' .. string(keys(s_loading))
  echo '  scan_errors: ' .. string(s_scan_errors)
  echo '  cache_keys: ' .. string(keys(s_cache))
  var render_stats = RenderStatsSnapshot()
  echo printf('  render: count=%d last=%.2fms max=%.2fms avg=%.2fms visible=%d changed=%d',
    render_stats.renders, render_stats.last_ms, render_stats.max_ms,
    render_stats.avg_ms, render_stats.visible_lines, render_stats.last_changed_lines)
  echo printf('  subtree_cache: entries=%d hit=%d miss=%d hit-rate=%.1f%% invalidations=%d',
    render_stats.cache_entries, render_stats.cache_hits, render_stats.cache_misses,
    render_stats.cache_hit_percent, render_stats.invalidations)
  Log('DebugStatus logged', 'MoreMsg')
enddef


export def Stats(reset: bool = false)
  if reset
    ResetRenderStats()
    echom '[SimpleTree] render statistics reset'
    return
  endif
  var stats = RenderStatsSnapshot()
  echohl Title
  echom '[SimpleTree] render statistics'
  echohl None
  echom printf('  renders=%d last=%.2fms max=%.2fms avg=%.2fms visible=%d',
    stats.renders, stats.last_ms, stats.max_ms, stats.avg_ms, stats.visible_lines)
  echom printf('  buffer changed=%d last / %d total; successful API writes=%d',
    stats.last_changed_lines, stats.total_changed_lines, stats.buffer_writes)
  echom printf('  subtree cache entries=%d hit=%d miss=%d hit-rate=%.1f%%',
    stats.cache_entries, stats.cache_hits, stats.cache_misses, stats.cache_hit_percent)
  echom printf('  epoch=%d invalidations=%d discarded-subtrees=%d',
    stats.epoch, stats.invalidations, stats.invalidated_subtrees)
enddef


# 同时检查服务本身和共用的 Rust 入口。
def BackendFreshness(backend: string): dict<any>
  var result = {known: false, stale: false, binary_time: 0, source_time: 0, newest: ''}
  if backend ==# '' || !filereadable(backend)
    return result
  endif
  var binary_time = getftime(backend)
  if binary_time < 0
    return result
  endif
  var sources = jvide#daemon#Sources('simpletree')
  if empty(sources)
    return result
  endif
  var newest = ''
  var source_time = 0
  for path in sources
    var mtime = getftime(path)
    if mtime > source_time
      source_time = mtime
      newest = path
    endif
  endfor
  result.known = true
  result.binary_time = binary_time
  result.source_time = source_time
  result.newest = stridx(newest, PLUGIN_ROOT .. '/') == 0
    ? strpart(newest, len(PLUGIN_ROOT) + 1)
    : newest
  result.stale = source_time > binary_time
  return result
enddef

def HealthItem(ok: bool, label: string, detail: string = '')
  echohl ok ? 'MoreMsg' : 'ErrorMsg'
  echom printf('  %s %s%s', ok ? '[ok]' : '[!!]', label,
    detail ==# '' ? '' : ': ' .. detail)
  echohl None
enddef

export def Restart()
  SetupCore()
  ClearBackendCallbacks()
  ResetBackendSessionState()
  if simpletree#core#Restart()
    echom '[SimpleTree] backend restarted'
  endif
enddef

export def ShowLog()
  simpletree#core#ShowLog()
enddef

export def Health()
  echohl Title
  echom '[SimpleTree] health check'
  echohl None

  var vim_ok = v:version >= 900
  var float_ok = has('float')
  var async_ok = has('job') && has('channel')
    && exists('*job_start') && exists('*ch_sendraw') && exists('*json_decode')
  var backend = BFindBackend()
  var backend_ok = backend !=# '' && executable(backend)
  HealthItem(vim_ok, 'Vim 9+', printf('v%d.%02d', v:version / 100, v:version % 100))
  HealthItem(async_ok, 'async job/channel/json support')
  HealthItem(float_ok, 'floating-point support')
  HealthItem(backend_ok, 'jvide-daemon', backend_ok ? backend : 'run :JVideBuild or set g:simpletree_daemon_path')
  var fresh = backend_ok ? BackendFreshness(backend) : {known: false, stale: false}
  var build_ok = !get(fresh, 'stale', false)
  if backend_ok
    if !get(fresh, 'known', false)
      echom '  [--] backend build: cannot compare (no Rust sources beside the plugin)'
    else
      HealthItem(build_ok, 'backend build',
        fresh.stale
          ? printf('binary built %s but %s changed %s — run :JVideBuild, then restart Vim',
              strftime('%Y-%m-%d %H:%M', fresh.binary_time),
              fresh.newest,
              strftime('%Y-%m-%d %H:%M', fresh.source_time))
          : (fresh.binary_time == fresh.source_time
            ? 'as new as the Rust sources (' .. strftime('%Y-%m-%d %H:%M', fresh.binary_time) .. ')'
            : 'newer than the Rust sources (' .. strftime('%Y-%m-%d %H:%M', fresh.binary_time) .. ')'))
    endif
  endif
  var page = get(g:, 'simpletree_page', 200)
  HealthItem(type(page) == v:t_number && page >= 1 && page <= 1000,
    'page size', string(page))
  var width = get(g:, 'simpletree_width', 45)
  HealthItem(type(width) == v:t_number && width >= 10 && width <= 500,
    'tree width', string(width))
  var configured_sort = get(g:, 'simpletree_sort', 'name')
  HealthItem(type(configured_sort) == v:t_string
      && index(SORT_MODES, tolower(trim(configured_sort))) >= 0,
    'sort mode', string(configured_sort))

  var trash = TrashCommand('/tmp/simpletree-health-check')
  var trash_detail = !ConfFlag('simpletree_use_trash', true)
    ? 'disabled'
    : (len(trash) > 0 ? trash[0] : 'no provider; deletes require permanent-delete confirmation')
  echom '  [--] trash: ' .. trash_detail

  var clipboard = !ConfFlag('simpletree_use_system_clipboard', true) ? 'disabled' : ''
  if clipboard ==# '' && has('clipboard')
    clipboard = 'Vim + register'
  endif
  if clipboard ==# ''
    for command in ClipboardProviders()
      if executable(command[0])
        clipboard = command[0]
        break
      endif
    endfor
  endif
  echom '  [--] system clipboard: ' .. (clipboard ==# '' ? 'no provider; unnamed register still works' : clipboard)

  var caps_detail = 'not connected yet; open the tree first'
  if len(s_backend_caps) > 0
    caps_detail = 'protocol v' .. s_backend_protocol .. ': ' .. join(sort(keys(s_backend_caps)), ', ')
  endif
  echom '  [--] backend capabilities: ' .. caps_detail
  for line in simpletree#core#HealthLines()
    echom '  ' .. line
  endfor
  # git 状态过去是从能力位推断出 "active" 的，即使每一次查询都失败。
  # 现在报的是最近一次查询的真实结果。
  var git_detail = ''
  if !ConfFlag('simpletree_git_status', true)
    git_detail = 'disabled'
  elseif !s_root_opts.git
    git_detail = 'disabled for this root by its provider (ExternalSetRoot opts)'
  elseif !executable('git')
    git_detail = 'no git executable on $PATH'
  elseif !HasCap('git-status')
    git_detail = len(s_backend_caps) > 0
      ? 'backend does not advertise the git-status capability'
      : 'not connected yet; open the tree first'
  elseif s_git_last_error !=# ''
    git_detail = 'last query failed: ' .. s_git_last_error
  elseif s_git_last_ok > 0
    # 一个根下可能有多个仓库；只报最后一个会让"标记为什么不全"变得无法诊断。
    var source = len(s_git_repo_roots) > 1
      ? printf('%d repos (%s)', len(s_git_repo_roots), join(s_git_repo_roots[0 : 2], ', '))
      : (s_git_repo_root ==# '' ? '(unknown repo)' : s_git_repo_root)
    git_detail = printf('%d entr%s from %s, last updated %s',
      len(s_git_status), len(s_git_status) == 1 ? 'y' : 'ies',
      source, strftime('%H:%M:%S', s_git_last_ok))
  else
    git_detail = 'capability present, no reply yet'
  endif
  echom '  [--] git status: ' .. git_detail
  echom '  [--] fs watch: ' .. (!ConfFlag('simpletree_use_watcher', true)
    ? 'disabled (mtime polling)'
    : (!s_root_opts.watch
      ? 'disabled for this root by its provider (mtime polling)'
      : (HasCap('watch') ? ('active, ' .. len(s_watched) .. ' dir(s)') : 'waiting for backend capability (mtime polling)')))

  var state_detail = ''
  if !StatePersistEnabled()
    state_detail = 'disabled'
  else
    LoadSessionState()
    var roots: dict<any> = get(s_session_state, 'roots', {})
    var restored = s_root ==# '' ? -1 : len(get(get(roots, s_root, {}), 'expanded', []))
    state_detail = printf('%d root(s) in %s%s', len(roots),
      fnamemodify(StateFile(), ':~'),
      restored < 0 ? '' : printf('; %d dir(s) for this root', restored))
  endif
  echom '  [--] session state: ' .. state_detail

  # 上下文：这个会话此刻到底在做什么。"为什么没反应" 的答案通常在这三行里。
  echom '  [--] session: ' .. (s_open
    ? printf('open, root %s, %d tree window(s)', s_root, len(TreeWindows()))
    : 'closed')
  echom printf('  [--] requests: %d pending scan(s), %d in-flight callback(s), %d cached dir(s)',
    len(s_pending), len(s_bcbs), len(s_cache))
  if !empty(s_scan_errors)
    var failed = sort(keys(s_scan_errors))
    echom printf('  [--] scan errors: %d director%s, e.g. %s: %s',
      len(failed), len(failed) == 1 ? 'y' : 'ies',
      failed[0], s_scan_errors[failed[0]])
  endif

  if vim_ok && async_ok && float_ok && backend_ok && build_ok
    echohl MoreMsg | echom '[SimpleTree] ready' | echohl None
  else
    echohl ErrorMsg | echom '[SimpleTree] not ready; resolve the [!!] item(s) above' | echohl None
  endif
enddef

# 仅更新缓冲区状态等轻量装饰，不触发目录扫描。
export def UpdateDecorations()
  if !WinValid() || &buftype !=# ''
    return
  endif
  var path = expand('%:p')
  if path ==# ''
    return
  endif
  path = NormPath(path)
  var modified = !!&modified
  if get(s_modified_paths, path, v:false) == modified
    return
  endif
  if modified
    s_modified_paths[path] = true
    BumpRenderEpoch()
  elseif has_key(s_modified_paths, path)
    call remove(s_modified_paths, path)
    BumpRenderEpoch()
    # modified -> saved 意味着磁盘内容变化；无 watch 时也让 git 装饰跟上。
    GitStatusRefresh()
  endif
  ScheduleRender()
enddef

# 打开树时把当前已修改的 buffer 一次性装载进 path 字典，之后全事件驱动。
def SeedModifiedPaths()
  s_modified_paths = {}
  BumpRenderEpoch()
  for info in getbufinfo({bufmodified: 1})
    if get(info, 'name', '') !=# ''
      s_modified_paths[NormPath(info.name)] = true
      BumpRenderEpoch()
    endif
  endfor
enddef

# 缓冲区名带 URL 方案（remote:///srv/app、fugitive://…）：本地文件系统里没有
# 这个路径，NormPath()/fnamemodify() 也会原样放过它。
def IsForeignName(name: string): bool
  return name =~# '^\a\+://'
enddef

# 外部方案名去掉方案前缀之后的路径：remote:///srv/app/x -> /srv/app/x。
def ForeignPath(name: string): string
  return substitute(name, '^\a\+://', '', '')
enddef

# 外部方案名映射回本地路径。SimpleRemote 的投影模式（sshfs / docker-bind /
# local-map）把远端根挂到 local_root 下，g:SimpleRemoteLocalPath() 给出对应的
# 本地路径；虚拟模式或未连接时返回 ''。
def ForeignLocalPath(name: string): string
  if exists('*g:SimpleRemoteLocalPath') != 1
    return ''
  endif
  var local: any = ''
  try
    local = g:SimpleRemoteLocalPath(ForeignPath(name))
  catch
    local = ''
  endtry
  if type(local) != v:t_string || local ==# ''
    return ''
  endif
  return (filereadable(local) || isdirectory(local)) ? fnamemodify(local, ':p') : ''
enddef

# 按完整名字找缓冲区号；bufnr({name}) 把参数当模式用，URL 里的字符会干扰。
def BufnrByName(name: string): number
  for info in getbufinfo()
    if get(info, 'name', '') ==# name
      return info.bufnr
    endif
  endfor
  return 0
enddef

# 缓冲区名对应的本地文件路径：普通名字取绝对路径；外部方案名走投影映射，
# 映射不到本地则返回 ''。
def LocalPathForBufname(name: string): string
  if name ==# ''
    return ''
  endif
  return IsForeignName(name) ? ForeignLocalPath(name) : fnamemodify(name, ':p')
enddef

def RevealInputPath(path: string): string
  var candidate = path
  if candidate !=# '' && candidate[0] ==# '~'
    candidate = expand(candidate)
  endif
  # 外部方案（remote:///…）已经是绝对的：既不能拼到根下面，也不能 NormPath。
  if IsForeignName(candidate)
    return candidate
  endif
  var absolute = candidate =~# '^/'
    || ((has('win32') || has('win64') || has('win32unix'))
      && (candidate =~? '^[A-Za-z]:[/\\]' || candidate =~# '^\\\\'))
  # Command-line relative paths deliberately follow the tree workspace, not
  # :pwd/:lcd, so the same command means the same thing from every split.
  return NormPath(absolute ? candidate : PathJoin(s_root, candidate))
enddef

def RevealCompletionLead(arglead: string): string
  # customlist candidates are fnameescape()'d so paths with spaces survive
  # command-line insertion. Undo those escapes before filesystem inspection.
  if has('win32') || has('win64') || has('win32unix')
    return substitute(arglead, '\\ ', ' ', 'g')->substitute('\\', '/', 'g')
  endif
  return substitute(arglead, '\\\(.\)', '\1', 'g')
enddef

export def CompleteReveal(arglead: string, _cmdline: string,
    _cursorpos: number): list<string>
  if !s_open || s_root ==# ''
    return []
  endif

  var lead = RevealCompletionLead(arglead)
  if lead !=# '' && lead[0] ==# '~'
    lead = expand(lead)
  endif
  var absolute = lead =~# '^/'
    || ((has('win32') || has('win64') || has('win32unix'))
      && (lead =~? '^[A-Za-z]:[/\\]' || lead =~# '^\\\\'))

  # Completing the already typed workspace root does not require enumerating
  # its outside parent. All other parents must pass the same ancestor-by-
  # ancestor boundary used by Reveal before readdir() can traverse them.
  var trailing_separator = (has('win32') || has('win64') || has('win32unix'))
    ? lead =~# '[/\\]$'
    : lead =~# '/$'
  if absolute && !trailing_separator && PathEq(lead, s_root)
      && RevealPathIsContained(lead)
      && isdirectory(s_root)
    return [fnameescape(RStripSlash(lead) .. '/')]
  endif

  var slash = strridx(lead, '/')
  var parent_fragment = slash >= 0 ? strpart(lead, 0, slash) : ''
  if absolute && slash == 0
    parent_fragment = '/'
  endif
  if parent_fragment =~? '^[A-Za-z]:$'
    parent_fragment ..= '/'
  endif
  var prefix = strpart(lead, slash + 1)
  var display_prefix = slash >= 0 ? strpart(lead, 0, slash + 1) : ''
  var parent = absolute
    ? NormPath(parent_fragment)
    : NormPath(PathJoin(s_root, parent_fragment))
  if !RevealPathIsContained(parent) || !isdirectory(parent)
    return []
  endif

  var names: list<string>
  try
    names = readdir(parent)
  catch
    return []
  endtry
  names->sort((left, right) => StringCmp(left, right))

  var matches: list<string> = []
  var ignore_case = &fileignorecase
    || has('win32') || has('win64') || has('win32unix')
  var wanted = ignore_case ? tolower(prefix) : prefix
  for name in names
    var comparable = ignore_case ? tolower(name) : name
    if stridx(comparable, wanted) != 0
      continue
    endif
    var candidate = NormPath(PathJoin(parent, name))
    if !RevealPathIsContained(candidate)
      continue
    endif
    var display = display_prefix .. name
    if isdirectory(candidate)
      display ..= '/'
    endif
    matches->add(fnameescape(display))
  endfor
  return matches
enddef

export def OnRevealCommand(path: string = '')
  # <q-args> gives this boundary the exact command text. Decode the single
  # fnameescape() layer emitted by CompleteReveal, then keep OnRevealActive()
  # as the already-decoded programmatic API.
  OnRevealActive(RevealCompletionLead(path))
enddef

# 不带参数的 reveal 要看的"活动缓冲区"：从文件窗口执行 :SimpleTreeReveal 时是
# 当前缓冲区，从树里按 f 时是最近使用的编辑窗口。返回 {bufnr, winid, name}，
# 没有则 {}。
def RevealSubjectBuffer(): dict<any>
  var winid = win_getid()
  if winid == s_winid || bufnr('%') == s_bufnr || !IsTargetBuftype(&buftype)
    winid = TargetWindow()
  endif
  if winid == 0
    return {}
  endif
  var bnr = winbufnr(winid)
  if bnr <= 0
    return {}
  endif
  return {bufnr: bnr, winid: winid, name: bufname(bnr)}
enddef

# 目标是外部方案缓冲区（remote:///…）。投影模式下映射回本地路径就照常定位；
# 映射不到（虚拟模式）就把它交给提供方：User SimpleTreeRevealForeign，载荷
# {name, path, bufnr, winid}。这里不报错——树里没有这个文件不是错误。
# 返回值是"这个名字已经有人接手了"：false 表示既映射不回本地、也没有提供方能
# 处理，调用方应当退回原来的行为（reveal 最近打开的那个本地文件）。
def RevealForeign(name: string, bnr: number, winid: number): bool
  var local = ForeignLocalPath(name)
  if local !=# ''
    RevealLocalTarget(local, false)
    return true
  endif
  if s_reveal_foreign_depth > 0
    # 监听方在处理事件时又调回了 :SimpleTreeReveal（例如按当前缓冲区判断
    # 而当前缓冲区是树本身）；再发一遍只会无限递归。外层那次事件已经发出去
    # 了，嵌套的这次就当没人接手，让它去走本地回退。
    return false
  endif
  if !exists('#User#SimpleTreeRevealForeign')
    return false
  endif
  s_reveal_foreign_depth += 1
  try
    EmitRevealForeign(name, bnr, winid)
  finally
    s_reveal_foreign_depth -= 1
  endtry
  return true
enddef

# 事件在那个外部缓冲区自己的窗口里触发（知道是哪个窗口的时候）：提供方通常
# 就是照着"当前缓冲区"决定要打开什么的，而按 f 时当前窗口是树，光有载荷不够。
# 切换不带 autocmd，事件返回后若监听方没有自己换窗口（窗口还在、缓冲区还是
# 原来那个），就切回按键的那个窗口——按 f 的人留在树里。
def EmitRevealForeign(name: string, bnr: number, winid: number)
  var origin = win_getid()
  var switched = winid != 0 && winid != origin && win_id2win(winid) > 0
  if switched
    noautocmd call win_gotoid(winid)
  endif
  try
    Emit('RevealForeign', {name: name, path: ForeignPath(name), bufnr: bnr, winid: winid})
  finally
    if switched && win_getid() == winid && winbufnr(winid) == bnr
        && win_id2win(origin) > 0
      noautocmd call win_gotoid(origin)
    endif
  endtry
enddef

def RevealLocalTarget(target: string, explicit: bool, from_editor: bool = false)
  if target ==# '' || !PathExists(target)
    if explicit
      echo '[SimpleTree] reveal target does not exist: ' .. target
    else
      echo '[SimpleTree] no active file to reveal'
    endif
    return
  endif

  # Both the spelling and its resolved filesystem identity must stay below
  # the workspace. An in-root symlink is revealable only when its target is
  # also in-root; an intermediate symlink cannot turn a relative path into an
  # external scan.
  if !RevealPathIsContained(target)
    if explicit
      echo '[SimpleTree] reveal target is outside the workspace root: ' .. target
    else
      echo '[SimpleTree] active file is outside the workspace root'
    endif
    return
  endif
  if from_editor
    t:simpletree_active_path = target
  endif
  RevealPath(target)
enddef

export def OnRevealActive(path: string = '')
  if !s_open || s_root ==# '' || !WinValid()
    echo '[SimpleTree] open the tree before revealing a path'
    return
  endif

  var explicit = path !=# ''
  var target = explicit ? RevealInputPath(path) : ActivePath()
  if explicit && IsForeignName(target)
    # 名字给的是外部方案：缓冲区可能已经打开着，把它和它的窗口一起交出去。
    var bnr = BufnrByName(target)
    if !RevealForeign(target, bnr, bnr > 0 ? max([bufwinid(bnr), 0]) : 0)
      echo '[SimpleTree] no local file to reveal for ' .. target
    endif
    return
  endif
  if !explicit
    # 活动缓冲区是外部方案（remote:// 虚拟文件）时先于 ActivePath() 尝试：
    # 后者只由本地文件更新，此刻指向的是用户更早编辑过的某个本地文件。只是
    # "先试"而不是"取代"——真有人接得住才算数，见下面的回退。
    var subject = RevealSubjectBuffer()
    if !empty(subject) && IsForeignName(subject.name)
      if RevealForeign(subject.name, subject.bufnr, subject.winid)
        return
      endif
      # 没人接手：既没有 g:SimpleRemoteLocalPath 能把它映射回本地，也没有注册
      # User SimpleTreeRevealForeign 的提供方。这时把优先权还给 ActivePath()
      # ——fugitive 的索引缓冲区之类的 acwrite 窗口只是碰巧是最近的编辑窗口，
      # 不该让 f 对着一个本来能用的活动文件失灵（这也是引入外部方案支持之前
      # 的行为）。实在也没有本地文件可退，才说明是哪个名字定位不了。
      if target ==# '' || !PathExists(target)
        echo '[SimpleTree] no local file to reveal for ' .. subject.name
        return
      endif
    elseif TerminalUI() && !empty(subject) && empty(getbufvar(subject.bufnr, '&buftype'))
        && filereadable(subject.name)
      # Explicit reveal follows the chosen editor even when auto-follow
      # has left the tree on a different file. Keep the root guard above.
      RevealLocalTarget(NormPath(subject.name), false, true)
      return
    elseif target ==# '' && !empty(subject) && subject.name !=# ''
      target = NormPath(subject.name)
    endif
  endif
  RevealLocalTarget(target, explicit)
enddef

def UsePreviewPopup(): bool
  return TerminalUI() && !has('gui_running') && has('popupwin')
    && exists('*g:VimrcShowTextPreview') && ConfFlag('simpletree_popup_preview', true)
enddef

def PreviewPosition(path: string): list<number>
  var target = TargetWindow()
  var visible = VisibleEditor(CandidateWindows(), target, path)
  if visible > 0
    return getcurpos(visible)[1 : 2]
  endif
  if target > 0 && exists('*g:VimrcSavedBufferView')
    for info in getbufinfo({bufloaded: 1})
      if info.name ==# path
        var view = g:VimrcSavedBufferView(target, info.bufnr)
        if !empty(view)
          return [view.lnum, view.col + 1]
        endif
        break
      endif
    endfor
  endif
  return [1, 1]
enddef

# Use the filtered tree order. Check only the varying part of sibling
# names here. The snapshot reader validates the full and resolved paths.
# Defer filesystem checks to the small set of candidates we actually try.
def PreviewPeers(node: dict<any>): list<string>
  var files: list<string> = []
  var parent = fnamemodify(node.path, ':h')
  var filter_names = exists('*g:VimrcTerminalPath')
  for entry in s_line_index
    if !IsActionableNode(entry) || entry.is_dir || entry.depth != node.depth
        || fnamemodify(entry.path, ':h') !=# parent
        || (filter_names && !g:VimrcTerminalPath('/' .. entry.name))
      continue
    endif
    add(files, entry.path)
  endfor
  return files
enddef

def PreviewTarget(path: string): string
  try
    return resolve(path)
  catch
    # A newly created symlink cycle must not escape the popup filter.
    return ''
  endtry
enddef

def PreviewCurrent(origin: dict<any>): bool
  # A filesystem event can replace the row or retarget a symlink while
  # the popup has focus. Never navigate using the previous line number.
  if win_getid() != origin.tree || origin.tree != TreeWin() || s_session_generation != origin.session
      || s_root !=# origin.root || ExternalSelectedPath() !=# origin.path
      || PreviewTarget(origin.path) !=# origin.resolved || getftype(origin.resolved) !=# 'file'
    echo '[SimpleTree] 文件或选中项已变化，请重新预览'
    return false
  endif
  return true
enddef

def AcceptPreview(origin: dict<any>, split: string = '', Place: func = null_function)
  if !PreviewCurrent(origin)
    return
  endif
  try
    OpenFile(origin.path, index(['vsplit', 'split', 'tabedit'], split) >= 0 ? split : 'edit', Place)
  catch /^Vim\%((\a\+)\)\=:E36:/
    # OpenFile focuses the destination before attempting the split.
    if origin.tree == TreeWin()
      win_gotoid(origin.tree)
    endif
    echo '[SimpleTree] 没有足够空间分屏'
  catch
    echohl WarningMsg | echomsg '[SimpleTree] ' .. v:exception | echohl None
  endtry
enddef

def ShowTreePreview(path: string, files: list<string>, previous: number = 0): number
  var origin = {tree: win_getid(), session: s_session_generation, root: s_root,
    path: path, resolved: PreviewTarget(path), render: s_line_index_gen}
  var position = PreviewPosition(path)
  var Accept = function(AcceptPreview, [origin])
  var at = index(files, path)
  if at < 0 || len(files) < 2
    return g:VimrcShowTextPreview(path, position[0], position[1], Accept, '目录树')
  endif
  var browse = {at: at + 1, count: len(files), previous: previous, quiet: previous > 0,
    Move: function(BrowsePreview, [origin, files])}
  return g:VimrcShowTextPreview(path, position[0], position[1], Accept, '目录树', browse)
enddef

def BrowsePreview(origin: dict<any>, peers: list<string>, id: number, delta: number)
  if !getwinvar(id, 'vimrc_text_preview', false) || !PreviewCurrent(origin)
    return
  endif
  var files = origin.render == s_line_index_gen ? peers : PreviewPeers(CursorNode())
  var at = index(files, origin.path)
  if at < 0 || len(files) < 2
    echo '[SimpleTree] 当前目录没有其他可预览文件'
    return
  endif
  # Bound both metadata checks and content reads, even if every sibling
  # disappeared after the last scan or the directory is full of assets.
  for step in range(1, min([len(files) - 1, 4]))
    var path = files[(at + step * delta + len(files)) % len(files)]
    var row = PathLine(path)
    if row <= 0 || get(s_line_index[row - 1], 'path', '') !=# path
        || getftype(path) !=# 'file' || !filereadable(path)
      continue
    endif
    var next = ShowTreePreview(path, files, id)
    if next > 0
      if !PreviewCurrent(origin) || get(get(s_line_index, row - 1, {}), 'path', '') !=# path
        popup_close(next)
        return
      endif
      # Vim's popup 'moved' columns are zero-based. Re-anchor after
      # validating the snapshot, so a failed preview never moves the tree.
      cursor(row, 1)
      popup_setoptions(next, {moved: [row, 0, col('$')]})
      popup_close(id)
      redrawstatus
      return
    endif
  endfor
  echo '[SimpleTree] 相邻文件无法预览'
enddef

export def OnPreview()
  var node = CursorNode()
  if !IsActionableNode(node) || node.is_dir
    return
  endif
  if UsePreviewPopup() && win_getid() == TreeWin()
    ClosePath()
    ShowTreePreview(node.path, PreviewPeers(node))
    return
  endif
  var target_win = ResolveTargetWindow()
  if target_win < 0
    return
  endif
  if target_win > 0
    try
      call win_execute(target_win, 'silent pedit ' .. fnameescape(node.path))
    catch
      return
    endtry
  else
    if !!get(g:, 'simpletree_split_force_right', 1)
      execute 'belowright vsplit'
    else
      execute 'vsplit'
    endif
    execute 'edit ' .. fnameescape(node.path)
    t:simpletree_target_winid = win_getid()
    if WinValid()
      call win_gotoid(s_winid)
    endif
  endif
  t:simpletree_active_path = AbsPath(node.path)
  UpdateActiveHighlight()
enddef

export def OnOpenVSplit()
  var node = CursorNode()
  if !IsActionableNode(node) || node.is_dir
    return
  endif
  var target_win = ResolveTargetWindow()
  if target_win < 0
    return
  endif
  if target_win > 0
    call win_gotoid(target_win)
  endif
  if !!get(g:, 'simpletree_split_force_right', 1)
    execute 'belowright vsplit'
  else
    execute 'vsplit'
  endif
  execute 'edit ' .. fnameescape(node.path)
  t:simpletree_target_winid = win_getid()
  t:simpletree_active_path = AbsPath(node.path)
  if !get(g:, 'simpletree_keep_focus', 1) && WinValid()
    call win_gotoid(s_winid)
  endif
enddef

export def OnOpenSplit()
  var node = CursorNode()
  if !IsActionableNode(node) || node.is_dir
    return
  endif

  var keep_in_file = !!get(g:, 'simpletree_keep_focus', 1)

  var target_win = ResolveTargetWindow()
  if target_win < 0
    return
  endif

  if target_win != 0
    # 在目标窗口里做水平分屏，不影响树窗口
    call win_gotoid(target_win)
    if !!get(g:, 'simpletree_split_below', 1) || &splitbelow
      execute 'belowright split'
    else
      execute 'split'
    endif
    execute 'edit ' .. fnameescape(node.path)
  else
    # 无候选窗口：在右侧新建一个垂直分屏并直接在其中打开（不拆树窗口）
    if !!get(g:, 'simpletree_split_force_right', 1)
      execute 'belowright vsplit'
    else
      execute 'vsplit'
    endif
    execute 'edit ' .. fnameescape(node.path)
  endif
  t:simpletree_target_winid = win_getid()
  t:simpletree_active_path = AbsPath(node.path)

  if !keep_in_file && WinValid()
    call win_gotoid(s_winid)
  endif
enddef

export def GetRoot(): string
  return s_root
enddef

# =============================================================
# Yank / 系统打开 / Tab 打开
# =============================================================
def ClipboardProviders(): list<list<string>>
  if has('mac') || has('macunix')
    return [['pbcopy']]
  endif
  if has('win32') || has('win64')
    return [['clip.exe']]
  endif
  return [
    ['wl-copy'],
    ['xclip', '-selection', 'clipboard'],
    ['xsel', '--clipboard', '--input'],
  ]
enddef

def CopyToSystemClipboard(text: string): bool
  if !ConfFlag('simpletree_use_system_clipboard', true)
    return false
  endif
  if has('clipboard')
    try
      setreg('+', text)
      return true
    catch
    endtry
  endif
  for command in ClipboardProviders()
    if !executable(command[0])
      continue
    endif
    try
      call system(ShellJoin(command), text)
      if v:shell_error == 0
        return true
      endif
    catch
    endtry
  endfor
  return false
enddef

def CopyText(text: string): bool
  if exists('*simpleclipboard#CopyText') == 1
    try
      return simpleclipboard#CopyText(text)
    catch
      Log('SimpleClipboard copy failed: ' .. v:exception, 'WarningMsg')
    endtry
  endif
  setreg('"', text)
  return CopyToSystemClipboard(text)
enddef

# Import paths only. Never jump, load a buffer or change the workspace to
# satisfy an entry. A file may have thousands of matching lines in the list.
def ResultFiles(location: bool, limit: number = 0): dict<bool>
  var seen: dict<bool> = {}
  var parents: dict<bool> = {}
  var paths: dict<bool> = {}
  for row in (location ? getloclist(0) : getqflist())
    var buf = row.bufnr
    if !row.valid || buf <= 0 || has_key(seen, buf)
      continue
    endif
    seen[buf] = true
    var path = get(get(getbufinfo(buf), 0, {}), 'name', '')
    if path ==# '' || getbufvar(buf, '&buftype') !=# '' || path =~# '^\a\+://'
      continue
    endif
    path = NormPath(path)
    # Resolve each parent chain once. Exclude symlink leaves explicitly:
    # subsequent mark operations apply to the filesystem node itself.
    var parent = fnamemodify(path, ':h')
    if !has_key(parents, parent)
      parents[parent] = RevealPathIsContained(parent)
    endif
    if parents[parent] && getftype(path) ==# 'file' && filereadable(path)
      paths[path] = true
      if limit > 0 && len(paths) > limit
        break
      endif
    endif
  endfor
  return paths
enddef

# Git's existing decorations are directory aggregates and cannot distinguish a
# partly staged file. Ask for one fresh snapshot without locking the index.
def LocalGitTree(buf: number): bool
  return s_root_opts.git && empty(get(g:, 'simpleremote_workspace', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && get(g:, 'simpleremote_status', '') !~# '^connecting '
    && bufname(buf) !~# '^\a[[:alnum:]+.-]*://'
    && empty(getbufvar(buf, 'simpleremote_workspace_id', 0))
    && empty(getbufvar(buf, 'simpleremote_path', ''))
    && empty(getbufvar(buf, 'vimrc_remote', {}))
    && empty(getbufvar(buf, 'vimrc_remote_read', {}))
    && empty(getbufvar(buf, 'vimrc_remote_deferred', {}))
enddef

def CancelGitFilter()
  if empty(s_git_filter)
    return
  endif
  var old = s_git_filter
  s_git_filter = {}
  if old.timer >= 0
    timer_stop(old.timer)
  endif
  if type(old.job) == v:t_job && job_status(old.job) ==# 'run'
    job_stop(old.job, 'kill')
  endif
enddef

# A connect/disconnect round trip can restore the same global values while
# an old process is still draining its stdout.
augroup SimpleTreeGitFilter
  autocmd!
  autocmd User SimpleRemoteConnecting,SimpleRemoteConnected,SimpleRemoteWorkspaceChanged,SimpleRemoteDisconnected CancelGitFilter()
augroup END

def GitFilterLine(request: dict<any>, line: string)
  if request isnot s_git_filter
    return
  endif
  request.bytes += strlen(line) + 1
  if request.bytes > 4 * 1024 * 1024
    CancelGitFilter()
    echo '[SimpleTree] Git output exceeded 4 MiB. Narrow the tree root'
    return
  endif
  # --short, --no-renames and core.quotePath=false give exactly one name
  # per line. Git still C-quotes special characters and literal backslashes.
  if strlen(line) < 4 || strpart(line, 2, 1) !=# ' '
      || (request.staged && line !~# '^[AMT][ MT] ')
    return
  endif
  var name = strpart(line, 3)
  if name[0] ==# '"'
    try
      name = json_decode(name)
    catch
      return
    endtry
  endif
  if empty(name) || name =~# '[[:cntrl:]]' || name =~# '^/\|\%(^\|/\)\.\.\=\%(/\|$\)'
    return
  endif
  var path = PathJoin(request.root, name)
  if getftype(path) !=# 'file' || !filereadable(path)
    return
  endif
  request.files[path] = true
  if len(request.files) > request.limit
    CancelGitFilter()
    echo printf('[SimpleTree] more than %d Git files. Narrow the tree root', request.limit)
  endif
enddef

# exit_cb and close_cb may arrive in either order. Never publish a partial
# snapshot or switch a different tab to an old root's results.
def FinishGitFilter(request: dict<any>)
  if request isnot s_git_filter || !request.closed || !has_key(request, 'status')
    return
  endif
  CancelGitFilter()
  if !s_open || s_session_generation != request.generation || s_root !=# request.root
      || TreeWin() != request.tree || win_id2win(request.owner) <= 0
      || winbufnr(request.owner) != request.buf || !LocalGitTree(request.buf)
    return
  endif
  if request.status != 0
    echo '[SimpleTree] Git status failed. Open a local Git worktree'
    return
  endif
  var parents: dict<bool> = {}
  var paths: dict<bool> = {}
  for path in keys(request.files)
    var parent = fnamemodify(path, ':h')
    if !has_key(parents, parent)
      parents[parent] = RevealPathIsContained(parent)
    endif
    if parents[parent] && getftype(path) ==# 'file' && filereadable(path)
      paths[path] = true
    endif
  endfor
  if empty(paths)
    echo '[SimpleTree] no readable Git changes in this tree'
    return
  endif
  ApplyFilter('', request.staged ? 'staged' : 'git', paths)
enddef

export def FilterGit(staged: bool = false)
  if s_root ==# '' || !WinValid()
    echo '[SimpleTree] open the tree in this tab first'
    return
  endif
  CancelGitFilter()
  if !LocalGitTree(bufnr()) || !executable('git') || !has('job') || !has('channel')
    echo '[SimpleTree] requires a local Git tree and Vim jobs'
    return
  endif
  # --short (unlike --porcelain) makes names relative to this directory.
  # Explicitly disable color, branch text and rename pairs even on machines
  # where the user enabled them. Deleted paths have no node in a live tree.
  var argv = ['git', '--no-optional-locks', '-c', 'core.fsmonitor=false',
    '-c', 'core.quotePath=false', '-c', 'color.status=false', '-c', 'status.relativePaths=true',
    '-c', 'status.showStash=false', 'status', '--short', '--no-branch', '--no-renames',
    '--ignore-submodules=all', staged ? '--untracked-files=no' : '--untracked-files=all', '--', '.']
  var request: dict<any> = {tree: s_winid, owner: win_getid(), buf: bufnr(), root: s_root,
    generation: s_session_generation, files: {}, limit: FilterMaxResults(), bytes: 0,
    staged: staged, closed: false, timer: -1, job: v:null}
  s_git_filter = request
  try
    request.job = job_start(argv, {cwd: request.root, in_io: 'null', err_io: 'null',
      out_mode: 'nl',
      out_cb: (_, line) => GitFilterLine(request, line),
      close_cb: (_) => {
        request.closed = true
        FinishGitFilter(request)
      },
      exit_cb: (_, status) => {
        request.status = status
        FinishGitFilter(request)
      }})
    if job_status(request.job) ==# 'fail'
      throw 'Git unavailable'
    endif
    if request is s_git_filter
      request.timer = timer_start(10000, (_) => {
        if request is s_git_filter
          CancelGitFilter()
          echo '[SimpleTree] Git status timed out'
        endif
      })
    endif
  catch
    CancelGitFilter()
    echo '[SimpleTree] cannot start Git status'
  endtry
enddef

export def FilterStaged()
  FilterGit(true)
enddef

export def FilterQuickfix(location: bool = false)
  if s_root ==# '' || !WinValid()
    echo '[SimpleTree] open the tree in this tab first'
    return
  endif
  var limit = FilterMaxResults()
  var paths = ResultFiles(location, limit)
  if empty(paths)
    echo '[SimpleTree] no readable workspace files in result list'
    return
  elseif len(paths) > limit
    echo printf('[SimpleTree] more than %d files. Narrow the result list', limit)
    return
  endif
  ApplyFilter('', location ? 'location' : 'quickfix', paths)
  echo printf('[SimpleTree] %d files in filter, %d marks retained', len(paths), len(s_marked))
enddef

export def MarkQuickfix(location: bool = false)
  if s_root ==# '' || !WinValid()
    echo '[SimpleTree] open the tree in this tab first'
    return
  endif
  var added = 0
  for path in keys(ResultFiles(location))
    if !IsMarked(path) && MarkPath(path)
      added += 1
    endif
  endfor
  if added > 0
    BumpRenderEpoch()
    Render()
  endif
  echo printf('[SimpleTree] %d new marks, %d total', added, len(s_marked))
enddef

# Only finite, ordinary local files. Take text from the exact loaded buffer
# (including hidden unsaved edits) without switching windows or loading files.
const GREP_BYTES = 8 * 1024 * 1024
const GREP_LINES = 200000
const GREP_HITS = 2000

# SimpleMulti consumes all byte ranges on a matching line together. Never
# publish a partial set that looks safe to edit.
def MatchRanges(text: string, query: string, literal: bool, first: number, last: number): dict<any>
  var unsafe = {vimrc_grep: true, truncated: true}
  if strlen(text) > 4096
    return unsafe
  endif
  var spans: list<list<number>> = []
  var at = first
  var stop = last
  while at >= 0
    if stop <= at || len(spans) >= 256
      return unsafe
    endif
    add(spans, [at, stop])
    if literal
      at = stridx(text, query, stop)
      stop = at + strlen(query)
    else
      # The count argument keeps ^ anchored to the original line.
      var hit = matchstrpos(text, query, stop, 1)
      if hit[1] >= 0 && hit[1] < stop
        return unsafe
      endif
      at = hit[1]
      stop = hit[2]
    endif
  endwhile
  return {vimrc_grep: true, line: text, matches: spans}
enddef

def MarkedExcerpt(text: string, at: number): string
  var pos = at == strlen(text) ? strchars(text, true) : charidx(text, at)
  var start = max([0, pos - 24])
  return (start > 0 ? '…' : '') .. strtrans(strcharpart(text, start, 256, true))
enddef

export def GrepMarked(pattern: string = '', literal: bool = false)
  if empty(s_marked) || s_root ==# '' || !WinValid()
    echo '[SimpleTree] mark files in this tab first'
    return
  endif
  var root = s_root
  var generation = s_session_generation
  var prior = getqflist({id: 0, changedtick: 0})
  var query = pattern ==# '' ? input(literal ? 'Find literal: ' : 'Find pattern: ') : pattern
  if query ==# '' || root !=# s_root || generation != s_session_generation || !WinValid()
    return
  endif
  if len(s_marked) > 128
    echo '[SimpleTree] select at most 128 paths for marked search'
    return
  endif
  var loaded: dict<number> = {}
  for info in getbufinfo({bufloaded: 1})
    if info.name !=# '' && info.name !~# '^\a\+://' && getbufvar(info.bufnr, '&buftype') ==# ''
      loaded[ResolvedNormPath(info.name)] = info.bufnr
    endif
  endfor
  var rows: list<dict<any>> = []
  var keep_ranges = has('patch-9.0.1688')
  var remaining = GREP_BYTES
  var left = GREP_LINES
  var skipped = 0
  try
    for path in MarkedPaths()
      if !RevealPathIsContained(path) || getftype(path) !=# 'file' || !filereadable(path)
        skipped += 1
        continue
      endif
      var buf = get(loaded, ResolvedNormPath(path), 0)
      var lines: list<string>
      if buf > 0
        var count = getbufinfo(buf)[0].linecount
        if count > left
          echo '[SimpleTree] marked search exceeds 200000 lines'
          return
        endif
        # Avoid copying an entire oversized buffer before testing its size.
        for start in range(1, count, 256)
          var batch = getbufline(buf, start, start + 255)
          for text in batch
            remaining -= strlen(text) + 1
            if remaining < 0
              echo '[SimpleTree] marked search exceeds 8 MiB'
              return
            endif
          endfor
          extend(lines, batch)
        endfor
      else
        var size = getfsize(path)
        if size < 0 || size > remaining
          echo '[SimpleTree] marked search exceeds 8 MiB'
          return
        endif
        remaining -= size
        lines = readfile(path, '', left + 1)
      endif
      if len(lines) > left
        echo '[SimpleTree] marked search exceeds 200000 lines'
        return
      endif
      left -= len(lines)
      # Vim stores a NUL as an embedded newline in a line string. Reject
      # the entire binary file before publishing any of its apparent hits.
      if match(lines, '\n') >= 0
        skipped += 1
        continue
      endif
      var lnum = 0
      for text in lines
        lnum += 1
        var at = literal ? stridx(text, query) : match(text, query)
        if at < 0
          continue
        endif
        if len(rows) >= GREP_HITS
          echo '[SimpleTree] more than 2000 matching lines; narrow the search'
          return
        endif
        var stop = literal ? at + strlen(query) : matchend(text, query)
        var row: dict<any> = {lnum: lnum, col: at + 1, end_lnum: lnum,
          end_col: stop + 1, text: keep_ranges && strlen(text) <= 4096 ? text : MarkedExcerpt(text, at)}
        if keep_ranges
          row.user_data = MatchRanges(text, query, literal, at, stop)
        endif
        if buf > 0
          row.bufnr = buf
        else
          row.filename = path
        endif
        add(rows, row)
      endfor
    endfor
  catch /^Vim/
    echo '[SimpleTree] search failed: ' .. v:exception
    return
  endtry
  if empty(rows)
    echo printf('[SimpleTree] no matching lines (%d skipped paths)', skipped)
  elseif prior !=# getqflist({id: 0, changedtick: 0})
    echo '[SimpleTree] quickfix changed during search; keeping newer results'
  elseif PushResults('SimpleTree marked: ' .. strtrans(strcharpart(query, 0, 120)), rows)
    echo printf('[SimpleTree] %d matches in quickfix (%d skipped paths)', len(rows), skipped)
  endif
enddef

export def MarkedQuickfix()
  var rows: list<dict<any>> = []
  for path in MarkedPaths()
    if filereadable(path) && getftype(resolve(path)) ==# 'file'
      add(rows, {filename: path, lnum: 1, col: 1, text: fnamemodify(path, ':t')})
    endif
  endfor
  if empty(rows)
    echo '[SimpleTree] No readable files marked'
    return
  endif
  if PushResults('SimpleTree marked files', rows)
    echo printf('[SimpleTree] %d files in quickfix', len(rows))
  endif
enddef

# Passive, literal text only. Wrap before painting so the native Vim layer
# and the PTY agree on every row, including wide or combining characters.
def PathLines(text: string, width: number): list<string>
  var lines: list<string> = []
  var part = ''
  var used = 0
  for ch in split(strtrans(text), '\zs')
    var cells = strdisplaywidth(ch)
    if used + cells > width && !empty(part)
      lines->add(part)
      part = ''
      used = 0
    endif
    part ..= ch
    used += cells
  endfor
  lines->add(part)
  return lines
enddef

def NotifyPathPopup()
  redrawstatus
  if exists('#User#JTermVim9PopupChanged')
    doautocmd <nomodeline> User JTermVim9PopupChanged
  endif
enddef

export def ClosePath()
  if s_path_popup > 0
    popup_close(s_path_popup)
  endif
enddef

export def OnShowPath()
  if s_path_popup > 0
    ClosePath()
    return
  endif
  var node = CursorNode()
  if !IsActionableNode(node) || win_getid() != s_winid
    return
  endif
  if !has('popupwin') || &columns < 12 || &lines < 6
    echo strtrans(node.path)
    return
  endif
  var width = min([96, &columns - 6])
  var lines = PathLines(node.name .. (node.is_dir ? '/' : ''), width)
  var name_rows = len(lines)
  lines->extend(PathLines(fnamemodify(node.path, ':h:~'), width))
  s_path_shown = node.path
  s_path_popup = popup_atcursor(lines, {
    padding: [0, 1, 0, 1], border: [], borderhighlight: ['Title'],
    borderchars: ['─', '│', '─', '│', '┌', '┐', '┘', '└'],
    maxwidth: width, wrap: false, moved: [line('.'), 1, col('$')], highlight: 'Pmenu',
    callback: (id, _) => {
      if id == s_path_popup
        s_path_popup = 0
        s_path_shown = ''
        NotifyPathPopup()
      endif
    },
  })
  if s_path_popup > 0
    var buf = winbufnr(s_path_popup)
    prop_type_add('SimpleTreePathName', {bufnr: buf, highlight: 'Title'})
    for row in range(1, name_rows)
      prop_add(row, 1, {bufnr: buf, type: 'SimpleTreePathName', length: strlen(lines[row - 1])})
    endfor
    setwinvar(s_path_popup, 'jterm_native_popup', 1)
    NotifyPathPopup()
  endif
enddef

export def OnYankPath()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  var name = fnamemodify(node.path, ':t')
  call CopyText(name)
  echo '[SimpleTree] yanked: ' .. name
enddef

export def OnYankAbsPath()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  call CopyText(node.path)
  echo '[SimpleTree] yanked: ' .. node.path
enddef

export def OnSystemOpen()
  var node = CursorNode()
  if !IsActionableNode(node)
    return
  endif
  var command: list<string> = []
  if has('mac') || has('macunix')
    command = ['open', node.path]
  elseif has('unix')
    command = ['xdg-open', node.path]
  elseif has('win32') || has('win64')
    command = ['cmd.exe', '/c', 'start', '', node.path]
  endif
  if len(command) == 0 || !executable(command[0])
    echo '[SimpleTree] system open not supported on this platform'
    return
  endif
  try
    if exists('*job_start')
      call job_start(command, {out_io: 'null', err_io: 'null'})
    else
      call system(ShellJoin(command))
    endif
  catch
    echohl ErrorMsg | echom '[SimpleTree] system open failed: ' .. v:exception | echohl None
    return
  endtry
  echo '[SimpleTree] opened: ' .. fnamemodify(node.path, ':t')
enddef

export def OnOpenTab()
  var node = CursorNode()
  if !IsActionableNode(node) || node.is_dir
    return
  endif
  execute 'tabedit ' .. fnameescape(node.path)
  t:simpletree_active_path = AbsPath(node.path)
  t:simpletree_target_winid = win_getid()
enddef

# =============================================================
# 自动关闭（树为最后一个窗口时自动退出）
# =============================================================
export def OnAutoClose()
  # 延迟到下一帧检测，避免在 WinClosed 期间窗口状态不稳定
  if exists('*timer_start')
    timer_start(0, (_) => {
      if winnr('$') == 1 && &filetype ==# 'simpletree'
        quit
      endif
    })
  endif
enddef

# Optional suite integration: return the directory into which an external
# provider (for example SimpleRemote) should materialize a copied file.
export def ExternalDropDirectory(): string
  if s_root ==# '' || !isdirectory(s_root)
    return ''
  endif
  var node = CursorNode()
  if IsActionableNode(node)
    var target = node.is_dir ? node.path : fnamemodify(node.path, ':h')
    if isdirectory(target)
      return target
    endif
  endif
  return s_root
enddef

# Optional suite integration: the node under the cursor of this tab's tree
# window — a file or a directory — or '' when the tree is not showing in the
# current tab or the row is a loading/error placeholder.  SimpleRemote offers
# it as the default source of its `gu` upload.
export def ExternalSelectedPath(): string
  var node = CursorNode()
  return IsActionableNode(node) ? node.path : ''
enddef

# Same node as ExternalSelectedPath() as a fresh {path, is_dir} dict; {} when
# nothing is selected.  Never the live index entry.
export def ExternalSelectedNode(): dict<any>
  var node = CursorNode()
  if !IsActionableNode(node)
    return {}
  endif
  return {path: node.path, is_dir: !!get(node, 'is_dir', false)}
enddef

# The marked set (<Space>/gm), sorted by path.  A fresh list; [] without marks.
export def ExternalMarkedPaths(): list<string>
  return MarkedPaths()
enddef

# For menus and status displays: count marks without copying or sorting paths.
export def MarkedCount(): number
  return len(s_marked)
enddef

# Optional suite integration: switch the visible tree root without toggling
# the tree window. Providers must pass a real local directory; SetRoot keeps
# the normal cache, watcher, persistence, render, and RootChanged event path.
# opts.watch / opts.git (default true) switch the backend watcher and git
# status off for this root only — SimpleRemote passes both as false for an
# sshfs mount, where inotify never sees remote changes and status walks the
# network — so idle mtime polling takes over.  Any other root change resets
# them.
export def ExternalSetRoot(path: string, source: string = 'external',
    opts: dict<any> = {}): bool
  var target = fnamemodify(expand(path), ':p')
  if target ==# '' || !isdirectory(target)
    return false
  endif
  SetRoot(target, false, source, opts)
  return true
enddef

# The side panel shares its buffer across tabs, but the selection and
# active editor belong to this view. Use only the index in the redraw path.
def TerminalStatus(width: number, flags: list<string>): string
  var focused = (get(g:, 'actual_curwin', win_getid()) .. '') ==# string(win_getid())
  var node = focused ? get(s_line_index, line('.') - 1, {}) : {}
  if focused && PromptActive()
    var label = s_prompt.filtering ? '过滤' : '查找'
    var count = len(s_prompt.rows)
    var text = s_prompt.needle ==# '' ? '输入名称' : count == 0
      ? (s_prompt.filtering ? '当前无匹配' : '无匹配') : printf('%d/%d', s_prompt.at + 1, count)
    var action = s_prompt.filtering ? '回车应用' : '回车定位'
    if count > 1 && len(s_prompt.keys) == 2
      action = '^G 下个 ^T 上个'
    endif
    var prompt = label .. ' ' .. text
    if count > 0
      var path = substitute(strpart(get(node, 'path', ''), strlen(s_root)), '^[\\/]', '', '')
      if path !=# ''
        prompt ..= ' ' .. jvide#display#Elide(path, max([1, width - strdisplaywidth(prompt) - 1]))
      endif
    endif
    if !s_prompt.filtering && count == 0
      action = 'Esc 返回'
    endif
    if strdisplaywidth(prompt .. '  ' .. action) <= width
      prompt ..= '  ' .. action
    endif
    return jvide#display#Elide(prompt, width)
  endif
  var title = '项目'
  var path = RootLabel()
  var current = false
  if IsActionableNode(node) && !get(node, 'is_root', false)
    current = node.path ==# ActivePath()
    title = node.is_dir ? '目录' : (current ? '当前' : '选中')
    path = substitute(strpart(node.path, strlen(s_root)), '^[\\/]', '', '')
      .. (node.is_dir ? '/' : '')
  endif
  var prefix = ' ' .. title .. ' '
  var hint = ''
  if get(node, 'clipped', false)
      && maparg('K', 'n') ==# '<Cmd>call simpletree#OnShowPath()<CR>'
    hint = s_path_popup > 0 ? '  K 收起' : '  K 路径'
    if strdisplaywidth(prefix .. hint) + 8 > width
      hint = ' K'
    endif
  elseif IsActionableNode(node) && !node.is_dir && UsePreviewPopup()
      && maparg('P', 'n') ==# '<Cmd>call simpletree#OnPreview()<CR>'
      && strdisplaywidth(prefix .. path .. '  P 预览') <= width
    hint = '  P 预览'
  endif
  # Prefer a readable relative path over repeating the default lock state.
  # Explicit filters, marks and sorting remain visible even in a split.
  var suffix = empty(flags) ? '' : '  [' .. join(flags, ',') .. ']'
  if s_root_locked && strdisplaywidth(prefix .. path .. hint .. suffix .. '  [锁定]') <= width
    suffix ..= '  [锁定]'
  endif
  if strdisplaywidth(prefix .. hint .. suffix) + min([strdisplaywidth(path), 12]) > width
    prefix = current ? '= ' : (focused ? '> ' : ' ')
  endif
  var room = width - strdisplaywidth(prefix .. hint)
  if room < 4
    return jvide#display#Elide(path, width)
  endif
  if strdisplaywidth(suffix) > room - 5
    suffix = jvide#display#Elide(suffix, room - 5)
  endif
  return prefix .. jvide#display#Elide(path, room - strdisplaywidth(suffix)) .. hint .. suffix
enddef

# 状态栏
export def StatusLine(): string
  if s_root ==# ''
    return ' SimpleTree'
  endif
  var display = s_root
  var home = expand('~')
  if home !=# '' && (display ==# home || stridx(display, home .. '/') == 0)
    display = '~' .. display[len(home) :]
  endif
  var flags: list<string> = []
  var terminal = &filetype ==# 'simpletree' && TerminalUI()
  if s_root_locked && !terminal
    flags->add('locked')
  endif
  if !s_git_ignore
    flags->add('gitignore:off')
  endif
  if !s_hide_dotfiles
    flags->add('hidden:on')
  endif
  if GitFilterPending()
    flags->add('git…')
  endif
  if FilterActive()
    # 后端过滤是流式到达的，"没有更多结果了"和"结果还在路上"看起来一模一样；
    # 截断同理，否则用户会以为剩下的文件不存在。
    var filter_flag = 'filter:' .. (s_filter_query ==# ''
      ? printf('%s(%d)', s_filter_source, len(s_filter_hits)) : s_filter_query)
    if s_filter_pending
      filter_flag ..= '…'
    elseif s_filter_truncated
      filter_flag ..= printf('(%d+)', len(s_filter_hits))
    endif
    flags->add(filter_flag)
  endif
  if !empty(s_marked)
    flags->add('marked:' .. len(s_marked))
  endif
  var sort_mode = SortMode()
  if sort_mode !=# 'name' || get(g:, 'simpletree_sort_reverse', 0)
    var reversed = !!get(g:, 'simpletree_sort_reverse', 0)
    var descending_by_default = sort_mode ==# 'mtime' || sort_mode ==# 'size'
    var direction = (descending_by_default != reversed) ? '↓' : '↑'
    flags->add('sort:' .. sort_mode .. direction)
  endif
  if terminal
    return TerminalStatus(winwidth(0), flags)
  endif
  var suffix = empty(flags) ? '' : '  [' .. join(flags, ',') .. ']'
  var full = ' EXPLORER  ' .. display .. suffix
  # A tree is often narrower than its absolute path. Keep the project name
  # and flags visible instead of letting Vim clip the start of the whole line.
  var width = winwidth(0)
  # The active tree can advertise the full path without opening a popup
  # on every cursor movement. Respect a remapped or disabled K.
  if &filetype ==# 'simpletree' && !empty(s_line_index)
      && get(s_line_index, line('.') - 1, {})->get('clipped', false)
      && string(win_getid()) ==# (get(g:, 'actual_curwin', '') .. '')
      && maparg('K', 'n') ==# '<Cmd>call simpletree#OnShowPath()<CR>'
    var hint = s_path_popup > 0 ? ' K hide' : ' K path'
    if strdisplaywidth(hint .. suffix) <= width
      return hint .. suffix
    endif
  endif
  if strdisplaywidth(full) <= width
    return full
  endif
  var room = width - strdisplaywidth(suffix) - 1
  if room < 4
    return ' ' .. jvide#display#Elide(join(flags, ' '), width - 1)
  endif
  return ' ' .. jvide#display#Elide(RootLabel(), room) .. suffix
enddef

# =============================================================
# 深度搜索（daemon 下沉；结果进 quickfix）
# =============================================================
export def Search(query: string, mode: string = 'substring')
  if query ==# ''
    echo '[SimpleTree] usage: :SimpleTreeSearch <query>'
    return
  endif
  if s_root ==# ''
    echo '[SimpleTree] open the tree first to set a root'
    return
  endif
  if !BEnsureBackend()
    return
  endif
  if !HasCap('search')
    echo '[SimpleTree] backend does not support search; rebuild with :JVideBuild'
    return
  endif
  var results: list<dict<any>> = []
  var q = query
  var id = BNextId()
  # Mark exports, other plugins and :colder also compete for this list.
  # Compare only metadata: copying a large result set here would block Vim.
  var prior = getqflist({id: 0, changedtick: 0})
  var owner = win_getid()
  var source = bufnr()
  # 只保留最新一次搜索。此前两次搜索的回调各自活着，谁先完成谁写 quickfix,
  # 先发的那次晚几秒完成时会把用户正在读的结果整个换掉并重新 copen;被放弃的
  # 那次遍历还一直占着 8 个并发扫描许可中的一个。
  if s_search_id != 0
    try | BCancel(s_search_id) | catch | endtry
    if has_key(s_bcbs, s_search_id)
      call remove(s_bcbs, s_search_id)
    endif
  endif
  s_search_id = id
  s_bcbs[id] = {
    OnChunk: (entries) => {
      if id != s_search_id
        return
      endif
      for e in entries
        results->add({filename: e.path, lnum: 1, text: (e.is_dir ? '[dir] ' : '') .. e.name})
      endfor
    },
    OnDone: () => {
      # 迟到的旧搜索绝不能动 quickfix。
      if id != s_search_id
        return
      endif
      s_search_id = 0
      if len(results) == 0
        echo '[SimpleTree] no matches for: ' .. q
        return
      endif
      if prior !=# getqflist({id: 0, changedtick: 0})
        echo '[SimpleTree] quickfix changed during search; keeping newer results'
        return
      endif
      if !PushResults('SimpleTree search: ' .. q, results)
        return
      elseif win_getid() == owner && bufnr() == source
        copen
      else
        echo printf('[SimpleTree] %d matches in quickfix', len(results))
      endif
    },
    OnError: (msg) => {
      if id != s_search_id
        return
      endif
      s_search_id = 0
      echohl WarningMsg
      echom '[SimpleTree] search failed: ' .. msg
      echohl None
    },
  }
  if !BSend({type: 'search', id: id, root: s_root, query: query, mode: mode, show_hidden: !s_hide_dotfiles, git_ignore: s_git_ignore})
    if has_key(s_bcbs, id)
      call remove(s_bcbs, id)
    endif
    if s_search_id == id
      s_search_id = 0
    endif
    echo '[SimpleTree] failed to send search request'
  endif
enddef

# =============================================================
# 测试钩子（headless 测试注入协议事件用；运行时不应调用）
# =============================================================
export def TestSetCaps(caps: list<string>)
  ApplyCapabilities(caps, 2)
enddef

# 测试钩子：关掉子树渲染缓存以取得参照渲染。tests/vim_render_cache.vim 用它
# 比对 "走缓存" 与 "重算" 的结果是否一致。
export def TestSetRenderCache(enabled: bool)
  s_render_cache_off = !enabled
  BumpRenderEpoch()
  s_render_cfg_sig = ''
enddef

export def TestSetFilter(q: string)
  ApplyFilter(q)
enddef

export def TestGetState(): dict<any>
  var metadata_cache_count = 0
  for path in keys(s_cache)
    if get(s_cache_has_metadata, path, false)
      metadata_cache_count += 1
    endif
  endfor
  var metadata_loading_count = 0
  for path in keys(s_loading)
    if get(s_loading_has_metadata, path, false)
      metadata_loading_count += 1
    endif
  endfor
  return {
    caps: keys(s_backend_caps),
    watched: keys(s_watched),
    root_opts: copy(s_root_opts),
    git_status_count: len(s_git_status),
    filter: s_filter_query,
    path_lines: len(s_path_lines),
    sort: SortMode(),
    sort_reverse: !!get(g:, 'simpletree_sort_reverse', 0),
    cache_count: len(s_cache),
    metadata_cache_count: metadata_cache_count,
    loading_count: len(s_loading),
    metadata_loading_count: metadata_loading_count,
    render_stats: RenderStatsSnapshot(),
  }
enddef
