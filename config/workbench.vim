vim9script

# The host sees a fixed action vocabulary. The command strings live
# here, never in a host request, a project file or a palette search query.
const ACTIONS = [
  {id: 'simple_files', command: 'SimpleFinderFiles', label: '查找项目文件', title: 'Find project files', scope: 'any'},
  {id: 'simple_recent', command: 'SimpleFinderRecent', label: '最近打开的文件', title: 'Find recent files', scope: 'any'},
  {id: 'simple_finder_resume', command: 'SimpleFinderResume', label: '恢复上次搜索', title: 'Resume the last search', scope: 'text'},
  {id: 'simple_finder_lines', command: 'SimpleFinderLines', label: '搜索当前缓冲区的行', title: 'Find lines in this buffer', scope: 'text'},
  {id: 'simple_finder_word', command: 'SimpleFinderGrepWord', label: '在项目中搜索光标下的词', title: 'Search project for word under cursor', scope: 'text'},
  {id: 'simple_finder_symbols', command: 'SimpleFinderSymbols', label: '按关键字查找项目符号', title: 'Find project symbols by keyword', scope: 'any'},
  {id: 'simple_finder_git_files', command: 'SimpleFinderGitFiles', label: '查找 Git 仓库文件', title: 'Find files in Git repository', scope: 'any'},
  {id: 'simple_finder_marks', command: 'SimpleFinderMarks', label: '跳转到标记', title: 'Jump to a mark', scope: 'any'},
  {id: 'simple_finder_jumps', command: 'SimpleFinderJumps', label: '搜索跳转历史', title: 'Search jump history', scope: 'any'},
  {id: 'simple_quickfix_history', command: 'QFHistory', label: '切换快速修复列表历史', title: 'Browse quickfix history', scope: 'qf-history'},
  {id: 'simple_loclist_history', command: 'LLHistory', label: '切换窗口位置列表历史', title: 'Browse location list history', scope: 'll-history'},
  {id: 'simple_quickfix_transfer', command: 'QFToLL', label: '快速修复列表 · 复制到当前窗口的位置列表', title: 'Copy quickfix to the window location list', scope: 'quickfix', result: 'transfer', stack: 'qf'},
  {id: 'simple_quickfix_delta', command: 'QFNew', label: '快速修复列表 · 仅查看新增的结果', title: 'Show additions since previous quickfix', scope: 'qf-delta', result: 'delta', stack: 'qf'},
  {id: 'simple_quickfix_source', command: 'QFSource', label: '快速修复列表 · 返回来源列表', title: 'Return to the source of this quickfix', scope: 'qf-source', result: 'source', stack: 'qf'},
  {id: 'simple_loclist_transfer', command: 'LLToQF', label: '位置列表 · 复制到快速修复列表', title: 'Copy locations to quickfix', scope: 'loclist', result: 'transfer', stack: 'll'},
  {id: 'simple_loclist_delta', command: 'LLNew', label: '位置列表 · 仅查看新增的结果', title: 'Show additions since previous location list', scope: 'll-delta', result: 'delta', stack: 'll'},
  {id: 'simple_loclist_source', command: 'LLSource', label: '位置列表 · 返回来源列表', title: 'Return to the source of this location list', scope: 'll-source', result: 'source', stack: 'll'},
  {id: 'simple_quickfix_filter', command: 'QFFilter', label: '用正则筛选快速修复列表', title: 'Narrow quickfix by pattern', scope: 'quickfix', refine: 'pattern'},
  {id: 'simple_loclist_filter', command: 'LLFilter', label: '用正则筛选窗口位置列表', title: 'Narrow locations by pattern', scope: 'loclist', refine: 'pattern'},
  {id: 'simple_quickfix_files', command: 'QFFiles', label: '快速修复列表每文件保留一项', title: 'First quickfix result per file', scope: 'quickfix', refine: 'files'},
  {id: 'simple_loclist_files', command: 'LLFiles', label: '位置列表每文件保留一项', title: 'First location per file', scope: 'loclist', refine: 'files'},
  {id: 'simple_finder_quickfix', command: 'SimpleFinderQuickfix', label: '筛选快速修复列表', title: 'Filter quickfix results', scope: 'quickfix'},
  {id: 'simple_finder_loclist', command: 'SimpleFinderLoclist', label: '筛选当前窗口的位置列表', title: 'Filter this window’s location list', scope: 'loclist'},
  {id: 'simple_finder_help', command: 'SimpleFinderHelp', label: '搜索 Vim 帮助', title: 'Search Vim help tags', scope: 'any'},
  {id: 'simple_remote', command: 'SimpleRemote', label: '选择远程主机或容器', title: 'Choose SSH host or Docker container', scope: 'any'},
  {id: 'simple_remote_status', command: 'SimpleRemoteStatus', label: '查看远程工作区', title: 'Inspect remote workspace', scope: 'any'},
  {id: 'simple_remote_recent', command: 'SimpleFinderRemoteWorkspaces', label: '最近的远程工作区', title: 'Find recent remote workspaces', scope: 'remote-picker'},
  {id: 'simple_tree_toggle', command: 'SimpleRemoteTree', fallback: 'SimpleTree', label: '切换文件树', title: 'Toggle project tree', scope: 'any'},
  {id: 'simple_tree_reveal', command: 'SimpleRemoteTreeReveal', fallback: 'SimpleTreeReveal', label: '在文件树中定位当前文件', title: 'Reveal current file in tree', scope: 'file'},
  {id: 'simple_tree_refresh', command: 'SimpleTreeRefresh', label: '刷新文件树', title: 'Refresh the open project tree', scope: 'tree'},
  {id: 'simple_terminal_toggle', command: 'SimpleTerminalToggle', label: '切换终端', title: 'Toggle terminal', scope: 'any'},
  {id: 'simple_terminal_new', command: 'SimpleTerminalNew', label: '新建终端', title: 'New terminal', scope: 'any'},
  {id: 'simple_terminal_next', command: 'SimpleTerminalNext', label: '下一个终端', title: 'Next terminal', scope: 'any'},
  {id: 'simple_terminal_previous', command: 'SimpleTerminalPrev', label: '上一个终端', title: 'Previous terminal', scope: 'any'},
  {id: 'simple_buffers', command: 'SimpleFinderBuffers', label: '查找已打开的缓冲区', title: 'Find open buffers', scope: 'any'},
  {id: 'simple_grep', command: 'SimpleFinderIGrep', label: '搜索项目全文', title: 'Search project text', scope: 'any'},
  {id: 'simple_replace', command: 'VimrcReplace', label: '预览项目替换', title: 'Find and replace in project', scope: 'replace-available'},
  {id: 'simple_replace_review', command: 'VimrcReplacePreview', label: '返回替换预览', title: 'Resume replace preview', scope: 'replace-review'},
  {id: 'simple_replace_undo', command: 'VimrcReplaceUndo', label: '撤回上次批量编辑', title: 'Undo last batch edit', scope: 'replace-undo'},
  {id: 'simple_changes', command: 'VimrcChanges', label: '审阅项目改动并选择保存', title: 'Review and save unsaved project files', scope: 'changes-project'},
  {id: 'simple_changes_replace', command: 'VimrcReplaceChanges', label: '审阅并保存批量编辑结果', title: 'Review and save last batch edit', scope: 'changes-batch'},
  {id: 'simple_compare_select', command: 'VimrcCompareSelect', label: '选定对比基准', title: 'Select current text for comparison', scope: 'compare-select'},
  {id: 'simple_compare_show', command: 'VimrcCompare', label: '与选定基准对比', title: 'Compare current text with selected snapshot', scope: 'compare-show'},
  {id: 'simple_compare_clear', command: 'VimrcCompareClear', label: '清除对比基准', title: 'Clear comparison snapshot', scope: 'compare-clear'},
  {id: 'simple_disk_diff', command: 'VimrcDiff', label: '对比缓冲区与磁盘文件', title: 'Compare unsaved file with disk', scope: 'changes-diff'},
  {id: 'simple_start', command: 'SimpleStartify', label: '打开启动页与会话', title: 'Open start page and sessions', scope: 'any'},
  {id: 'simple_minimap', command: 'SimpleMinimap', label: '切换代码缩略图', title: 'Toggle code minimap', scope: 'text'},
  {id: 'simple_motion', command: 'SimpleMotion', label: '跨窗口快速跳转', title: 'Jump across visible windows', scope: 'text'},
  {id: 'simple_copy_path', command: 'SimpleCopyPath', label: '复制文件路径', title: 'Copy file path to clipboard', scope: 'file'},
  {id: 'simple_copy_location', command: 'SimpleCopyLocation', label: '复制文件路径与行列号', title: 'Copy file location to clipboard', scope: 'file'},
  {id: 'simple_comment', command: 'SimpleCommentToggle', label: '切换当前行注释', title: 'Toggle line comment', scope: 'comment'},
  {id: 'simple_pairs', command: 'SimplePairsToggle', label: '切换自动配对', title: 'Toggle automatic pairs in this buffer', scope: 'edit'},
  {id: 'simple_multi_next', command: 'SimpleMultiNext', label: '多选下一处匹配', title: 'Select next occurrence', scope: 'edit'},
  {id: 'simple_multi_all', command: 'SimpleMultiAll', label: '多选全部匹配', title: 'Select all occurrences', scope: 'edit'},
  {id: 'simple_multi_clear', command: 'SimpleMultiClear', label: '清除多选', title: 'Clear multiple selections', scope: 'multi'},
  {id: 'simple_edit_health', command: 'SimpleEditHealth', label: '检查复制高亮与 Unicode 输入', title: 'Check yank and Unicode input settings', scope: 'any'},
  {id: 'simple_editorconfig_info', command: 'SimpleEditorConfigInfo', label: '查看文件缩进规则', title: 'Show applied EditorConfig rules', scope: 'file'},
  {id: 'simple_editorconfig_reload', command: 'SimpleEditorConfigReload', label: '重新加载文件缩进规则', title: 'Reload EditorConfig for this file', scope: 'editorconfig'},
  {id: 'simple_treesitter_outline', command: 'TsHlOutlineToggle', label: '切换语法树大纲', title: 'Toggle Tree-sitter outline', scope: 'treesitter'},
  {id: 'simple_treesitter_inspect', command: 'TsHlInspect', label: '查看光标处的语法', title: 'Inspect syntax under cursor', scope: 'treesitter'},
  {id: 'simple_treesitter_symbols', command: 'TsHlSymbols', label: '将语法符号列入位置列表', title: 'List buffer symbols in location list', scope: 'treesitter'},
  {id: 'simple_treesitter_next', command: 'TsHlNextSymbol', label: '下一个语法符号', title: 'Jump to next syntax symbol', scope: 'treesitter'},
  {id: 'simple_treesitter_previous', command: 'TsHlPrevSymbol', label: '上一个语法符号', title: 'Jump to previous syntax symbol', scope: 'treesitter'},
  {id: 'simple_diagnostics', command: 'SimpleCCDiagnostics', label: '查看当前文件诊断', title: 'Show buffer diagnostics', scope: 'code'},
  {id: 'simple_problems', command: 'VimrcProblems', label: '浏览项目问题与诊断', title: 'Browse workspace problems and diagnostics', scope: 'problems'},
  {id: 'simple_problems_errors', command: 'VimrcProblems', argument: 'error', label: '浏览项目错误', title: 'Browse workspace errors', scope: 'problems'},
  {id: 'simple_peek_definition', command: 'VimrcPeek', argument: 'definition', label: '预览符号定义', title: 'Peek definition', scope: 'peek'},
  {id: 'simple_peek_references', command: 'VimrcPeek', argument: 'references', label: '预览符号引用', title: 'Peek references', scope: 'peek'},
  {id: 'simple_peek_implementation', command: 'VimrcPeek', argument: 'implementation', label: '预览符号实现', title: 'Peek implementation', scope: 'peek'},
  {id: 'simple_peek_type_definition', command: 'VimrcPeek', argument: 'typeDefinition', label: '预览类型定义', title: 'Peek type definition', scope: 'peek'},
  {id: 'simple_rename_preview', command: 'VimrcRenamePreview', label: '预览符号重命名', title: 'Preview symbol rename', scope: 'rename-preview'},
  {id: 'simple_format_preview', command: 'VimrcFormatPreview', label: '预览文件格式化', title: 'Preview document formatting', scope: 'document-format'},
  {id: 'simple_imports_preview', command: 'VimrcImportsPreview', label: '预览整理导入', title: 'Preview organize imports', scope: 'document-imports'},
  {id: 'simple_fix_preview', command: 'VimrcFixPreview', label: '选择并预览快速修复', title: 'Preview quick fixes with Ruff or ShellCheck', scope: 'document-fix'},
  {id: 'simple_test_nearest', command: 'VimrcTestNearest', label: '运行光标所在的测试', title: 'Run nearest test', scope: 'test-nearest'},
  {id: 'simple_test_file', command: 'VimrcTestFile', label: '运行当前文件的测试', title: 'Run tests in this file', scope: 'test-file'},
  {id: 'simple_test_project', command: 'VimrcTestProject', label: '运行项目测试', title: 'Run project tests', scope: 'test-project'},
  {id: 'simple_test_last', command: 'VimrcTestLast', label: '重跑本项目上次测试', title: 'Rerun last test in this project', scope: 'test-last'},
  {id: 'simple_test_results', command: 'VimrcTestResults', label: '查看测试结果与失败位置', title: 'Show test results in quickfix or log', scope: 'test-results'},
  {id: 'simple_test_next', command: 'VimrcTestNext', label: '跳至下一处测试失败', title: 'Next test failure', scope: 'test-next'},
  {id: 'simple_test_prev', command: 'VimrcTestPrev', label: '跳至上一处测试失败', title: 'Previous test failure', scope: 'test-prev'},
  {id: 'simple_task_run', command: 'VimrcTask', label: '选择项目任务', title: 'Run project task or test', scope: 'task-run'},
  {id: 'simple_task_rerun', command: 'VimrcTaskRerun', label: '重跑上次任务', title: 'Rerun last project task', scope: 'task-rerun'},
  {id: 'simple_task_rerun_failed', command: 'VimrcTaskRerunFailed', label: '重跑最近失败的任务', title: 'Rerun last failed project task', scope: 'task-failed'},
  {id: 'simple_task_stop', command: 'VimrcTaskStop', label: '停止项目任务', title: 'Stop running project task', scope: 'task-stop'},
  {id: 'simple_task_log', command: 'VimrcTaskLog', label: '查看任务输出', title: 'Show project task output', scope: 'task-log'},
  {id: 'simple_task_history', command: 'VimrcTaskHistory', label: '查看本项目的任务历史', title: 'Browse recent task runs in this project', scope: 'task-history'},
  {id: 'simple_task_find', command: 'VimrcTaskFind', label: '搜索项目任务日志', title: 'Search project task output', scope: 'task-history'},
  {id: 'simple_task_quickfix', command: 'VimrcTaskQuickfix', label: '把任务诊断导入快速修复列表', title: 'Send task diagnostics to quickfix', scope: 'task-results'},
  {id: 'simple_task_locations', command: 'VimrcTaskLocations', label: '把任务诊断导入位置列表', title: 'Send task diagnostics to this window', scope: 'task-results'},
  {id: 'simple_next_diagnostic', command: 'SimpleCCNextDiag', label: '下一条诊断', title: 'Go to next diagnostic', scope: 'code'},
  {id: 'simple_previous_diagnostic', command: 'SimpleCCPrevDiag', label: '上一条诊断', title: 'Go to previous diagnostic', scope: 'code'},
  {id: 'simple_implementation', command: 'SimpleCCImplementation', label: '跳转到实现', title: 'Go to implementation', scope: 'code'},
  {id: 'simple_type_definition', command: 'SimpleCCTypeDef', label: '跳转到类型定义', title: 'Go to type definition', scope: 'code'},
  {id: 'simple_workspace_symbols', command: 'SimpleCCWorkspaceSymbolLive', label: '搜索工作区符号', title: 'Search workspace symbols', scope: 'code'},
  {id: 'simple_incoming_calls', command: 'SimpleCCIncomingCalls', label: '查看调用方', title: 'Show incoming calls', scope: 'code'},
  {id: 'simple_outgoing_calls', command: 'SimpleCCOutgoingCalls', label: '查看被调用方', title: 'Show outgoing calls', scope: 'code'},
  {id: 'simple_supertypes', command: 'SimpleCCSupertypes', label: '查看父类型', title: 'Show supertypes', scope: 'code'},
  {id: 'simple_subtypes', command: 'SimpleCCSubtypes', label: '查看子类型', title: 'Show subtypes', scope: 'code'},
  {id: 'simple_signature_help', command: 'SimpleCCSignatureHelp', label: '查看函数签名', title: 'Show signature help', scope: 'code'},
  {id: 'simple_doc_pin', command: 'SimpleCCDocPin', label: '固定文档到分屏', title: 'Pin documentation in a split', scope: 'code'},
  {id: 'simple_outline', command: 'SimpleCCOutline', label: '查看文档符号大纲', title: 'Show document symbols', scope: 'code'},
  {id: 'simple_code_lens', command: 'SimpleCCCodeLens', label: '刷新代码透镜', title: 'Refresh CodeLens annotations', scope: 'code'},
  {id: 'simple_code_lens_run', command: 'SimpleCCCodeLensRun', label: '执行代码透镜命令', title: 'Run a CodeLens command', scope: 'write'},
  {id: 'simple_inlay_hints', command: 'SimpleCCInlayHints', label: '切换行内提示', title: 'Toggle inline type and parameter hints', scope: 'code'},
  {id: 'simple_rename', command: 'SimpleCCRename', label: '重命名符号', title: 'Rename symbol (Vim prompt)', scope: 'write'},
  {id: 'simple_code_action', command: 'SimpleCCAction', label: '选择代码操作', title: 'Choose code action', scope: 'write'},
  {id: 'simple_lsp_status', command: 'SimpleCC', label: '查看语言服务状态', title: 'Inspect language server status', scope: 'any'},
  {id: 'simple_lsp_restart', command: 'SimpleCCRestart', label: '重启语言服务', title: 'Restart language servers', scope: 'any'},
  {id: 'simple_lsp_log', command: 'SimpleCCLog', label: '查看语言服务日志', title: 'Open language server log', scope: 'any'},
  {id: 'simple_git_status', command: 'SimpleGitStatus', label: '查看 Git 状态', title: 'Show Git status', scope: 'any'},
  {id: 'simple_git_review', command: 'VimrcGitReview', label: '分层审阅 Git 改动', title: 'Review Git changes by layer', scope: 'git-review'},
  {id: 'simple_git_review_staged', command: 'VimrcGitReview', argument: 'staged', label: '审阅 Git 已暂存改动', title: 'Review staged Git changes', scope: 'git-review'},
  {id: 'simple_conflicts', command: 'VimrcGitReview', argument: 'conflict', label: '审阅 Git 冲突', title: 'Review Git conflicts', scope: 'git-review'},
  {id: 'simple_merge', command: 'VimrcMerge', label: '逐块合并文本冲突', title: 'Resolve merge conflicts', scope: 'merge'},
  {id: 'simple_git_diff', command: 'SimpleGitDiff', label: '对比文件与 HEAD', title: 'Compare file with Git HEAD', scope: 'file'},
  {id: 'simple_git_hunk', command: 'SimpleGitHunkPreview', label: '预览当前修改块', title: 'Preview current Git hunk', scope: 'file'},
  {id: 'simple_git_next_hunk', command: 'SimpleGitHunkNext', label: '下一个修改块', title: 'Go to next Git hunk', scope: 'hunk'},
  {id: 'simple_git_previous_hunk', command: 'SimpleGitHunkPrev', label: '上一个修改块', title: 'Go to previous Git hunk', scope: 'hunk'},
  {id: 'simple_git_stage_hunk', command: 'SimpleGitHunkStage', label: '暂存当前修改块', title: 'Stage current saved Git hunk', scope: 'hunk-write'},
  {id: 'simple_git_undo_hunk', command: 'SimpleGitHunkUndo', label: '丢弃当前修改块（需确认）', title: 'Discard current saved Git hunk (confirmation)', scope: 'hunk-write'},
  {id: 'simple_git_blame', command: 'SimpleGitBlame', label: '切换逐行提交记录', title: 'Toggle Git blame sidebar', scope: 'file'},
  {id: 'simple_git_blame_line', command: 'SimpleGitBlameLine', label: '查看当前行提交记录', title: 'Show Git blame for this line', scope: 'file'},
  {id: 'simple_git_history', command: 'SimpleGitHistory', label: '查看文件历史', title: 'Browse current file history', scope: 'file'},
  {id: 'simple_timeline', command: 'VimrcTimeline', label: '文件时间线与版本对比', title: 'Compare file history in timeline', scope: 'timeline'},
  {id: 'simple_timeline_undo', command: 'VimrcTimeline', argument: 'undo', label: '浏览撤销分支与恢复正文', title: 'Browse undo history and restore text', scope: 'timeline-undo'},
  {id: 'simple_restore_disk', command: 'VimrcRestore', label: '从磁盘按块恢复正文', title: 'Restore selected hunks from disk', scope: 'restore-disk'},
  {id: 'simple_restore_index', command: 'VimrcRestore', argument: 'index', label: '从 Git 暂存区按块恢复正文', title: 'Restore selected hunks from Git index', scope: 'restore-index'},
  {id: 'simple_restore_head', command: 'VimrcRestore', argument: 'head', label: '从 Git HEAD 按块恢复正文', title: 'Restore selected hunks from Git HEAD', scope: 'restore-head'},
  {id: 'simple_plugin_status', command: 'PlugStatus', label: '查看插件状态', title: 'Inspect plugin status', scope: 'plugin-idle'},
  {id: 'simple_plugin_check', command: 'PlugCheck', label: '检查插件更新', title: 'Check for plugin updates', scope: 'plugin-idle'},
  {id: 'simple_plugin_install', command: 'PlugInstall', label: '安装缺失的插件', title: 'Install missing plugins', scope: 'plugin-idle'},
  {id: 'simple_plugin_update', command: 'PlugUpdate', label: '更新插件', title: 'Update plugins', scope: 'plugin-idle'},
  {id: 'simple_plugin_stop', command: 'PlugStop', label: '停止插件任务', title: 'Stop the running plugin operation', scope: 'plugin-running'},
  {id: 'simple_plugin_diff', command: 'PlugDiff', label: '审阅插件更新差异', title: 'Review plugin update changes', scope: 'plugin-idle'},
  {id: 'simple_plugin_profile', command: 'PlugProfile', label: '查看插件启动耗时', title: 'Inspect plugin startup timings', scope: 'any'},
  {id: 'simple_plugin_health', command: 'PlugHealth', label: '检查插件管理器', title: 'Inspect plugin manager health', scope: 'any'},
  {id: 'simple_statusline_toggle', command: 'SimpleLineToggle', label: '切换状态栏与标签栏', title: 'Toggle SimpleLine status and buffer bars', scope: 'any'},
  {id: 'simple_statusline_health', command: 'SimpleLineHealth', label: '检查状态栏', title: 'Inspect SimpleLine statusbar health', scope: 'any'},
  {id: 'simple_markdown_preview', command: 'SimpleMarkdown', label: '切换 Markdown 预览', title: 'Toggle Markdown preview', scope: 'markdown'},
  {id: 'simple_markdown_toc', command: 'SimpleMarkdownToc', label: '浏览 Markdown 目录', title: 'Browse Markdown headings', scope: 'markdown'},
  {id: 'simple_markdown_lint', command: 'SimpleMarkdownLint', label: '检查 Markdown 文档', title: 'Check Markdown document', scope: 'markdown'},
  {id: 'simple_markdown_table', command: 'SimpleMarkdownFormatTable', label: '格式化 Markdown 表格', title: 'Format Markdown table at cursor', scope: 'markdown-write'},
  {id: 'simple_markdown_renumber', command: 'SimpleMarkdownRenumber', label: '重新编号 Markdown 列表', title: 'Renumber Markdown list at cursor', scope: 'markdown-write'},
  {id: 'simple_preview_status', command: 'SimplePreviewStatus', label: '查看网页预览状态', title: 'Inspect local web preview', scope: 'any'},
  {id: 'simple_preview_logs', command: 'SimplePreviewLogs', label: '查看网页预览日志', title: 'View web preview logs', scope: 'any'},
  {id: 'simple_preview_stop', command: 'SimplePreviewStop', label: '停止网页预览与待执行的重启', title: 'Stop web preview and cancel any restart', scope: 'preview-running'},
  {id: 'simple_preview_image', command: 'SimplePreviewImage', label: '预览本地图片', title: 'View local image with ffplay', scope: 'image'},
  {id: 'simple_preview_video', command: 'SimplePreviewVideo', label: '播放本地视频', title: 'Play local video with ffplay', scope: 'video'},
  {id: 'simple_preview_media_status', command: 'SimplePreviewMediaStatus', label: '查看媒体播放状态', title: 'Inspect media player', scope: 'any'},
  {id: 'simple_preview_media_stop', command: 'SimplePreviewMediaStop', label: '停止媒体播放', title: 'Stop media player', scope: 'media-running'},
  {id: 'simple_keys', command: 'SimpleWhichKey', label: '查看快捷键', title: 'Explore your key bindings', scope: 'keys'},
  {id: 'simple_key_conflicts', command: 'SimpleWhichKeyConflicts', label: '检查快捷键冲突', title: 'Inspect key binding conflicts', scope: 'keys'},
  {id: 'simple_diagnostics_errors', command: 'SimpleCCDiagnostics', label: '仅查看错误', title: 'Show errors in this buffer', scope: 'errors', argument: 'error'},
  {id: 'simple_next_error', command: 'SimpleCCNextDiag', label: '下一条错误', title: 'Go to next error', scope: 'errors', argument: 'error'},
  {id: 'simple_previous_error', command: 'SimpleCCPrevDiag', label: '上一条错误', title: 'Go to previous error', scope: 'errors', argument: 'error'},
  {id: 'simple_refresh_diagnostics', command: 'SimpleCCPullDiag', label: '刷新语言服务诊断', title: 'Refresh language diagnostics', scope: 'live_code', feature: 'diagnostics'},
  {id: 'simple_highlight_symbol', command: 'SimpleCCHighlight', label: '高亮符号引用', title: 'Highlight symbol references', scope: 'live_code', feature: 'document_highlight'},
  {id: 'simple_clear_highlights', command: 'SimpleCCHighlightClear', label: '清除引用高亮', title: 'Clear symbol reference highlights', scope: 'live_code', feature: 'clear_highlights'},
  {id: 'simple_terminal_send_line', command: 'SimpleTerminalSend', label: '发送当前行到工作区终端', title: 'Send current line to this workspace terminal', scope: 'terminal_send'},
  {id: 'simple_terminal_list', command: 'SimpleTerminalList', label: '列出终端会话', title: 'List terminal sessions', scope: 'any'},
  {id: 'simple_terminal_health', command: 'SimpleTerminalHealth', label: '检查终端', title: 'Inspect terminal health', scope: 'any'},
  {id: 'simple_finder_buffers_grep', command: 'SimpleFinderGrepBuffers', label: '搜索已加载缓冲区的内容', title: 'Search loaded buffers with a Vim pattern', scope: 'local-text', prompt: '搜索已加载缓冲区（Vim 正则）', handler: 'simplefinder#GrepBuffers'},
  {id: 'simple_start_projects', command: 'SimpleStartifyProjects', label: '浏览最近项目', title: 'Browse recent projects', scope: 'any', requires: 'finder'},
  {id: 'simple_start_sessions', command: 'SimpleStartifySessions', label: '搜索并预览已保存的会话', title: 'Browse saved sessions', scope: 'any', requires: 'finder'},
  {id: 'simple_tree_bookmarks', command: 'SimpleTreePickBookmark', label: '查找文件树书签', title: 'Find tree bookmarks', scope: 'any', requires: 'finder'},
  {id: 'simple_tree_marked', command: 'SimpleTreeMarkedQuickfix', label: '将标记文件加入快速修复列表', title: 'Export marked files to quickfix', scope: 'marked'},
  {id: 'simple_tree_media', command: 'SimplePreviewMedia', label: '预览文件树中的图片或视频', title: 'Preview media under tree cursor', scope: 'tree-cursor'},
  {id: 'simple_remote_buffers', command: 'SimpleRemoteBuffers', label: '搜索当前连接的远程文件', title: 'Find open remote buffers', scope: 'connected', requires: 'finder'},
  {id: 'simple_remote_reload', command: 'SimpleRemoteReload', label: '重新读取远程文件', title: 'Reload clean remote file', scope: 'remote-clean'},
  {id: 'simple_remote_cancel_reload', command: 'SimpleRemoteCancelReload', label: '取消读取远程文件', title: 'Cancel remote reload', scope: 'remote-loading'},
  {id: 'simple_terminal_pick', command: 'SimpleTerminalPick', label: '搜索终端会话', title: 'Find terminal session', scope: 'any', requires: 'finder'},
  {id: 'simple_terminal_project', command: 'SimpleTerminalProject', label: '返回本项目终端', title: 'Return to the last project terminal', scope: 'terminal-project'},
  {id: 'simple_terminal_project_pick', command: 'SimpleTerminalProject', bang: '!', label: '选择本项目终端', title: 'Pick a terminal in this project', scope: 'terminal-project', requires: 'finder'},
  {id: 'simple_terminal_quickfix', command: 'SimpleTerminalQuickfix', label: '导入终端诊断到快速修复列表', title: 'Import terminal diagnostics to quickfix', scope: 'terminal-local'},
  {id: 'simple_preview_find_log', command: 'SimplePreviewFindLog', label: '搜索网页预览日志', title: 'Search preview logs', scope: 'any', requires: 'finder'},
  {id: 'simple_key_search', command: 'SimpleWhichKeySearch', label: '搜索快捷键与插件动作', title: 'Search mappings and plugin actions', scope: 'keys', requires: 'finder'},
  {id: 'simple_plugin_inspect', command: 'PlugInspect', label: '查看插件加载与依赖', title: 'Inspect plugin loading and dependencies', scope: 'any'},
  {id: 'simple_plugin_browse', command: 'PlugBrowse', label: '搜索插件源码和帮助', title: 'Browse plugin sources and help', scope: 'any', requires: 'finder'},
  {id: 'simple_git_pick_status', command: 'SimpleGitPickStatus', label: '搜索', title: 'Git 改动与冲突 Find changed and conflicted files', scope: 'local-text', requires: 'finder'},
  {id: 'simple_git_pick_hunk', command: 'SimpleGitPickHunk', label: '搜索当前文件的修改块', title: 'Find Git hunks in current file', scope: 'hunk', requires: 'finder'},
  {id: 'simple_treesitter_pick', command: 'TsHlPickSymbol', label: '搜索当前文件的语法符号', title: 'Find syntax symbols', scope: 'treesitter', requires: 'finder'},
  {id: 'simple_treesitter_start', command: 'TsHlScopeStart', label: '跳到作用域开头', title: 'Jump to scope start', scope: 'treesitter'},
  {id: 'simple_treesitter_end', command: 'TsHlScopeEnd', label: '跳到作用域末尾', title: 'Jump to scope end', scope: 'treesitter'},
  {id: 'simple_comment_add', command: 'SimpleCommentAdd', label: '只添加缺失的注释', title: 'Add missing comments', scope: 'comment'},
  {id: 'simple_comment_remove', command: 'SimpleCommentRemove', label: '只去掉已有的注释', title: 'Remove existing comments', scope: 'comment'},
  {id: 'simple_edit_character', command: 'SimpleEditUnicodeInfo', label: '查看光标字符的码位与名称', title: 'Inspect Unicode code point and symbol name', scope: 'text'},
  {id: 'simple_tree_grep_marked', command: 'SimpleTreeGrepMarked', label: '搜索文件树中标记的文件', title: 'Search text in marked project files', scope: 'marked'},
  {id: 'simple_pick_diagnostics', command: 'SimpleCCPickDiagnostics', label: '按来源和错误码搜索项目诊断', title: 'Find project diagnostics by source, code and message', scope: 'project-diagnostics', requires: 'validated-picker'},
  {id: 'simple_markdown_next_section', command: 'SimpleMarkdownNextSection', label: '跳到下一同级章节', title: 'Jump to next sibling section', scope: 'markdown'},
  {id: 'simple_markdown_prev_section', command: 'SimpleMarkdownPrevSection', label: '跳到上一同级章节', title: 'Jump to previous sibling section', scope: 'markdown'},
  {id: 'simple_markdown_select_section', command: 'SimpleMarkdownSelectSection', label: '选中整个 Markdown 章节', title: 'Select current Markdown section', scope: 'markdown'},
  {id: 'simple_markdown_copy_section', command: 'SimpleMarkdownCopySection', label: '复制整个 Markdown 章节', title: 'Copy current Markdown section', scope: 'markdown', requires: 'clipboard'},
  {id: 'simple_markdown_section_path', command: 'SimpleMarkdownSectionPath', label: '显示当前 Markdown 标题路径', title: 'Show heading path of current section', scope: 'markdown'},
  {id: 'simple_plugin_failures', command: 'PlugFailures', label: '列出失败插件与处理建议', title: 'List plugin failures and recovery hints', scope: 'plugin-failures'},
  {id: 'simple_key_overrides', command: 'SimpleWhichKeyOverrides', label: '查看当前文件覆盖的全局快捷键', title: 'Show global mappings shadowed in this buffer', scope: 'keys'},
  {id: 'simple_copy_quickfix', command: 'SimpleCopyQuickfix', label: '复制快速修复列表到剪贴板', title: 'Copy quickfix results to clipboard', scope: 'quickfix'},
  {id: 'simple_copy_loclist', command: 'SimpleCopyLoclist', label: '复制位置列表到剪贴板', title: 'Copy location list to clipboard', scope: 'loclist'},
  {id: 'simple_tree_mark_quickfix', command: 'SimpleTreeMarkQuickfix', label: '在文件树标记快速修复列表的文件', title: 'Mark quickfix files in tree', scope: 'tree-quickfix'},
  {id: 'simple_tree_filter_quickfix', command: 'SimpleTreeFilterQuickfix', label: '文件树只看快速修复结果', title: 'Filter tree to quickfix files', scope: 'tree-quickfix'},
  {id: 'simple_tree_filter_locations', command: 'SimpleTreeFilterQuickfix', bang: '!', label: '文件树只看位置列表结果', title: 'Filter tree to location list files', scope: 'tree-locations'},
  {id: 'simple_tree_clear_filter', command: 'SimpleTreeClearFilter', label: '清除文件树筛选', title: 'Clear project tree filter', scope: 'tree-filtered'},
  {id: 'simple_multi_loclist', command: 'SimpleMultiLoclist', label: '将多选导出到位置列表', title: 'Send selections to location list', scope: 'selection-text'},
  {id: 'simple_multi_restore', command: 'SimpleMultiFromLoclist', label: '从位置列表恢复多选', title: 'Restore selections from location list', scope: 'selection-restore'},
  {id: 'simple_multi_upper', command: 'SimpleMultiTransform', label: '多选文本转大写', title: 'Uppercase selected text', scope: 'selection-edit-text', argument: 'upper'},
  {id: 'simple_multi_lower', command: 'SimpleMultiTransform', label: '多选文本转小写', title: 'Lowercase selected text', scope: 'selection-edit-text', argument: 'lower'},
  {id: 'simple_multi_swapcase', command: 'SimpleMultiTransform', label: '多选文本反转大小写', title: 'Swap case of selected text', scope: 'selection-edit-text', argument: 'swapcase'},
  {id: 'simple_multi_snake', command: 'SimpleMultiTransform', label: '多选转 snake_case', title: 'Convert selections to snake_case', scope: 'selection-name', argument: 'snake'},
  {id: 'simple_multi_camel', command: 'SimpleMultiTransform', label: '多选转 camelCase', title: 'Convert selections to camelCase', scope: 'selection-name', argument: 'camel'},
  {id: 'simple_multi_pascal', command: 'SimpleMultiTransform', label: '多选转 PascalCase', title: 'Convert selections to PascalCase', scope: 'selection-name', argument: 'pascal'},
  {id: 'simple_multi_kebab', command: 'SimpleMultiTransform', label: '多选转 kebab-case', title: 'Convert selections to kebab-case', scope: 'selection-name', argument: 'kebab'},
  {id: 'simple_multi_constant', command: 'SimpleMultiTransform', label: '多选转 CONSTANT_CASE', title: 'Convert selections to CONSTANT_CASE', scope: 'selection-name', argument: 'constant'},
  {id: 'simple_multi_sort', command: 'SimpleMultiTransform', label: '多选文本按字节排序', title: 'Sort selected texts in place', scope: 'selection-order', argument: 'sort'},
  {id: 'simple_multi_reverse', command: 'SimpleMultiTransform', label: '多选文本逆序排列', title: 'Reverse the order of selected texts', scope: 'selection-order', argument: 'reverse'},
  {id: 'simple_motion_quickfix', command: 'SimpleMotionQuickfix', label: '跳到可见的快速修复结果', title: 'Jump to visible quickfix entries', scope: 'motion-quickfix'},
  {id: 'simple_motion_locations', command: 'SimpleMotionLocations', label: '跳到可见的位置列表结果', title: 'Jump to visible locations', scope: 'motion-locations'},
  {id: 'simple_project_diagnostics', command: 'SimpleCCProjectDiagnostics', label: '汇总本地项目缓存的诊断', title: 'Collect diagnostics for the local project', scope: 'project-diagnostics'},
  {id: 'simple_git_hunk_list', command: 'SimpleGitHunkList', label: '将当前文件的改动块列入位置列表', title: 'List unstaged Git hunks in this window', scope: 'git-hunk-list'},
  {id: 'simple_git_project_hunks', command: 'SimpleGitProjectHunks', label: '列出项目未暂存改动块', title: 'List unstaged project Git hunks in quickfix', scope: 'git-grep'},
  {id: 'simple_markdown_task_list', command: 'SimpleMarkdownTaskList', label: '将未完成任务列入位置列表', title: 'List open Markdown tasks in this window', scope: 'markdown'},
  {id: 'simple_minimap_next_marker', command: 'SimpleMinimapNextMarker', label: '跳到下一个缩略图标记', title: 'Jump to next minimap marker', scope: 'minimap-nav'},
  {id: 'simple_minimap_prev_marker', command: 'SimpleMinimapPrevMarker', label: '跳到上一个缩略图标记', title: 'Jump to previous minimap marker', scope: 'minimap-nav'},
  {id: 'simple_plugin_retry', command: 'PlugRetry', label: '重试安装或更新失败的插件', title: 'Retry failed plugin installs or updates', scope: 'plugin-retry'},
  {id: 'simple_preview_copy_log', command: 'SimplePreviewCopyLog', label: '复制预览日志到剪贴板', title: 'Copy preview logs to clipboard', scope: 'clipboard'},
  {id: 'simple_motion_loclist', command: 'SimpleMotionLoclist', label: '将可见诊断导入窗口位置列表', title: 'Send visible diagnostics to location list', scope: 'visible-diagnostics'},
  {id: 'simple_markdown_next_task', command: 'SimpleMarkdownNextTask', label: '下一项未完成任务', title: 'Next open Markdown task', scope: 'markdown'},
  {id: 'simple_markdown_prev_task', command: 'SimpleMarkdownPrevTask', label: '上一项未完成任务', title: 'Previous open Markdown task', scope: 'markdown'},
  {id: 'simple_copy_paste_after', command: 'SimpleCopyPasteAfter', label: '在光标后粘贴剪贴板原文', title: 'Paste literal clipboard text after cursor', scope: 'edit'},
  {id: 'simple_multi_lines', command: 'SimpleMultiLines', label: '多选扩展到所在行的正文', title: 'Expand selections to trimmed lines', scope: 'selection-write'},
  {id: 'simple_multi_unique', command: 'SimpleMultiUnique', label: '按文本去重多选内容', title: 'Keep unique selections by text', scope: 'selection-edit-text'},
  {id: 'simple_motion_diagnostics', command: 'SimpleMotionDiagnostics', label: '跳转到可见诊断', title: 'Jump to visible diagnostics', scope: 'text'},
  {id: 'simple_motion_selections', command: 'SimpleMotionSelections', label: '跳转到可见多选位置', title: 'Jump to visible selections', scope: 'text'},
  {id: 'simple_edit_unicode', command: 'SimpleEditUnicode', label: '搜索并插入', title: 'Unicode 符号 Find and insert Unicode symbol', scope: 'edit', requires: 'finder'},
  {id: 'simple_copy_paste', command: 'SimpleCopyPaste', label: '粘贴剪贴板原文', title: 'Paste literal clipboard text', scope: 'edit'},
  {id: 'simple_pairs_surround', command: 'SimplePairsSurround', label: '包围单词或多选内容', title: 'Surround word or selections', scope: 'pairs'},
  {id: 'simple_pairs_change', command: 'SimplePairsChange', label: '更换外层括号或引号', title: 'Change enclosing pair', scope: 'pairs', prompt: '旧符号 新符号（如 ( [）', handler: 'simplepairs#Change'},
  {id: 'simple_pairs_unwrap', command: 'SimplePairsUnwrap', label: '移除外层括号或引号', title: 'Remove enclosing pair', scope: 'pairs', prompt: '要移除的符号', handler: 'simplepairs#Rewrap'},
  {id: 'simple_multi_search', command: 'SimpleMultiSearch', label: '多选上次搜索的匹配', title: 'Select last search matches', scope: 'last-search'},
  {id: 'simple_multi_filter', command: 'SimpleMultiFilter', label: '按模式筛选多选内容', title: 'Filter selections by pattern', scope: 'selection-edit-text', prompt: '保留匹配项（Vim 正则）', handler: 'simplemulti#Filter'},
  {id: 'simple_multi_copy', command: 'SimpleCopySelections', label: '复制多选内容到剪贴板', title: 'Copy selections to clipboard', scope: 'selections'},
  {id: 'simple_multi_comment', command: 'SimpleCommentSelections', label: '切换多选行的注释', title: 'Toggle comments on selected lines', scope: 'selection-comment'},
  {id: 'simple_multi_next_focus', command: 'SimpleMultiFocusNext', label: '聚焦下一处多选', title: 'Focus next selection', scope: 'selections'},
  {id: 'simple_multi_prev_focus', command: 'SimpleMultiFocusPrev', label: '聚焦上一处多选', title: 'Focus previous selection', scope: 'selections'},
  {id: 'simple_multi_linked', command: 'SimpleCCLinkedEdit', label: '多选语言服务关联文本', title: 'Select linked editing ranges', scope: 'select-code', feature: 'linked_editing'},
  {id: 'simple_multi_references', command: 'SimpleCCSelectReferences', label: '多选当前文件中的引用', title: 'Select symbol references', scope: 'select-code', feature: 'document_highlight'},
  {id: 'simple_multi_writes', command: 'SimpleCCSelectReferences', label: '多选符号写入位置', title: 'Select write references', scope: 'select-code', feature: 'document_highlight', argument: 'write'},
  {id: 'simple_editorconfig_explain', command: 'SimpleEditorConfigExplain', label: '追溯缩进规则来源', title: 'Explain EditorConfig overrides', scope: 'editorconfig'},
  {id: 'simple_editorconfig_all', command: 'SimpleEditorConfigReloadAll', label: '刷新本地文件的缩进规则', title: 'Refresh EditorConfig for all local buffers', scope: 'editorconfig-all'},
  {id: 'simple_markdown_tasks', command: 'SimpleMarkdownPickTask', label: '查找未完成的任务', title: 'Find open Markdown tasks', scope: 'markdown', requires: 'finder'},
  {id: 'simple_markdown_toggle_task', command: 'SimpleMarkdownToggleTask', label: '切换当前任务状态', title: 'Toggle Markdown task', scope: 'markdown-write'},
  {id: 'simple_minimap_quickfix', command: 'SimpleMinimapOverlay', label: '切换缩略图快速修复标记', title: 'Toggle minimap quickfix overlay', scope: 'text', argument: 'quickfix'},
  {id: 'simple_minimap_selections', command: 'SimpleMinimapOverlay', label: '切换缩略图多选标记', title: 'Toggle minimap selection overlay', scope: 'text', argument: 'selections'},
  {id: 'simple_git_grep_changed', command: 'SimpleGitGrepChanged', label: '搜索 Git 改动文件', title: 'Search changed and untracked files', scope: 'git-grep'},
  {id: 'simple_multi_from_quickfix', command: 'SimpleMultiFromQuickfix', label: '多选当前文件的搜索结果', title: 'Select quickfix matches in current file', scope: 'multi-qf'},
  {id: 'simple_multi_from_locations', command: 'SimpleMultiFromQuickfix', bang: '!', label: '多选当前文件的位置列表结果', title: 'Select location matches in current file', scope: 'multi-ll'},
  {id: 'simple_finder_windows', command: 'SimpleFinderWindows', label: '跨标签页搜索窗口', title: 'Find windows in all tabs', scope: 'windows'},
  {id: 'simple_git_pick_diff', command: 'SimpleGitPickDiff', label: '与分支或标签对比', title: 'Compare file with Git branch or tag', scope: 'git-compare', requires: 'validated-picker'},
  {id: 'simple_multi_increment', command: 'SimpleMultiAdjust', label: '多选整数加一', title: 'Increment selected integers', scope: 'selection-edit-text', requires: 'undo'},
  {id: 'simple_multi_decrement', command: 'SimpleMultiAdjust', label: '多选整数减一', title: 'Decrement selected integers', scope: 'selection-edit-text', argument: '-1', requires: 'undo'},
  {id: 'simple_edit_sort_field', command: 'SimpleEditSortField', label: '按字段自然排序', title: 'Sort lines by field', scope: 'edit', requires: 'undo'},
  {id: 'simple_edit_sort_field_desc', command: 'SimpleEditSortField', label: '按字段降序排列', title: 'Sort lines by field descending', scope: 'edit', bang: '!', requires: 'undo'},
  {id: 'simple_finder_related', command: 'SimpleFinderRelated', label: '查找配套测试与实现文件', title: 'Find related tests, source and header files', scope: 'local-project'},
  {id: 'simple_git_pick_log', command: 'SimpleGitPickLog', label: '搜索项目提交历史', title: 'Search Git commits in this repository', scope: 'git-local', requires: 'validated-picker'},
  {id: 'simple_git_pick_file_log', command: 'SimpleGitPickLog', label: '搜索当前文件的提交历史', title: 'Search Git commits for this file', scope: 'git-local', bang: '!', requires: 'validated-picker'},
  {id: 'simple_tree_filter_git', command: 'SimpleTreeFilterGit', label: '在文件树中只看 Git 改动', title: 'Filter tree to Git changes', scope: 'tree-git'},
  {id: 'simple_tree_filter_staged', command: 'SimpleTreeFilterGit', label: '在文件树中只看暂存文件', title: 'Filter tree to staged files', scope: 'tree-git', bang: '!'},
  {id: 'simple_next_project_diagnostic', command: 'SimpleCCNextProjectDiag', label: '跳到下一条项目诊断', title: 'Next diagnostic in project', scope: 'project-diagnostics'},
  {id: 'simple_prev_project_diagnostic', command: 'SimpleCCPrevProjectDiag', label: '跳到上一条项目诊断', title: 'Previous diagnostic in project', scope: 'project-diagnostics'},
  {id: 'simple_next_project_error', command: 'SimpleCCNextProjectDiag', label: '跳到下一个项目错误', title: 'Next error in project', scope: 'project-diagnostics', bang: '!'},
  {id: 'simple_prev_project_error', command: 'SimpleCCPrevProjectDiag', label: '跳到上一个项目错误', title: 'Previous error in project', scope: 'project-diagnostics', bang: '!'},
  {id: 'simple_multi_number', command: 'SimpleMultiNumber', label: '为多选区域连续编号', title: 'Number selections in document order', scope: 'selection-write', requires: 'undo'},
  {id: 'simple_edit_align', command: 'SimpleEditAlign', label: '按等号对齐多行', title: 'Align lines at the equals sign', scope: 'edit', requires: 'undo'},
  {id: 'simple_finder_changes', command: 'SimpleFinderChanges', label: '搜索项目编辑位置', title: 'Find recent project edit locations', scope: 'local-project'},
  {id: 'simple_treesitter_scope', command: 'TsHlPickScope', label: '选择当前作用域', title: 'Pick an enclosing scope', scope: 'treesitter', requires: 'finder'},
  {id: 'simple_edit_sort', command: 'SimpleEditSort', label: '自然排序所选行', title: 'Natural sort lines', scope: 'edit'},
  {id: 'simple_edit_sort_desc', command: 'SimpleEditSort', label: '自然降序排列', title: 'Sort lines descending', scope: 'edit', bang: '!'},
  {id: 'simple_edit_unique', command: 'SimpleEditUnique', label: '去除重复行', title: 'Remove duplicate lines', scope: 'edit'},
  {id: 'simple_key_prefixes', command: 'SimpleWhichKeyPrefixes', label: '检查快捷键前缀冲突', title: 'Inspect mapping prefix conflicts', scope: 'keys'},
  {id: 'simple_markdown_project_tasks', command: 'SimpleMarkdownProjectTasks', label: '搜索项目 Markdown 待办', title: 'Find project Markdown tasks', scope: 'local-project', requires: 'validated-picker'},
  {id: 'simple_markdown_project_all', command: 'SimpleMarkdownProjectTasks', label: '搜索项目全部 Markdown 任务', title: 'Find all project Markdown tasks', scope: 'local-project', bang: '!', requires: 'validated-picker'},
  {id: 'simple_motion_bookmark', command: 'SimpleMotionBookmark', label: '切换本行书签', title: 'Toggle line bookmark', scope: 'bookmarks'},
  {id: 'simple_motion_bookmark_next', command: 'SimpleMotionBookmarkNext', label: '下一个项目书签', title: 'Next project bookmark', scope: 'bookmarks'},
  {id: 'simple_motion_bookmark_prev', command: 'SimpleMotionBookmarkPrev', label: '上一个项目书签', title: 'Previous project bookmark', scope: 'bookmarks'},
  {id: 'simple_motion_bookmarks', command: 'SimpleMotionBookmarks', label: '将项目书签列入快速修复列表', title: 'Send project bookmarks to quickfix', scope: 'bookmarks'},
  {id: 'simple_motion_bookmark_locations', command: 'SimpleMotionBookmarks', label: '将项目书签列入位置列表', title: 'Send project bookmarks to locations', scope: 'bookmarks', bang: '!'},
  {id: 'simple_todos', command: 'VimrcTodos', label: '查找项目代码待办', title: 'Find project TODO FIXME comments', scope: 'todos'},
  {id: 'simple_window_zoom', command: 'VimrcZoom', label: '放大或还原当前分屏', title: 'Toggle window zoom', scope: 'zoom'},
  {id: 'simple_actions', command: 'VimrcActions', label: '搜索工作台动作', title: 'Search workbench actions', scope: 'launcher'},
  {id: 'simple_quick_open', command: 'VimrcGo', label: '快速导航', title: 'Quick open files, symbols, lines and actions', scope: 'launcher'},
  {id: 'simple_copy_snippet', command: 'SimpleCopySnippet', label: '复制带位置的代码片段', title: 'Copy code snippet with source location', scope: 'file'},
  {id: 'simple_multi_undo', command: 'SimpleMultiUndo', label: '撤销上次选区变化', title: 'Undo last selection change', scope: 'undo-selection'},
  {id: 'simple_multi_move_up', command: 'SimpleEditMoveUp', bang: '!', label: '多选行上移', title: 'Move selected lines up', scope: 'selection-shift'},
  {id: 'simple_multi_move_down', command: 'SimpleEditMoveDown', bang: '!', label: '多选行下移', title: 'Move selected lines down', scope: 'selection-shift'},
  {id: 'simple_multi_duplicate_up', command: 'SimpleEditDuplicateUp', bang: '!', label: '多选行向上复制', title: 'Duplicate selected lines above', scope: 'selection-shift'},
  {id: 'simple_multi_duplicate_down', command: 'SimpleEditDuplicateDown', bang: '!', label: '多选行向下复制', title: 'Duplicate selected lines below', scope: 'selection-shift'},
  {id: 'simple_workbench', command: 'VimrcWorkbench', label: '查看工作台集成状态', title: 'Inspect workbench integration', scope: 'any'},
  {id: 'simple_inspector', command: 'VimrcInspector', label: '切换当前文件侧栏', title: 'Show or hide file inspector', scope: 'inspector'},
  {id: 'definition', command: 'SimpleCCDefinition', label: '跳转到定义', title: 'Go to definition', scope: 'code'},
  {id: 'hover', command: 'SimpleCCHover', label: '查看悬浮文档', title: 'Show symbol documentation', scope: 'code'},
  {id: 'references', command: 'SimpleCCReferences', label: '查找引用', title: 'Find symbol references', scope: 'code'},
  {id: 'format', command: 'SimpleCCFormat', label: '格式化当前文件', title: 'Format current buffer', scope: 'write'},
]

# jterm_core reads only provided[:127] before applying its own
# allowlist (runtime/vim9/bridge.vim, WORKBENCH_ACTIONS and SEMANTICS).
# These IDs affect ordering only. Nothing here can enable a missing action.
const BRIDGE_IDS = {
  simple_files: 1, simple_buffers: 1, simple_grep: 1,
  simple_doc_pin: 1, simple_outline: 1, simple_rename: 1,
  simple_code_action: 1, simple_git_status: 1, simple_git_diff: 1,
  simple_git_hunk: 1, simple_markdown_preview: 1, simple_keys: 1,
  simple_workbench: 1, simple_diagnostics: 1, simple_next_diagnostic: 1,
  simple_previous_diagnostic: 1, simple_recent: 1, simple_tree_toggle: 1,
  simple_tree_reveal: 1, simple_terminal_toggle: 1, simple_terminal_new: 1,
  simple_terminal_next: 1, simple_terminal_previous: 1, simple_code_lens: 1,
  simple_code_lens_run: 1, simple_inlay_hints: 1, simple_implementation: 1,
  simple_type_definition: 1, simple_workspace_symbols: 1, simple_incoming_calls: 1,
  simple_outgoing_calls: 1, simple_supertypes: 1, simple_subtypes: 1,
  simple_signature_help: 1, simple_git_next_hunk: 1, simple_git_previous_hunk: 1,
  simple_git_stage_hunk: 1, simple_git_undo_hunk: 1, simple_git_blame: 1,
  simple_git_blame_line: 1, simple_git_history: 1, simple_plugin_status: 1,
  simple_plugin_check: 1, simple_plugin_install: 1, simple_plugin_update: 1,
  simple_plugin_stop: 1, simple_plugin_diff: 1, simple_plugin_profile: 1,
  simple_plugin_health: 1, simple_lsp_status: 1, simple_lsp_restart: 1,
  simple_lsp_log: 1, simple_tree_refresh: 1, simple_statusline_toggle: 1,
  simple_statusline_health: 1, simple_diagnostics_errors: 1, simple_next_error: 1,
  simple_previous_error: 1, simple_refresh_diagnostics: 1, simple_highlight_symbol: 1,
  simple_clear_highlights: 1, simple_terminal_send_line: 1, simple_terminal_list: 1,
  simple_terminal_health: 1,
  simple_quick_open: 1, simple_actions: 1, simple_problems: 1,
  simple_finder_windows: 1, simple_changes: 1, simple_window_zoom: 1,
  simple_todos: 1, simple_finder_related: 1, simple_finder_changes: 1,
  simple_compare_select: 1, simple_compare_show: 1, simple_compare_clear: 1,
  simple_disk_diff: 1, simple_git_pick_diff: 1, simple_git_pick_log: 1,
  simple_git_pick_file_log: 1, simple_git_review: 1, simple_git_review_staged: 1,
  simple_timeline: 1, simple_timeline_undo: 1, simple_next_project_diagnostic: 1,
  simple_prev_project_diagnostic: 1, simple_peek_definition: 1, simple_peek_references: 1,
  simple_rename_preview: 1, simple_format_preview: 1, simple_imports_preview: 1,
  simple_fix_preview: 1, simple_task_history: 1, simple_task_log: 1,
  simple_task_find: 1, simple_replace: 1,
  simple_test_nearest: 1, simple_test_file: 1, simple_test_project: 1, simple_test_last: 1,
  simple_test_results: 1, simple_test_next: 1, simple_test_prev: 1,
  simple_terminal_project: 1, simple_terminal_project_pick: 1, simple_terminal_pick: 1,
  simple_terminal_quickfix: 1, simple_task_run: 1, simple_task_stop: 1,
  simple_task_rerun_failed: 1, simple_task_quickfix: 1, simple_task_locations: 1,
  simple_git_project_hunks: 1, simple_project_diagnostics: 1, simple_treesitter_pick: 1,
  simple_remote: 1, simple_remote_recent: 1, simple_markdown_project_tasks: 1,
  simple_finder_quickfix: 1, simple_key_search: 1, simple_git_grep_changed: 1,
  definition: 1, hover: 1, references: 1, format: 1,
}

var roots: dict<dict<string>> = {}

def Flag(name: string, fallback: bool = true): bool
  var value = get(g:, name, fallback)
  if type(value) == v:t_bool
    return value
  endif
  return type(value) == v:t_number ? value != 0 : fallback
enddef

def BoundedString(value: any, limit: number): string
  if type(value) != v:t_string
    return ''
  endif
  # Metadata is plain text. Strip terminal/control bytes before it reaches a
  # GUI label or a scratch report; preserve Unicode and ordinary punctuation.
  return substitute(strcharpart(value, 0, limit), '[[:cntrl:]]', ' ', 'g')
enddef

def Count(value: any): number
  return type(value) == v:t_number ? min([1000000, max([0, value])]) : 0
enddef

def Dictionary(value: any): dict<any>
  return type(value) == v:t_dict ? value : {}
enddef

def Boolean(value: any): bool
  return type(value) == v:t_bool ? value : type(value) == v:t_number && value != 0
enddef

# Optional providers expose cached data; checking for an already defined
# function is essential here. Reading a GUI snapshot must never autoload a
# plugin, start a daemon, inspect checkouts, or create a progress window.
def Cached(name: string, args: list<any> = []): any
  if exists('*' .. name)
    try
      return call(name, args)
    catch
      return {}
    endtry
  endif
  return {}
enddef

def PluginState(): dict<any>
  var cached = Dictionary(Cached('simpleplug#WorkbenchState'))
  var known = Boolean(get(cached, 'known', false))
  return {
    available: exists(':PlugStatus') == 2,
    known: known,
    running: known && Boolean(get(cached, 'running', false)),
    operation: known ? BoundedString(get(cached, 'operation', ''), 32) : '',
    total: known ? Count(get(cached, 'total', 0)) : 0,
    completed: known ? Count(get(cached, 'completed', 0)) : 0,
    installed: known ? Count(get(cached, 'installed', 0)) : 0,
    updated: known ? Count(get(cached, 'updated', 0)) : 0,
    errors: known ? Count(get(cached, 'errors', 0)) : 0,
  }
enddef

def TreeVisible(): bool
  for buf in tabpagebuflist()
    if getbufvar(buf, '&filetype') ==# 'simpletree'
      return true
    endif
  endfor
  return false
enddef

def CachedHunks(): bool
  var git = Dictionary(get(b:, 'simplegit_status_dict', {}))
  return Count(get(git, 'added', 0)) + Count(get(git, 'changed', 0))
    + Count(get(git, 'removed', 0)) > 0
enddef

def FileBuffer(): bool
  return (&buftype ==# '' || &buftype ==# 'acwrite')
        && &filetype !~# '^\%(startify\|simple\|vimrcreport\)'
enddef

# Match SimpleMarkdown's supported filetypes without loading a plugin or
# starting its daemon while a host reads the action catalog. An explicit
# list (including []) replaces defaults, just as the provider's Setting().
def MarkdownBuffer(): bool
  if !FileBuffer()
    return false
  endif
  const defaults = ['markdown', 'markdown.pandoc', 'pandoc', 'rmd', 'vimwiki', 'ghmarkdown']
  var configured: any = get(g:, 'simplemarkdown_filetypes', defaults)
  var filetypes = type(configured) == v:t_list
    ? filter(copy(configured), (_, item) => type(item) == v:t_string) : defaults
  return index(filetypes, &filetype) >= 0
    || (&filetype ==# '' && bufname() =~? '\.\(md\|markdown\|mdown\|mkd\|mkdn\|rmd\|qmd\)$')
enddef

# Resolve only the fixed commands from this catalog; prefer the remote-aware
# wrapper when installed, which also handles ordinary local workspaces.
def ActionCommand(entry: dict<string>): string
  if !has_key(entry, 'fallback')
    return exists(':' .. entry.command) == 2 ? entry.command : ''
  endif
  var fallback = entry.fallback
  var fallback_available = exists(':' .. fallback) == 2
  if exists(':' .. entry.command) != 2
    return fallback_available ? fallback : ''
  endif
  if fallback_available
    return entry.command
  endif
  # A remote wrapper alone cannot service ordinary local buffers. Read only
  # its already-published connection state; never autoload or probe a host.
  var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
  var status = get(g:, 'simpleremote_status', 'disconnected')
  var ready = !empty(workspace) && type(status) == v:t_string
    && !empty(status) && status !=# 'disconnected' && status !~# '^connecting '
  if !ready
    return ''
  endif
  if entry.id ==# 'simple_tree_toggle'
    return empty(get(workspace, 'local_root', '')) ? entry.command : ''
  endif
  var remote = Dictionary(get(b:, 'vimrc_remote', {}))
  var path = get(remote, 'path', '')
  return entry.id ==# 'simple_tree_reveal' && bufname() =~# '^remote://'
    && type(path) == v:t_string && !empty(path) ? entry.command : ''
enddef

def g:VimrcSourceWorkspace(number: number = bufnr()): dict<any>
  var name = bufname(number)
  if name =~# '^remote://'
    var source = Dictionary(getbufvar(number, 'vimrc_remote', {}))
    var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
    var status = get(g:, 'simpleremote_status', '')
    var generation = get(source, 'generation', -1)
    var connection = get(workspace, 'id', -2)
    var path = get(source, 'path', '')
    var root = get(workspace, 'root', '')
    var uri = get(source, 'uri', '')
    if type(status) != v:t_string || empty(status) || status ==# 'disconnected'
        || status =~# '^connecting ' || empty(workspace)
        || type(generation) != v:t_number || generation < 0
        || type(connection) != v:t_number || generation != connection
        || type(path) != v:t_string || empty(path)
        || type(root) != v:t_string || root !~# '^/'
        || type(get(workspace, 'kind', 0)) != v:t_string || empty(workspace.kind)
        || type(get(workspace, 'target', 0)) != v:t_string || empty(workspace.target)
        || type(uri) != v:t_string || uri !=# name || name !=# 'remote://' .. path
        || (path !=# root && stridx(path, root ==# '/' ? '/' : substitute(root, '/\+$', '', '') .. '/') != 0)
      return {invalid: true}
    endif
    return workspace
  endif
  # An unproven acwrite/provider buffer is not local source evidence.
  return getbufvar(number, '&buftype') ==# '' ? {} : {invalid: true}
enddef

def TerminalRoot(): string
  return get(get(roots, string(win_getid()), {}), 'terminal', '')
enddef

def TerminalTarget(): dict<any>
  return Dictionary(Cached('simpleterminal#WorkbenchTarget',
    [TerminalRoot(), g:VimrcSourceWorkspace()]))
enddef

def LiveCode(entry: dict<string>, cache: dict<any>): bool
  if !has_key(cache, entry.feature)
    cache[entry.feature] = Boolean(Cached('simplecc#WorkbenchSupports', [entry.feature]))
  endif
  return cache[entry.feature]
enddef

# Read at most one row while building the menu. SimpleMulti checks every
# range and the exported revision again before it changes the active set.
def RestorableSelections(): bool
  var first = get(getloclist(0, {items: 0, idx: 1}), 'items', [])
  if empty(first)
    return false
  endif
  var data = Dictionary(get(first[0], 'user_data', {}))
  return Boolean(get(data, 'simplemulti', false))
    && get(data, 'winid', 0) is win_getid()
    && get(data, 'bufnr', 0) is bufnr()
    && get(data, 'changedtick', 0) is b:changedtick
enddef

def InScope(entry: dict<string>, cache: dict<any>): bool
  var scope = entry.scope
  if scope ==# 'zoom'
    return winnr('$') > 1 && empty(getcmdwintype())
  elseif scope ==# 'inspector'
    return cache.file && !&diff && g:VimrcLocalProjectSource()
  elseif scope ==# 'windows'
    return empty(get(g:, 'vimrc_remote_workspace', {})) && empty(get(g:, 'simpleremote_workspace', {}))
      && get(g:, 'simpleremote_status', '') !~# '^connecting '
  elseif scope ==# 'launcher'
    return has('popupwin')
  elseif scope ==# 'keys'
    return Flag('simplewhichkey_enable')
  elseif scope ==# 'local-project' || scope ==# 'bookmarks' || scope ==# 'todos'
    if !has_key(cache, 'local_project')
      cache.local_project = cache.file && g:VimrcLocalProjectSource()
    endif
    return cache.local_project && (scope !=# 'bookmarks' || has('signs'))
      && (scope !=# 'todos' || has('popupwin'))
  elseif stridx(scope, 'compare-') == 0
    if !has_key(cache, 'compare')
      cache.compare = g:VimrcCompareState()
    endif
    return cache.compare[strpart(scope, strlen('compare-'))]
  elseif scope ==# 'problems'
    return cache.file && has('popupwin') && exists('*simplecc#DiagnosticSnapshot')
      && !get(g:VimrcSourceWorkspace(), 'invalid', false)
  elseif scope ==# 'peek'
    return cache.file && g:VimrcCanPeek()
  elseif scope ==# 'rename-preview'
    return cache.file && g:VimrcCanRenamePreview()
  elseif stridx(scope, 'document-') == 0
    return cache.file && g:VimrcCanDocumentPreview(strpart(scope, strlen('document-')))
  elseif scope ==# 'git-local' || scope ==# 'git-compare'
    if scope ==# 'git-compare' && (!has('diff') || !has('job') || index(['', 'utf-8'], &fileencoding) < 0)
      return false
    endif
    var state = get(roots, string(win_getid()), {})
    return cache.file && g:VimrcLocalProjectSource() && !empty(get(state, 'git', ''))
      && get(state, 'existing', '') ==# expand('%:p')
  elseif scope ==# 'git-grep'
    return cache.file && g:VimrcLocalProjectSource(false)
      && !empty(get(get(roots, string(win_getid()), {}), 'git', ''))
  elseif scope ==# 'git-review'
    return g:VimrcCanReviewGit(get(get(roots, string(win_getid()), {}), 'git', ''))
  elseif scope ==# 'merge'
    return g:VimrcCanMerge() && (g:VimrcConflictSelected()
      || get(get(roots, string(win_getid()), {}), 'existing', '') ==# expand('%:p'))
  elseif scope ==# 'timeline' || scope ==# 'timeline-undo'
    return g:VimrcCanTimeline(scope ==# 'timeline-undo')
  elseif stridx(scope, 'restore-') == 0
    var kind = strpart(scope, strlen('restore-'))
    var entryRoot = get(roots, string(win_getid()), {})
    return !empty(get(entryRoot, 'existing', '')) && entryRoot.existing ==# expand('%:p')
      && (kind ==# 'disk' || !empty(get(entryRoot, 'git', ''))) && g:VimrcCanRestore(kind)
  elseif stridx(scope, 'replace-') == 0
    if !has_key(cache, 'replace')
      cache.replace = g:VimrcReplaceState()
    endif
    return cache.replace[strpart(scope, strlen('replace-'))]
  elseif stridx(scope, 'changes-') == 0
    if !has_key(cache, 'changes')
      cache.changes = g:VimrcChangesState()
    endif
    return cache.changes[strpart(scope, strlen('changes-'))]
  elseif stridx(scope, 'test-') == 0
    if !has_key(cache, 'tests')
      cache.tests = g:VimrcTestState()
    endif
    return get(cache.tests, strpart(scope, 5), false)
  elseif stridx(scope, 'task-') == 0
    if !has_key(cache, 'task')
      cache.task = g:VimrcTaskState()
    endif
    if scope ==# 'task-log'
      return cache.task.has_log
    elseif scope ==# 'task-history'
      return cache.task.has_history
    elseif scope ==# 'task-results'
      return cache.task.can_export
    elseif scope ==# 'task-failed'
      return !cache.task.running && get(cache.task, 'can_rerun_failed', false)
    elseif scope ==# 'task-stop'
      # The explicit :VimrcTaskStop command remains global.
      return get(cache.task, 'can_stop', false)
    endif
    return !cache.task.running && (scope ==# 'task-rerun' ? cache.task.can_rerun : cache.task.configured)
  elseif scope ==# 'marked'
    return Count(Cached('simpletree#MarkedCount')) > 0
  elseif scope ==# 'tree-cursor'
    return &filetype ==# 'simpletree'
  elseif scope ==# 'editorconfig-all'
    return Flag('simpleeditorconfig_enable')
  elseif scope ==# 'connected'
    var status = get(g:, 'simpleremote_status', '')
    return type(status) == v:t_string && !empty(status)
      && status !=# 'disconnected' && status !~# '^connecting '
      && !empty(Dictionary(get(g:, 'simpleremote_workspace', {})))
  elseif scope ==# 'remote-picker'
    return exists('*g:SimpleRemoteOpenWorkspace')
      && (exists('*g:SimpleRemoteRecentWorkspaces') || exists('*g:SimpleRemoteProfiles'))
  elseif scope ==# 'qf-history'
    return get(getqflist({nr: '$'}), 'nr', 0) > 0
  elseif scope ==# 'll-history'
    return get(getloclist(0, {nr: '$'}), 'nr', 0) > 0
  elseif scope ==# 'qf-source' || scope ==# 'll-source'
    return g:VimrcHasResultSource(scope ==# 'll-source')
  elseif scope ==# 'qf-delta'
    return get(getqflist({nr: 0}), 'nr', 0) > 1
  elseif scope ==# 'll-delta'
    return get(getloclist(0, {nr: 0}), 'nr', 0) > 1
  elseif scope ==# 'quickfix'
    return get(getqflist({size: 0}), 'size', 0) > 0
  elseif scope ==# 'loclist'
    return get(getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'tree'
    return TreeVisible()
  elseif scope ==# 'tree-quickfix' || scope ==# 'tree-locations'
    return get(scope ==# 'tree-quickfix' ? getqflist({size: 0}) : getloclist(0, {size: 0}), 'size', 0) > 0 && TreeVisible()
  elseif scope ==# 'tree-git'
    # SimpleTree checks the Git executable and root on explicit invocation.
    return has('job') && has('channel') && bufname() !~# '^\a[[:alnum:]+.-]*://'
      && TreeVisible() && empty(get(g:, 'simpleremote_workspace', {}))
      && empty(get(g:, 'vimrc_remote_workspace', {})) && g:VimrcProjectBuffer(bufnr())
      && get(g:, 'simpleremote_status', '') !~# '^connecting '
  elseif scope ==# 'tree-filtered'
    return TreeVisible() && (!empty(Cached('simpletree#FilterSource'))
      || Boolean(Cached('simpletree#GitFilterPending')))
  elseif scope ==# 'terminal-project'
    return Boolean(Cached('simpleterminal#HasProject', [TerminalRoot(), g:VimrcSourceWorkspace()]))
  elseif scope ==# 'plugin-retry'
    return Boolean(Cached('simpleplug#CanRetry'))
  elseif scope ==# 'plugin-failures'
    return Count(Cached('simpleplug#FailureCount')) > 0
  elseif scope ==# 'clipboard'
    return exists(':SimpleCopyYank') == 2 || exists('*simpleclipboard#CopyText')
  elseif scope ==# 'minimap-nav'
    return Boolean(Cached('simpleminimap#CanMoveMarker'))
  elseif scope ==# 'plugin-running' || scope ==# 'plugin-idle'
    if !has_key(cache, 'plugins')
      cache.plugins = PluginState()
    endif
    # Older managers guard concurrency themselves. Stop requires positive
    # evidence of a running job.
    return scope ==# 'plugin-running' ? cache.plugins.running : !cache.plugins.running
  elseif scope ==# 'preview-running'
    var preview = Dictionary(Cached('simplepreview#Status'))
    return BoundedString(get(preview, 'state', ''), 16) ==# 'running'
      || Boolean(get(preview, 'restart_pending', false))
  elseif scope ==# 'media-running' || scope ==# 'image' || scope ==# 'video'
    if !has_key(cache, 'media')
      var media = Dictionary(Cached('simplepreview_media#Status'))
      cache.media = BoundedString(get(media, 'state', 'idle'), 16)
    endif
    if scope ==# 'media-running'
      return cache.media ==# 'running'
    endif
    # SimplePreview checks the real path and player only on explicit launch.
    if !cache.file || &buftype !=# '' || &modified || bufname() =~# '^\a[[:alnum:]+.-]*://'
          || index(['idle', 'exited', 'failed'], cache.media) < 0
      return false
    endif
    return scope ==# 'image' ? bufname() =~? '\.\(png\|jpe\?g\|webp\|bmp\)$'
          : bufname() =~? '\.\(mp4\|m4v\|mov\|mkv\|webm\|avi\)$'
  endif

  if !cache.file
    return false
  endif
  if scope ==# 'file'
    return !empty(bufname())
  elseif scope ==# 'remote-loading' || scope ==# 'remote-clean'
    if bufname() !~# '^remote://' || get(g:VimrcSourceWorkspace(), 'invalid', false)
      return false
    endif
    var pending = Dictionary(get(b:, 'vimrc_remote_read', {}))
    return scope ==# 'remote-loading' ? Boolean(get(pending, 'reload', false))
      : empty(pending) && !&modified && &buftype ==# 'acwrite' && &modifiable && !&readonly
        && get(Dictionary(get(b:, 'vimrc_remote_write_state', {})), 'status', '') !=# 'pending'
  elseif scope ==# 'multi'
    return !empty(get(Dictionary(get(b:, 'simplemulti_state', {})), 'items', []))
  elseif get(b:, 'vimrc_large_file', 0)
    return false
  endif

  var writable = &modifiable && !&readonly
  if scope ==# 'text'
    return true
  elseif scope ==# 'visible-diagnostics'
    return exists('*simplecc#DiagnosticEntries') == 1
  elseif scope ==# 'multi-qf' || scope ==# 'multi-ll'
    return writable && get(scope ==# 'multi-qf' ? getqflist({size: 0}) : getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'motion-quickfix'
    return get(getqflist({size: 0}), 'size', 0) > 0
  elseif scope ==# 'motion-locations'
    return get(getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'undo-selection'
    return Boolean(Cached('simplemulti#CanUndoSelection'))
  elseif scope ==# 'selection-restore'
    return writable && RestorableSelections()
  elseif scope ==# 'project-diagnostics'
    return g:VimrcLocalProjectSource()
  elseif scope ==# 'git-hunk-list'
    var existing = get(get(roots, string(win_getid()), {}), 'existing', '')
    return !empty(existing) && existing ==# expand('%:p')
  elseif scope ==# 'edit'
    return writable
  elseif scope ==# 'local-text'
    return &buftype ==# '' && bufname() !~# '^\a[[:alnum:]+.-]*://'
  elseif scope ==# 'terminal-local'
    return &buftype ==# '' && empty(g:VimrcSourceWorkspace()) && !empty(TerminalTarget())
  elseif scope ==# 'pairs'
    var disabled = get(g:, 'simplepairs_disabled_filetypes', [])
    return writable && !&paste && !get(b:, 'simplepairs_disable', false)
      && (type(disabled) != v:t_list || index(disabled, &filetype) < 0)
  elseif scope ==# 'last-search'
    return writable && !empty(@/)
  elseif scope ==# 'selections' || stridx(scope, 'selection-') == 0
    if !has_key(cache, 'selections')
      cache.selections = Dictionary(Cached('simplemulti#Summary'))
    endif
    if empty(cache.selections)
      return false
    endif
    if scope ==# 'selection-shift'
      return writable && exists('*simplemulti#EditLines')
        && !empty(maparg('<Plug>(simpleedit-move-selections-up)', 'n'))
    endif
    if scope ==# 'selection-name'
      if !writable || get(cache.selections, 'kind', '') ==# 'vertical'
        return false
      endif
      var names = Cached('simplemulti#CompleteTransform', ['snake', '', 0])
      return type(names) == v:t_list && index(names, 'snake') >= 0
    endif
    if scope ==# 'selection-order'
      if !writable || get(cache.selections, 'kind', '') ==# 'vertical'
          || Count(get(cache.selections, 'count', 0)) < 2
        return false
      endif
      var choices = Cached('simplemulti#CompleteTransform', ['sort', '', 0])
      return type(choices) == v:t_list && index(choices, 'sort') >= 0
    endif
    if scope ==# 'selection-text' || scope ==# 'selection-edit-text'
      return (scope ==# 'selection-text' || writable)
        && get(cache.selections, 'kind', '') !=# 'vertical'
    endif
    return scope ==# 'selections'
      || (writable && (scope ==# 'selection-write' || stridx(&commentstring, '%s') >= 0))
  elseif scope ==# 'select-code'
    return writable && !empty(&filetype) && !empty(bufname())
      && exists('*simplemulti#SelectRanges') && LiveCode(entry, cache)
  elseif scope ==# 'comment'
    return writable && stridx(&commentstring, '%s') >= 0
  elseif scope ==# 'editorconfig'
    return !empty(bufname()) && Flag('simpleeditorconfig_enable')
      && (&buftype ==# '' || (bufname() =~# '^remote://' && Flag('simpleeditorconfig_remote')
        && !get(g:VimrcSourceWorkspace(), 'invalid', false)))
  elseif scope ==# 'markdown' || scope ==# 'markdown-write'
    if !has_key(cache, 'markdown')
      cache.markdown = MarkdownBuffer()
    endif
    return cache.markdown && (scope !=# 'markdown-write' || writable)
  elseif scope ==# 'terminal_send'
    var text = getline('.')
    return strlen(text) <= 4096 && !empty(trim(text))
      && substitute(text, "\t", '', 'g') !~# '[[:cntrl:]]'
      && !empty(TerminalTarget())
  elseif scope ==# 'hunk' || scope ==# 'hunk-write'
    # Navigation follows cached live hunks, including unsaved edits.
    return !empty(bufname()) && CachedHunks()
      && (scope !=# 'hunk-write' || (!&modified && writable && &buftype ==# ''))
  endif

  if empty(&filetype)
    return false
  endif
  if scope ==# 'treesitter'
    var types: any = get(g:, 'simpletreesitter_auto_enable_filetypes', [])
    return !get(b:, 'simpletreesitter_disable', 0)
      && (type(types) == v:t_string ? types ==# &filetype : type(types) == v:t_list && index(types, &filetype) >= 0)
  elseif scope ==# 'errors'
    var diagnostics = Dictionary(get(b:, 'simplecc_diag_counts', {}))
    return Count(get(diagnostics, 'error', 0)) > 0
  elseif scope ==# 'live_code'
    return LiveCode(entry, cache)
  endif
  return scope ==# 'code' || (scope ==# 'write' && writable)
enddef

# A single pass shares the availability of each scope, including the manager
# and preview snapshots. Dispatch always starts a fresh pass. Live LSP actions
# depend on individual server features, so they cannot share a single result.
def AvailableActions(entries: list<dict<string>> = ACTIONS, cache: dict<any> = {}): list<dict<string>>
  if !Flag('vimrc_workbench_enable')
    return []
  endif
  var disabled: any = get(g:, 'vimrc_workbench_disabled_actions', [])
  var filter_ids = type(disabled) == v:t_list && !empty(disabled)
  var allowed: dict<bool> = {any: true}
  var finder = exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
  var result: list<dict<string>> = []
  cache.file = FileBuffer()
  for entry in entries
    if filter_ids && index(disabled, entry.id) >= 0
      continue
    endif
    var requires = get(entry, 'requires', '')
    if (requires ==# 'undo' && &undolevels < 0)
        || (!finder && requires ==# 'finder')
        || (requires ==# 'validated-picker' && (!finder || !Flag('simplefinder_pick_validate', false)))
        || (requires ==# 'clipboard' && !exists('*simpleclipboard#CopyToSystemClipboard')
          && exists(':SimpleCopyYank') != 2)
      continue
    endif
    var command = ActionCommand(entry)
    if empty(command)
      continue
    endif
    # Selection actions have stronger write guards than highlighting, even
    # when the language server feature is the same.
    var key = has_key(entry, 'feature') ? entry.scope .. ':' .. entry.feature : entry.scope
    if !has_key(allowed, key)
      allowed[key] = InScope(entry, cache)
    endif
    if allowed[key]
      # Resolve each command once per catalog read. A fallback must never
      # overwrite the private wrapper preference for future dispatches.
      add(result, command ==# entry.command ? entry : extend(copy(entry), {command: command}))
    endif
  endfor
  return result
enddef

# Reading a snapshot never probes the filesystem or starts a plugin daemon.
# Project discovery is refreshed only at workspace/window lifecycle events.
def RefreshRoot()
  if !Flag('vimrc_workbench_enable')
    return
  endif
  var key = string(win_getid())
  if FileBuffer() || !has_key(roots, key)
    var project = BoundedString(g:VimrcProjectRoot(), 4096)
    var local = g:VimrcLocalSource()
    var file = local ? expand('%:p') : ''
    # A global remote connection can override the workbench's project root
    # while the current file still belongs to a local terminal.
    var terminal = project
    if &buftype !=# '' || bufname() =~# '^\a[[:alnum:]+.-]*://'
      terminal = ''
    elseif !empty(get(g:, 'simpleremote_workspace', {}))
      terminal = BoundedString(g:VimrcProjectRoot('', true), 4096)
    endif
    roots[key] = {project: project, terminal: terminal, git: local ? g:VimrcGitRoot(project) : '',
      existing: local && getftype(file) ==# 'file' ? file : ''}
  endif
enddef

def OnWrite()
  if get(get(roots, string(win_getid()), {}), 'existing', '') !=# expand('%:p')
    RefreshRoot()
  endif
enddef

def ForgetWindow(window: string)
  if has_key(roots, window)
    remove(roots, window)
  endif
enddef

def g:VimrcCachedRoot(): string
  return get(get(roots, string(win_getid()), {}), 'project', '')
enddef

def g:VimrcWorkbenchGit(): dict<any>
  var git = Dictionary(get(b:, 'simplegit_status_dict', {}))
  return {
    head: BoundedString(get(git, 'head', ''), 128),
    ahead: Count(get(git, 'ahead', 0)), behind: Count(get(git, 'behind', 0)),
    added: Count(get(git, 'added', 0)), changed: Count(get(git, 'changed', 0)),
    removed: Count(get(git, 'removed', 0)),
  }
enddef

def CaptureState(): dict<any>
  var diagnostics = Dictionary(get(b:, 'simplecc_diag_counts', {}))
  var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
  var remote_status = get(g:, 'simpleremote_status', 'disconnected')
  var connected = !empty(workspace) && type(remote_status) == v:t_string
        && remote_status !=# 'disconnected' && remote_status !~# '^connecting '
  var kind = BoundedString(get(workspace, 'kind', ''), 32)
  var target = BoundedString(get(workspace, 'target', ''), 224)
  return {
    provider: 'simple',
    root: g:VimrcCachedRoot(),
    native: Flag('jterm_vim9_connected', false),
    large_file: !!get(b:, 'vimrc_large_file', 0),
    git: g:VimrcWorkbenchGit(),
    diagnostics: {
      error: Count(get(diagnostics, 'error', 0)),
      warning: Count(get(diagnostics, 'warning', 0)),
      info: Count(get(diagnostics, 'info', 0)),
      hint: Count(get(diagnostics, 'hint', 0)),
    },
    remote: {
      connected: connected,
      label: connected ? kind .. ':' .. target : '',
      root: connected ? BoundedString(get(workspace, 'root', ''), 4096) : '',
    },
    lsp: {
      available: exists(':SimpleCC') == 2,
      status: BoundedString(get(g:, 'simplecc_status', ''), 256),
    },
    plugins: PluginState(),
    task: Dictionary(Cached('g:VimrcTaskSummary')),
    tree: {
      available: exists(':SimpleTree') == 2 || exists(':SimpleRemoteTree') == 2,
      visible: TreeVisible(),
      root: BoundedString(Cached('simpletree#GetRoot'), 4096),
    },
    statusline: {
      available: exists(':SimpleLineToggle') == 2,
      enabled: Boolean(Cached('simpleline#IsEnabled')),
    },
  }
enddef

# These hooks are the optional jterm_core contract. They also work in
# ordinary Vim; an inherited JTERM_VIM9_ADDR alone never claims a connection.
var by_id: dict<dict<string>> = {}

# The bridge requests the whole catalog. The quick-open router needs only
# a few IDs. Cache just the private definitions, never the result of an
# availability check (which depends on the live buffer and providers).
def g:VimrcWorkbenchCapabilities(only: list<string> = []): list<string>
  if !empty(only)
    if empty(by_id)
      for entry in ACTIONS
        by_id[entry.id] = entry
      endfor
    endif
    var candidates: list<dict<string>> = []
    for id in only
      if has_key(by_id, id)
        add(candidates, by_id[id])
      endif
    endfor
    return mapnew(AvailableActions(candidates), (_, entry) => entry.id)
  endif
  var offered = mapnew(AvailableActions(), (_, entry) => entry.id)
  if len(offered) <= 128
    return offered
  endif
  var bridge: list<string> = []
  var local: list<string> = []
  for id in offered
    add(has_key(BRIDGE_IDS, id) ? bridge : local, id)
  endfor
  return extend(bridge, local)
enddef

# Index the fixed set of possible shortcut targets, including commands
# that only become available later. Do not run any availability probes here.
def g:VimrcShortcutTargets(): dict<bool>
  var targets: dict<bool> = {}
  for entry in ACTIONS
    targets['<Cmd>VimrcAction ' .. entry.id .. '<CR>'] = true
    if entry.id !=# 'simple_terminal_send_line'
      var suffix = trim(get(entry, 'bang', '') .. ' ' .. get(entry, 'argument', ''), ' ', 2) .. '<CR>'
      targets['<Cmd>' .. entry.command .. suffix] = true
      if has_key(entry, 'fallback')
        targets['<Cmd>' .. entry.fallback .. suffix] = true
      endif
    endif
  endfor
  return targets
enddef

# Return presentation data only. Callers must dispatch via the ID, which is
# resolved again against the private catalog and the current editing context.
def g:VimrcWorkbenchActions(): list<dict<string>>
  return mapnew(AvailableActions(), (_, entry) => ({
    id: entry.id, label: entry.label, title: entry.title, command: entry.command .. get(entry, 'bang', ''),
    argument: get(entry, 'argument', ''),
  }))
enddef

def g:VimrcWorkbenchState(): dict<any>
  return Flag('vimrc_workbench_enable') ? CaptureState() : {}
enddef

# exists() deliberately avoids autoloading or starting a provider on read.
def g:VimrcWorkbenchDiagnostics(): dict<any>
  if !Flag('vimrc_workbench_enable') || !FileBuffer()
        || !exists('*simplecc#DiagnosticSnapshot')
    return {items: [], total: 0}
  endif
  try
    var snapshot: any = call('simplecc#DiagnosticSnapshot', [bufnr()])
    return type(snapshot) == v:t_dict ? snapshot : {items: [], total: 0}
  catch
    return {items: [], total: 0}
  endtry
enddef

def g:VimrcWorkbenchDidRun()
  # A channel callback can open a mapping:false picker in the middle of
  # a mapped Normal-mode read. Restart that read before the first real
  # key, so a prefix like z reaches the filter as text, not a mapping.
  if g:VimrcNativeIde() && mode() ==# 'n' && has('popupwin')
    for id in popup_list()
      if get(popup_getpos(id), 'visible', 0) && !get(popup_getoptions(id), 'mapping', 1)
        feedkeys("\<Ignore>", 'in')
        break
      endif
    endfor
  endif
  # In particular, a SimpleLine toggle has no provider event of its own.
  # Tell native hosts to refresh once; do not add a polling timer.
  if exists('#User#VimrcWorkbenchChanged')
    try
      silent doautocmd <nomodeline> User VimrcWorkbenchChanged
    catch
      g:VimrcWarn('动作已执行，工作台刷新失败 ' .. v:exception)
    endtry
  endif
enddef

def g:VimrcWorkbenchAction(action: string, diagnostic: dict<any> = {}): bool
  for entry in ACTIONS
    if entry.id ==# action
      if empty(AvailableActions([entry]))
        throw '[vimrc] Workbench action is unavailable in this buffer: ' .. action
      endif
      if action ==# 'simple_git_undo_hunk'
        var source = [bufnr(), win_getid(), b:changedtick, line('.'), col('.')]
        if confirm('[SimpleGit] Discard the saved Git hunk at the cursor?', "&Cancel\n&Discard", 1) != 2
          return false
        endif
        if source !=# [bufnr(), win_getid(), b:changedtick, line('.'), col('.')]
            || empty(AvailableActions([entry]))
          throw '[vimrc] The source changed during confirmation; reopen the action menu'
        endif
      endif
      if !empty(diagnostic)
        if !exists('*simplecc#DiagnosticCurrent') || !call('simplecc#DiagnosticCurrent', [diagnostic, bufnr()])
          throw '[vimrc] 诊断已变化，请重新打开问题面板'
        elseif action ==# 'simple_code_action'
          if !call('simplecc#CodeActionForDiagnostic', [diagnostic])
            return false
          endif
        elseif action ==# 'simple_fix_preview'
          if !g:VimrcDocumentPreview('fix', 0, 0, diagnostic)
            return false
          endif
        else
          throw '[vimrc] 此操作不接受诊断'
        endif
      elseif has_key(entry, 'result')
        if !g:VimrcResultAction(entry.stack ==# 'll', entry.result)
          return false
        endif
      elseif has_key(entry, 'refine')
        if !g:VimrcRefineResults(entry.scope ==# 'loclist', entry.refine ==# 'files')
          return false
        endif
      elseif has_key(entry, 'prompt')
        # Prompt values are data. In particular a Vim pattern can contain
        # quotes, command separators and backslashes. Never :execute it.
        var origin = [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.')]
        # A selection can change without changing text. SimpleMulti increments
        # the revision even if the user restores the same spans before Enter.
        var revision = get(b:, 'simplemulti_revision', 0)
        var value = input(entry.prompt .. ' ')
        if empty(value)
          return false
        endif
        if origin !=# [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.')]
            || (action ==# 'simple_multi_filter' && revision != get(b:, 'simplemulti_revision', 0))
            || empty(AvailableActions([entry]))
          throw '[vimrc] 输入期间源文件或选区已变化，请重新执行'
        endif
        if action ==# 'simple_multi_filter'
          if !call(entry.handler, [value])
            return false
          endif
        else
          call(entry.handler, [value])
        endif
      elseif action ==# 'simple_terminal_send_line'
        call('simpleterminal#SendWorkbenchLine',
          [TerminalRoot(), g:VimrcSourceWorkspace(), getline('.')])
      elseif action ==# 'simple_inspector'
        if !g:VimrcInspector()
          return false
        endif
      elseif stridx(entry.scope, 'test-') == 0
        if !g:VimrcTest(strpart(entry.scope, 5))
          return false
        endif
      elseif action ==# 'simple_task_run' || action ==# 'simple_task_rerun'
        if !g:VimrcStartTask(action ==# 'simple_task_rerun')
          return false
        endif
      elseif entry.scope ==# 'task-failed'
        if !g:VimrcRerunFailedTask()
          return false
        endif
      elseif entry.scope ==# 'task-stop'
        # The file may have moved since the cached root was published.
        if g:VimrcProjectRoot('', true) !=# g:VimrcTaskState().root
          return false
        endif
        VimrcTaskStop
      elseif entry.scope ==# 'multi-qf' || entry.scope ==# 'multi-ll'
        if !call('simplemulti#FromQuickfix', [entry.scope ==# 'multi-ll'])
          return false
        endif
      elseif entry.scope ==# 'terminal-project'
        if !call('simpleterminal#Project', ['', action ==# 'simple_terminal_project_pick'])
          return false
        endif
      elseif action ==# 'simple_todos'
        if !g:VimrcTodos()
          return false
        endif
      elseif action ==# 'simple_task_find'
        if !g:VimrcTaskFind()
          return false
        endif
      elseif entry.scope ==# 'task-history'
        if !g:VimrcTaskHistory()
          return false
        endif
      elseif entry.scope ==# 'task-results'
        if !g:VimrcTaskResults(action ==# 'simple_task_locations')
          return false
        endif
      elseif action ==# 'simple_replace'
        if !g:VimrcReplacePrompt()
          return false
        endif
      elseif action ==# 'simple_changes' || action ==# 'simple_changes_replace'
        if !g:VimrcOpenChanges(action ==# 'simple_changes_replace')
          return false
        endif
      elseif action ==# 'simple_compare_select' || action ==# 'simple_compare_show'
        if !g:VimrcCompare(action ==# 'simple_compare_select')
          return false
        endif
      elseif action ==# 'simple_window_zoom'
        if !g:VimrcZoom()
          return false
        endif
      elseif action ==# 'simple_disk_diff'
        if !g:VimrcDiskDiff()
          return false
        endif
      elseif action ==# 'simple_rename_preview'
        if !g:VimrcRenamePreview()
          return false
        endif
      elseif stridx(entry.scope, 'document-') == 0
        if !g:VimrcDocumentPreview(strpart(entry.scope, strlen('document-')))
          return false
        endif
      elseif entry.scope ==# 'peek'
        if !g:VimrcPeek(entry.argument)
          return false
        endif
      elseif entry.scope ==# 'git-review'
        if !g:VimrcGitReview(get(entry, 'argument', ''))
          return false
        endif
      elseif entry.scope ==# 'merge'
        if !g:VimrcMerge()
          return false
        endif
      elseif entry.scope ==# 'timeline' || entry.scope ==# 'timeline-undo'
        if !g:VimrcTimeline(get(entry, 'argument', ''))
          return false
        endif
      elseif stridx(entry.scope, 'restore-') == 0
        if !g:VimrcRestore(get(entry, 'argument', ''))
          return false
        endif
      else
        execute ActionCommand(entry) .. get(entry, 'bang', '') .. (has_key(entry, 'argument') ? ' ' .. entry.argument : '')
      endif
      g:VimrcWorkbenchDidRun()
      return true
    endif
  endfor
  throw '[vimrc] Unknown workbench action: ' .. action
enddef

def CompleteAction(lead: string, _line: string, _position: number): list<string>
  return filter(g:VimrcWorkbenchCapabilities(), (_, action) => stridx(action, lead) == 0)
enddef

# Match the five native launchers. Other rows only preselect an action in
# the palette, so Enter in a read-only report never writes or runs a task.
const REPORT_VIEWS = [
  ['simple_quick_open', 'f Quick Open'], ['simple_actions', '> Actions'],
  ['simple_buffers', '% Buffers'], ['simple_problems', '= Problems'],
  ['simple_finder_windows', '~ Windows'],
  ['simple_changes', 'c Changes'],
  ['simple_inspector', 'i Inspector'],
]

# :close alone can focus a neighbouring split instead of the window that
# opened the report. A cancelled report must never reload a replaced buffer.
def CloseReport()
  var source = b:vimrc_workbench_source
  var buffer = b:vimrc_workbench_buffer
  var report = win_getid()
  close
  if win_getid() != report && win_id2win(source) > 0 && winbufnr(source) == buffer
    win_gotoid(source)
  endif
enddef

# A report is a separate scratch window. Never search or run a provider
# against that buffer, or against a source window reused for another file.
def FromReport(view: string = '')
  var actions = get(b:, 'vimrc_workbench_rows', [])
  if empty(view) && line('.') < b:vimrc_workbench_first
    return
  endif
  var action = empty(view) ? get(actions, line('.') - b:vimrc_workbench_first, '') : view
  if empty(action) || index(actions, action) < 0
    return
  endif
  var source = get(b:, 'vimrc_workbench_source', 0)
  var buffer = get(b:, 'vimrc_workbench_buffer', -1)
  var original = b:vimrc_workbench_origin
  if source <= 0 || win_id2win(source) == 0 || winbufnr(source) != buffer
      || original !=# [getbufvar(buffer, 'changedtick')] + getcurpos(source)[1 : 2]
    g:VimrcWarn('源窗口、内容或光标已变化，请重新打开工作台')
    return
  endif
  CloseReport()
  if win_getid() != source || bufnr() != buffer
      || original !=# [b:changedtick, line('.'), col('.')]
      || empty(g:VimrcWorkbenchCapabilities([action]))
    g:VimrcWarn('来源或动作已变化，请重新打开工作台')
    return
  endif
  try
    if !empty(view) || action ==# 'simple_actions'
      g:VimrcWorkbenchAction(action)
    else
      g:VimrcOpenActions(action)
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def g:VimrcWorkbenchReport()
  var source = get(b:, 'vimrc_workbench_source', 0)
  if source > 0 && win_id2win(source) > 0
    win_gotoid(source)
  endif
  RefreshRoot()
  var state = CaptureState()
  var render_protocol: any = get(g:, 'jterm_vim9_render_protocol', 0)
  var native_popups = state.native && type(render_protocol) == v:t_number && render_protocol >= 6
  var native_cards = state.native && Flag('jterm_vim9_popup_cards', false)
    && Flag('simplecc_popup_cards')
  # This is an explicit, authenticated capability. Older protocol-6 bridges
  # support popups but still fall back for every virtual text property.
  var native_after = state.native && Flag('jterm_vim9_virtual_text_after', false)
  var native_inline = state.native && Flag('jterm_vim9_virtual_text_inline', false)
  var native_wrap = state.native && type(render_protocol) == v:t_number && render_protocol >= 9
  var available = AvailableActions(ACTIONS, {plugins: state.plugins})
  var origin = win_getid()
  var source_buffer = bufnr()
  var source_position = [b:changedtick, line('.'), col('.')]
  var action_ids = mapnew(available, (_, entry) => entry.id)
  var views = filter(copy(REPORT_VIEWS), (_, item) => index(action_ids, item[0]) >= 0)
  var lines = [
    'Simple Workbench — Enter to inspect an action  ·  q close',
    join(mapnew(views, (_, item) => item[1]), '   '),
    '',
    'Integration: ' .. (Flag('vimrc_workbench_enable') ? 'enabled' : 'disabled'),
    'Terminal: ' .. (empty(g:VimrcTerminalHost()) ? 'other / unspecified' : g:VimrcTerminalHost()),
    'Render protocol: ' .. (state.native && type(render_protocol) == v:t_number && render_protocol > 0
      ? string(render_protocol) : 'not negotiated'),
    'Quick open: :VimrcGo  ·  : line   > actions   @ document   # project   = problems   + changes   & results   ^ TODO',
    "            ~ windows   , edits   * related   ] compare   $ commits   ; tasks   ! text   % buffers   ' recent   ? keys",
    'Editor: ' .. (state.native ? 'authenticated native Vim bridge' : 'ordinary Vim / bridge disconnected'),
    'Popups: ' .. (native_popups ? 'native text surfaces from opted-in plugins; complex popups use Vim compatibility'
      : 'Vim compatibility view'),
    'LSP cards: ' .. (native_cards ? 'native rounded documentation cards; Ctrl-F/Ctrl-B scroll, Space lq closes'
      : 'classic popup presentation'),
    'Virtual text: ' .. (native_after ? 'native after-line CodeLens and diagnostics'
      : 'Vim compatibility view'),
    'Inline hints: ' .. (native_inline ? 'native single-line hints in nowrap views; complex layouts use Vim compatibility'
      : 'Vim compatibility view'),
    'Soft wrap: ' .. (native_wrap ? 'native wrapped rows with smoothscroll; virtual text on long lines uses Vim compatibility'
      : state.native ? 'nowrap native view; this host predates native wrapped rows' : 'Vim view'),
    'Workspace: ' .. state.root,
    'Buffer: ' .. BoundedString(bufname(), 4096),
    'Large file: ' .. (state.large_file ? 'protected' : 'no'),
    'Git: ' .. (empty(state.git.head) ? 'no cached branch' : state.git.head)
      .. printf('  +%d ~%d -%d  ahead %d / behind %d', state.git.added,
        state.git.changed, state.git.removed, state.git.ahead, state.git.behind),
    printf('Diagnostics: %d errors / %d warnings / %d info / %d hints',
      state.diagnostics.error, state.diagnostics.warning,
      state.diagnostics.info, state.diagnostics.hint),
    'Remote: ' .. (state.remote.connected ? state.remote.label .. '  ' .. state.remote.root : 'disconnected'),
    'Project task: ' .. (empty(state.task) ? 'none'
      : state.task.phase ==# 'idle' ? 'ready · :VimrcTask'
      : printf('#%d %s [%s] · :VimrcTaskLog', state.task.id, state.task.name, state.task.phase)),
    'SimpleCC: ' .. (!state.lsp.available ? 'unavailable'
      : empty(state.lsp.status) ? 'no server status published' : state.lsp.status),
    'SimplePlug: ' .. (!state.plugins.available ? 'unavailable'
      : !state.plugins.known ? 'state unknown — update SimplePlug for live progress'
      : empty(state.plugins.operation) ? 'ready; no operation in this session'
      : printf('%s%s  %d/%d completed  %d installed / %d updated / %d errors',
        state.plugins.operation, state.plugins.running ? ' running' : ' finished',
        state.plugins.completed, state.plugins.total, state.plugins.installed,
        state.plugins.updated, state.plugins.errors)),
    'SimpleTree: ' .. (!state.tree.available ? 'unavailable'
      : (state.tree.visible ? 'visible' : 'closed')
        .. (empty(state.tree.root) ? '' : '  ' .. state.tree.root)),
    'SimpleLine: ' .. (!state.statusline.available ? 'unavailable'
      : state.statusline.enabled ? 'enabled' : 'disabled'),
    '',
    'Available actions for the source buffer:',
    'Press Enter on a row to review it in the source window.',
    '',
  ]
  # The render protocol is independent of Quick Open support. A disconnected
  # or remote session can still use the ordinary Vim pickers above.
  if state.native && !state.remote.connected && Flag('jterm_vim9_quick_results', false)
      && index(action_ids, 'simple_quick_open') >= 0 && exists('*g:VimrcWorkbenchQuery')
    var filters: list<string> = []
    if index(action_ids, 'simple_buffers') >= 0
      add(filters, '%name')
    endif
    if index(action_ids, 'simple_problems') >= 0
      add(filters, '=text')
    endif
    if Flag('jterm_vim9_quickfix_results', false) && g:VimrcWorkbenchResultsV2()
        && index(action_ids, 'simple_finder_quickfix') >= 0
      add(filters, '&text')
    endif
    if !empty(filters)
      insert(lines, 'Native results: Ctrl+Shift+P  ' .. join(filters, '  ') .. '  ·  Ctrl-O back', 2)
    endif
  endif
  var first_action = len(lines) + 1
  for entry in available
    add(lines, printf('  %-30s %s', entry.id, entry.title))
  endfor
  if empty(available)
    add(lines, '  none — integration is disabled or no provider is available')
  endif
  extend(lines, ['', 'Counts read plugin caches; Git/diagnostic zero may mean the provider has not reported yet.',
    'SimplePlug counts belong to the current/last operation, not the installed plugin inventory.',
    'Space P: s status / c check / i install / u update / x stop / d diff / p profile / h health.',
    'Git navigation uses cached buffer hunks, including unsaved edits.',
    'Git stage/discard require a saved writable file and cached hunks; discard asks for confirmation.',
    'Existing Space leader bindings still call your simple* plugins directly.'])

  # Each tab owns its visible report. Jumping to another tab's report
  # would make the captured source window unreachable to FromReport().
  var report = 0
  for info in getwininfo()
    if info.tabnr == tabpagenr() && getbufvar(info.bufnr, 'vimrc_workbench_report', false)
      report = info.winid
      break
    endif
  endfor
  if report > 0
    win_gotoid(report)
  else
    botright new
    # Do not reuse a real file that happens to have the same display name.
    var names = getbufinfo()->mapnew((_, info) => info.name)
    var name = '[simple-workbench]'
    var suffix = 1
    while index(names, fnamemodify(name, ':p')) >= 0
      name = '[simple-workbench-' .. suffix .. ']'
      suffix += 1
    endwhile
    execute 'file ' .. fnameescape(name)
    b:vimrc_workbench_report = true
  endif
  b:vimrc_workbench_source = origin
  b:vimrc_workbench_buffer = source_buffer
  b:vimrc_workbench_origin = source_position
  b:vimrc_workbench_rows = action_ids
  b:vimrc_workbench_first = first_action
  setlocal modifiable
  silent! :%delete _
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
  setlocal filetype=vimrcreport nowrap nonumber norelativenumber nolist signcolumn=no
  setlocal foldmethod=manual nofoldenable
  setline(1, lines)
  setlocal nomodified nomodifiable
  nnoremap <buffer> <silent> q <ScriptCmd>CloseReport()<CR>
  nnoremap <buffer> <silent> f <ScriptCmd>FromReport('simple_quick_open')<CR>
  nnoremap <buffer> <silent> > <ScriptCmd>FromReport('simple_actions')<CR>
  nnoremap <buffer> <silent> % <ScriptCmd>FromReport('simple_buffers')<CR>
  nnoremap <buffer> <silent> = <ScriptCmd>FromReport('simple_problems')<CR>
  nnoremap <buffer> <silent> ~ <ScriptCmd>FromReport('simple_finder_windows')<CR>
  nnoremap <buffer> <silent> c <ScriptCmd>FromReport('simple_changes')<CR>
  nnoremap <buffer> <silent> i <ScriptCmd>FromReport('simple_inspector')<CR>
  nnoremap <buffer> <silent> <CR> <ScriptCmd>FromReport()<CR>
enddef

command! VimrcWorkbench call g:VimrcWorkbenchReport()
command! -nargs=1 -complete=customlist,CompleteAction VimrcAction
      \ call g:VimrcWorkbenchAction(<q-args>)

augroup vimrc_workbench
  autocmd!
  autocmd BufEnter,WinEnter,DirChanged * call RefreshRoot()
  autocmd BufWritePost * call OnWrite()
  autocmd WinClosed * call ForgetWindow(expand('<amatch>'))
  autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged,SimpleRemoteTreeRootChanged,SimpleRemoteDisconnected
        \ call RefreshRoot()
  autocmd User JTermVim9Ready,JTermVim9Disconnected call RefreshRoot()
  autocmd User SimplePlugStateChanged,SimplePlugComplete,SimpleTreeOpen,SimpleTreeClose,SimpleTreeRootChanged
        \ silent doautocmd <nomodeline> User VimrcWorkbenchChanged
augroup END

# Reload may run from a tool window. Restore the source caches as well,
# without focusing each file or issuing a provider request.
for info in getwininfo()
  if info.winid == win_getid()
    RefreshRoot()
  elseif getbufvar(info.bufnr, '&buftype') ==# ''
    win_execute(info.winid, 'call ' .. expand('<SID>') .. 'RefreshRoot()')
  endif
endfor
