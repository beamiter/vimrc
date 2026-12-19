vim9script

# =============================================================================
# SimpleWhichKey
#
# Vim can tell you what a key does only after you press it.  This plugin maps
# every prefix you care about -- the leader, but also <C-w>, g, z, [, ], " and
# the mark keys -- to a hint panel that lists what may follow.
#
# How a keystroke flows through here:
#
#   1. Normal/Visual prefixes enter Start() through <Cmd>; operator prefixes
#      use a recursive <expr> hook so Vim's pending state never has to be
#      cancelled or reconstructed.
#   2. The selector waits a moment. If the next key arrives while waiting, nothing
#      is drawn: fast typists never see the panel, and the timing of an
#      established finger habit does not change.
#   3. Otherwise the panel opens and keys are read with getcharstr() until the
#      sequence stops being a prefix.
#   4. Normal/Visual sequences are handed back with feedkeys(). An operator
#      motion is returned from its expr mapping while the original operator,
#      counts and register remain live. Hooks are suspended during either path
#      so replay cannot re-enter the panel.
#
# Step 4 is deliberately dumb: Vim resolves the selected bytes. Mappings keep
# their own semantics -- <expr>, <ScriptCmd>, <Plug>, buffer-local, silent,
# counts and registers -- because the plugin never interprets their action.
# =============================================================================

const HOOK_MARKER = 'simplewhichkey#\%(Start\|OperatorHook\|InsertHook\)'
# Modes whose hook returns the chosen keys from an <expr> mapping instead of
# feeding them: Vim's live state -- a pending operator, a half-typed line --
# has to survive the detour, and only the expr form leaves it alone.
const EXPR_MODES = ['o', 'i', 'c']
const RESTORE_GROUP = 'simplewhichkey_restore'
const ESCAPE_KEY = "\<Esc>"
const INTERRUPT_KEY = "\<C-c>"
const BACKSPACE_KEY = "\<BS>"
const IGNORE_KEY = "\<Ignore>"
# The one thing in a right hand side whose meaning is not the text itself:
# '<Leader>' and '<LocalLeader>' stand for whatever g:mapleader and
# g:maplocalleader hold when the rhs is read, so such a right hand side has no
# canonical form that may be remembered across a change of either.
const LEADER_PATTERN = '\c<\%(local\)\?leader>'

# mode -> hooked prefixes, in Vim's canonical notation.
var hooks: dict<list<string>> = {}
# mode -> raw sequence -> description, from Register()/Describe().
var descriptions: dict<dict<string>> = {}
var group_names: dict<dict<string>> = {}
# Canonical right hand side -> description, from DescribePlug().  Keyed by
# what a mapping does rather than by what it is typed as, so a plugin can name
# its <Plug> targets once without knowing which keys the user put on them.
var plug_descriptions: dict<string> = {}
# Raw rhs as maplist() reports it -> its canonical form.  A miss in the plug
# registry is the common case and has to be proven for every mapping of a
# level, so the proof is remembered rather than repeated on each keystroke.
# Only a right hand side whose canonical form is a pure function of its text
# belongs here; see LEADER_PATTERN and PlugDescription().  Setup() and
# Forget() empty it, so :SimpleWhichKeyRefresh is a way out of anything a
# future non-pure input might strand here.
var plug_keys: dict<string> = {}

var active = false
var suspended_modes: dict<bool> = {}
var pending_feeds = 0
var restore_timer = -1

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

# One maplist() sweep is cheap; the number of them is not.  Level() is built
# once to decide whether a prefix has anything to show, again for the first
# panel, again for every keystroke that descends, and once per group when the
# whole tree is listed -- each sweep copying every mapping in the editor.
#
# Mappings() is a live sweep unless a bounded operation has opened a snapshot.
# Its indexes are released with that same snapshot, before replay or another
# operation can use a different buffer. Hook install/remove have their own
# phase snapshots and only look at slots not yet mutated in that phase.
var snapshot: list<dict<any>> = []
var snapshot_depth = 0
# mode -> raw prefix -> [global rows, buffer-local rows]; lookup order is
# semantic (buffer-local overrides global), not the order of the dictionary.
var prefix_index: dict<dict<list<list<dict<any>>>>> = {}
# Most queries need only one level. Keep the first exact result so ambiguity
# and the initial panel reuse it without paying to build other buckets.
var first_queries: dict<dict<any>> = {}
var multi_prefix = false
var global_index: dict<dict<any>> = {}
var globals_ready = false
var sweeps = 0
# A sweep is the copy; an iteration is the read.  A snapshot removes the copy
# and leaves the read, so a sweep budget alone falls silent the moment a
# snapshot is opened around a loop that still walks every mapping once per
# prefix -- which is precisely the shape this plugin keeps growing back.  Both
# numbers are counted so a test can see either regression.
var iterations = 0
var index_slots = 0

def OpenSnapshot(expect_multiple: bool = false)
  if snapshot_depth == 0
    sweeps += 1
    snapshot = maplist()
    multi_prefix = expect_multiple
  endif
  snapshot_depth += 1
enddef

def CloseSnapshot()
  snapshot_depth -= 1
  if snapshot_depth <= 0
    snapshot_depth = 0
    snapshot = []
    prefix_index = {}
    first_queries = {}
    multi_prefix = false
    global_index = {}
    globals_ready = false
  endif
enddef

def Mappings(): list<dict<any>>
  if snapshot_depth > 0
    return snapshot
  endif
  sweeps += 1
  return maplist()
enddef

# How many times the mapping table has been read since Vim started.  The
# answer to "why does the panel feel slow in this configuration" is usually
# this number multiplied by how many mappings you have.
export def Sweeps(): number
  return sweeps
enddef

# How many mapping entries have been looked at since Vim started.  Sweeps()
# says how often the table was copied, this says how much of it was read, and
# only the second number moves when a snapshot hides a per-prefix scan.
export def Iterations(): number
  return iterations
enddef

# Index expansion is counted independently of table/candidate visits so a
# cheap-looking scan cannot hide disproportionately many bucket insertions.
export def IndexSlots(): number
  return index_slots
enddef

def Notify(message: string)
  echohl WarningMsg
  echomsg '[SimpleWhichKey] ' .. message
  echohl None
enddef

def Flag(name: string, fallback: number): number
  var value = get(g:, name, fallback)
  if type(value) == v:t_bool
    return value ? 1 : 0
  endif
  if type(value) == v:t_number
    return value != 0 ? 1 : 0
  endif
  return fallback
enddef

def MapCommand(mode: string): string
  if mode ==# 'x'
    return 'xnoremap'
  endif
  # Results of the expr hooks are intentionally remappable after the hook
  # removes itself, so discovered user mappings retain their semantics.
  if mode ==# 'o'
    return 'omap'
  endif
  if mode ==# 'i'
    return 'imap'
  endif
  if mode ==# 'c'
    return 'cmap'
  endif
  return 'nnoremap'
enddef

def UnmapCommand(mode: string): string
  if mode ==# 'x'
    return 'xunmap'
  endif
  if mode ==# 'o'
    return 'ounmap'
  endif
  if mode ==# 'i'
    return 'iunmap'
  endif
  if mode ==# 'c'
    return 'cunmap'
  endif
  return 'nunmap'
enddef

# maplist() reports the modes of a mapping as they appear in :map output, where
# a single space stands for normal, visual and operator-pending at once.
def ModeMatches(entry_mode: string, mode: string): bool
  if empty(entry_mode)
    return false
  endif
  if entry_mode ==# ' '
    return mode ==# 'n' || mode ==# 'x' || mode ==# 'o' || mode ==# 'v'
  endif
  # ':map!' covers Insert and command-line mode at once, the same way a space
  # covers the three Normal-side modes.
  if entry_mode ==# '!'
    return mode ==# 'i' || mode ==# 'c'
  endif
  # Removing one mode from :map can leave "ov", "nv", "nos", etc.
  # Those slots are still occupied. Replacing one with a hook would destroy
  # the user's mapping when that hook is subsequently removed.
  return !empty(mode) && (stridx(entry_mode, mode) >= 0
    || ((mode ==# 'x' || mode ==# 's') && stridx(entry_mode, 'v') >= 0))
enddef

# The raw form of a mapping's left hand side that continues 'sequence', if any.
# Control keys have two encodings and maplist() reports both.
def MatchingLhs(entry: dict<any>, sequence: string): string
  for raw in [get(entry, 'lhsrawalt', ''), get(entry, 'lhsraw', '')]
    if !empty(raw) && simplewhichkey#keys#StartsWith(raw, sequence)
      return raw
    endif
  endfor
  return ''
enddef

# Index short literal byte prefixes, not key names. MatchingLhs compared
# bytes and preferred the alternate control-key spelling, so continue to
# apply it to the (deduplicated) candidates. Long keys and malformed partial
# special codes still use the same matching rule. The length cap prevents
# allocating a prefix string for every byte of a long mapping.
const INDEX_PREFIX_BYTES = 8

def BuildPrefixIndex(mode: string): dict<list<list<dict<any>>>>
  var index: dict<list<list<dict<any>>>> = {}
  for entry in Mappings()
    iterations += 1
    if get(entry, 'abbr', 0) || !ModeMatches(get(entry, 'mode', ''), mode)
      continue
    endif
    var prefixes: dict<bool> = {}
    for raw in [get(entry, 'lhsrawalt', ''), get(entry, 'lhsraw', '')]
      if empty(raw)
        continue
      endif
      for size in range(0, min([INDEX_PREFIX_BYTES, strlen(raw) - 1]))
        prefixes[strpart(raw, 0, size)] = true
      endfor
    endfor
    var scope = get(entry, 'buffer', 0) ? 1 : 0
    for prefix in keys(prefixes)
      if !has_key(index, prefix)
        index[prefix] = [[], []]
      endif
      add(index[prefix][scope], entry)
      index_slots += 1
    endfor
  endfor
  return index
enddef

def OnePrefix(mode: string, sequence: string): list<list<dict<any>>>
  var lists: list<list<dict<any>>> = [[], []]
  for entry in Mappings()
    iterations += 1
    if get(entry, 'abbr', 0) || !ModeMatches(get(entry, 'mode', ''), mode)
          || empty(MatchingLhs(entry, sequence))
      continue
    endif
    add(lists[get(entry, 'buffer', 0) ? 1 : 0], entry)
    index_slots += 1
  endfor
  return lists
enddef

def PrefixMappings(mode: string, sequence: string): list<list<dict<any>>>
  if snapshot_depth == 0
    return OnePrefix(mode, sequence)
  endif
  if !multi_prefix && !has_key(prefix_index, mode)
    if !has_key(first_queries, mode)
      first_queries[mode] = {sequence: sequence, entries: OnePrefix(mode, sequence)}
    endif
    if first_queries[mode].sequence ==# sequence
      return first_queries[mode].entries
    endif
  endif
  if !has_key(prefix_index, mode)
    prefix_index[mode] = BuildPrefixIndex(mode)
  endif
  return get(prefix_index[mode], strpart(sequence, 0, INDEX_PREFIX_BYTES), [[], []])
enddef

def DefaultRegister(): string
  if &clipboard =~# 'unnamedplus'
    return '+'
  endif
  if &clipboard =~# 'unnamed'
    return '*'
  endif
  return '"'
enddef

# ---------------------------------------------------------------------------
# Descriptions
# ---------------------------------------------------------------------------

# One spelling for a right hand side.  maplist() reports the rhs as it was
# typed, so '<plug>(foo)', '<Plug>(foo)' and '<PLUG>(foo)' are three strings
# for one target; keytrans() over the raw key codes gives them one name, and
# it is the name a plugin registers under as well, so both sides of a lookup
# agree without either having to know how the other spelt it.
def PlugKey(rhs: string): string
  if empty(rhs)
    return ''
  endif
  return simplewhichkey#keys#Label(simplewhichkey#keys#Termcodes(rhs))
enddef

# The name registered for what a mapping does, or '' when nothing was.
def PlugDescription(entry: dict<any>): string
  if empty(plug_descriptions)
    return ''
  endif
  var rhs = get(entry, 'rhs', '')
  if empty(rhs)
    return ''
  endif
  # A right hand side spelt with <Leader> canonicalises through the leader of
  # the moment, so remembering its key would answer the next question with the
  # previous leader -- and the answer would outlive the
  # :SimpleWhichKeyRefresh the help prescribes for exactly that change.  It is
  # the only input that is not its own proof, so it is the only one recomputed.
  if rhs =~# LEADER_PATTERN
    return get(plug_descriptions, PlugKey(rhs), '')
  endif
  var key = get(plug_keys, rhs, '')
  if empty(key)
    key = PlugKey(rhs)
    plug_keys[rhs] = key
  endif
  return get(plug_descriptions, key, '')
enddef

# What a mapping does, guessed from its right hand side.  This is what makes
# an unregistered configuration useful on the first run: '<Cmd>SimpleGitDiff<CR>'
# reads as 'SimpleGitDiff' and '<Plug>(simpletree-toggle)' as 'simpletree-toggle'.
#
# A name registered for the right hand side itself (DescribePlug()) beats the
# guess, unless {named} is false: the shared beginning that names an unnamed
# group is looked for in what the keys point at, so a group of mappings onto
# <Plug>(simpleremote-*) stays '+simpleremote' however each of them was named.
def DeriveDescription(entry: dict<any>, mode: string, named: bool = true): string
  if named
    var registered = PlugDescription(entry)
    if !empty(registered)
      return registered
    endif
  endif
  if get(entry, 'expr', 0)
    return 'expr: ' .. get(entry, 'rhs', '')
  endif
  # A mapping onto one of Vim's own prefixed commands already has a name in
  # the built-in tables, and that name is better than its keys: '<leader>w='
  # reads as 'equalize-sizes' rather than as '<C-W>='.
  if Flag('simplewhichkey_derive', 1)
    var builtin = get(simplewhichkey#builtin#Table(mode),
      simplewhichkey#keys#Termcodes(get(entry, 'rhs', '')), '')
    if !empty(builtin)
      return builtin
    endif
  endif
  var text = get(entry, 'rhs', '')
  text = substitute(text, '\c^<Cmd>', '', '')
  text = substitute(text, '\c^<ScriptCmd>', '', '')
  text = substitute(text, '^:\+', '', '')
  text = substitute(text, '\c^<C-U>', '', '')
  text = substitute(text, '\c<CR>$', '', '')
  text = substitute(text, '\c^<Plug>(\(.\{-}\))$', '\1', '')
  text = substitute(text, '\c^<Plug>', '', '')
  text = substitute(text, '^\s\+', '', '')
  text = substitute(text, '\s\+$', '', '')
  return empty(text) ? '…' : text
enddef

# Buffer-scoped registries beat the global ones, so an ftplugin can name the
# keys it installs without knowing what the rest of the configuration called
# them.  They are dictionaries of the same shape, written by Describe() with
# its buffer argument rather than by hand, because the keys are raw.
def Registered(mode: string, sequence: string): string
  var local = get(b:, 'simplewhichkey_descriptions', {})
  if type(local) == v:t_dict
    var text = get(get(local, mode, {}), sequence, '')
    if !empty(text)
      return text
    endif
  endif
  return get(get(descriptions, mode, {}), sequence, '')
enddef

def RegisteredGroup(mode: string, sequence: string): string
  var local = get(b:, 'simplewhichkey_groups', {})
  if type(local) == v:t_dict
    var name = get(get(local, mode, {}), sequence, '')
    if !empty(name)
      return name
    endif
  endif
  return get(get(group_names, mode, {}), sequence, '')
enddef

def Flatten(sequence: string, spec: dict<any>, mode: string)
  for [key, value] in items(spec)
    if key ==# 'name'
      if type(value) == v:t_string
        group_names[mode][sequence] = value
      endif
      continue
    endif
    var child = sequence .. simplewhichkey#keys#Termcodes(key)
    if type(value) == v:t_dict
      Flatten(child, value, mode)
    elseif type(value) == v:t_list
      # which-key's [command, description] form; the command is ignored because
      # the real mapping is what gets executed.
      if len(value) > 1 && type(value[1]) == v:t_string
        descriptions[mode][child] = value[1]
      endif
    elseif type(value) == v:t_string
      descriptions[mode][child] = value
    endif
  endfor
enddef

# Register a nested description dictionary, in the shape vim-which-key used, so
# an existing g:which_key_map can be reused unchanged.
export def Register(prefix: string, spec: any, mode: string = 'n')
  var root: any = spec
  if type(spec) == v:t_string
    if !exists(spec)
      Notify('unknown variable: ' .. spec)
      return
    endif
    root = eval(spec)
  endif
  if type(root) != v:t_dict
    Notify('Register() needs a dictionary')
    return
  endif
  if !has_key(descriptions, mode)
    descriptions[mode] = {}
    group_names[mode] = {}
  endif
  Flatten(simplewhichkey#keys#Termcodes(prefix), root, mode)
enddef

# Flat form: {'<Space>ff': 'find files', '<Space>f': '+file'}.  A description
# starting with '+' names a group.
#
# With {buffer} true the names live on the current buffer instead, which is
# what an ftplugin wants: the same key means something else in another
# filetype, and a global registry cannot say so.
export def Describe(spec: dict<string>, mode: string = 'n', buffer: bool = false)
  if buffer
    if type(get(b:, 'simplewhichkey_descriptions', 0)) != v:t_dict
      b:simplewhichkey_descriptions = {}
    endif
    if type(get(b:, 'simplewhichkey_groups', 0)) != v:t_dict
      b:simplewhichkey_groups = {}
    endif
    # Each dict answers for itself.  An ftplugin resetting its own names has
    # nothing but |:unlet| to do it with, and it may well unlet one of the
    # two: keying the second off the first would then write into a dict that
    # has no entry for this mode.
    if !has_key(b:simplewhichkey_descriptions, mode)
      b:simplewhichkey_descriptions[mode] = {}
    endif
    if !has_key(b:simplewhichkey_groups, mode)
      b:simplewhichkey_groups[mode] = {}
    endif
  elseif !has_key(descriptions, mode)
    descriptions[mode] = {}
    group_names[mode] = {}
  endif
  for [notation, description] in items(spec)
    var sequence = simplewhichkey#keys#Termcodes(notation)
    var into = description =~# '^+'
      ? (buffer ? b:simplewhichkey_groups[mode] : group_names[mode])
      : (buffer ? b:simplewhichkey_descriptions[mode] : descriptions[mode])
    into[sequence] = description
  endfor
enddef

# Names for what a mapping does rather than for the keys that do it:
# {'<Plug>(simpleremote-open)': 'remote workspaces'}.  A plugin knows its own
# <Plug> targets and nothing about the keys a user will put on them, so this
# is the form in which it can name them once, and every mapping onto that
# target -- in any mode, under any prefix -- reads as the name in the panel.
# A description registered for the mapping's own keys with Describe() still
# wins, and an empty description drops the entry.
#
# The right hand side is compared by what it means: '<plug>(foo)' and
# '<Plug>(foo)' are the same key.  Any right hand side may be named this way,
# not only a <Plug>; ':Files<CR>' works as well.
export def DescribePlug(spec: dict<string>)
  for [rhs, description] in items(spec)
    var key = PlugKey(rhs)
    if empty(key)
      continue
    endif
    if empty(description)
      if has_key(plug_descriptions, key)
        remove(plug_descriptions, key)
      endif
    else
      plug_descriptions[key] = description
    endif
  endfor
enddef

# Drops the global registries only -- names by key sequence and names by right
# hand side alike: buffer-scoped names belong to the buffer and die with it.
export def Forget()
  descriptions = {}
  group_names = {}
  plug_descriptions = {}
  plug_keys = {}
enddef

# ---------------------------------------------------------------------------
# One level of the key tree
# ---------------------------------------------------------------------------

def AddNode(level: dict<any>, key: string, description: string, group: bool, source: string, below: string = '')
  if !has_key(level, key)
    level[key] = {
      label: simplewhichkey#keys#Label(key),
      desc: '',
      group: false,
      count: 0,
      source: source,
      below: [],
    }
  endif
  var node = level[key]
  if group
    node.group = true
    node.count += 1
    # What the mappings under this key are called, kept so an unnamed group
    # can be named after them instead of counted.
    if !empty(below)
      add(node.below, below)
    endif
    # A '+name' entry names the group; anything else is a leaf description and
    # must not overwrite it.
    if description =~# '^+'
      node.desc = description
    endif
  else
    node.group = node.group || description =~# '^+'
    if empty(node.desc) || source ==# 'map'
      node.desc = description
    endif
  endif
  if source ==# 'map'
    node.source = 'map'
  endif
enddef

# Whether a full key sequence is hidden from the panel.  It is asked about the
# whole sequence, not about the last key, so naming a group hides its subtree
# and the group's own "+N keys" never counts what it will not show.  Three
# forms, in the order they are cheapest to test:
#
#   '<leader>1'         the sequence itself and everything below it
#   '<leader>1**'       every sequence whose label starts that way
#   '/^<Space>[0-9]/'   a regexp over the label
#
# The glob marker is two stars because one star is a real key and a real
# register: '"*' has to keep meaning the * register alone, and '<leader>*' the
# mapping of that name, otherwise adding the glob form would silently turn an
# existing single hidden key into a hidden subtree.  A sequence whose label
# genuinely ends in '**' is reached with the regexp form.
def IgnoreRules(): dict<list<string>>
  var patterns = get(g:, 'simplewhichkey_ignore', [])
  if type(patterns) != v:t_list || empty(patterns)
    return {}
  endif
  # Resolve the current leaders once per collection, not per binding. A
  # later change to the leaders or the rules is visible on the next search.
  var rules: dict<list<string>> = {raw: [], labels: [], regex: []}
  for pattern in patterns
    if type(pattern) != v:t_string || empty(pattern)
      continue
    endif
    if strlen(pattern) > 2 && pattern =~# '^/.*/$'
      add(rules.regex, strpart(pattern, 1, strlen(pattern) - 2))
    elseif strlen(pattern) > 2 && pattern[-2 : ] ==# '**'
      add(rules.labels, simplewhichkey#keys#Label(simplewhichkey#keys#Termcodes(
        strpart(pattern, 0, strlen(pattern) - 2))))
    else
      var raw = simplewhichkey#keys#Termcodes(pattern)
      if !empty(raw)
        add(rules.raw, raw)
      endif
    endif
  endfor
  return rules
enddef

def Ignored(sequence: string, rules: dict<list<string>>): bool
  if empty(rules)
    return false
  endif
  for raw in rules.raw
    if strpart(sequence, 0, strlen(raw)) ==# raw
      return true
    endif
  endfor
  if empty(rules.labels) && empty(rules.regex)
    return false
  endif
  var label = simplewhichkey#keys#Label(sequence)
  for head in rules.labels
    if strpart(label, 0, strlen(head)) ==# head
      return true
    endif
  endfor
  for pattern in rules.regex
    try
      if label =~# pattern
        return true
      endif
    catch
      # Invalid user regexps simply match nothing.
    endtry
  endfor
  return false
enddef

def CollectBuiltins(level: dict<any>, mode: string, sequence: string)
  var rules = IgnoreRules()
  for [raw, description] in items(simplewhichkey#builtin#Table(mode))
    if !simplewhichkey#keys#StartsWith(raw, sequence) || Ignored(raw, rules)
      continue
    endif
    var rest = strpart(raw, strlen(sequence))
    var key = simplewhichkey#keys#First(rest)
    var leaf = strlen(key) == strlen(rest)
    AddNode(level, key, description, !leaf, 'builtin')
  endfor
  for [key, description] in items(simplewhichkey#builtin#Dynamic(mode, sequence))
    if Ignored(sequence .. key, rules)
      continue
    endif
    AddNode(level, key, description, false, 'dynamic')
  endfor
enddef

def CollectMappings(level: dict<any>, mode: string, sequence: string)
  var rules = IgnoreRules()
  # Global mappings first: a buffer-local mapping on the same keys wins, and
  # overwriting in that order is what makes it win here too.
  for entries in PrefixMappings(mode, sequence)
    for entry in entries
      iterations += 1
      var raw = MatchingLhs(entry, sequence)
      if empty(raw) || get(entry, 'rhs', '') =~# HOOK_MARKER
        continue
      endif
      # Filtering the contribution rather than the finished node is what makes
      # a hidden subtree disappear from its parent's "+N keys" as well.
      if Ignored(raw, rules)
        continue
      endif
      var rest = strpart(raw, strlen(sequence))
      var key = simplewhichkey#keys#First(rest)
      var leaf = strlen(key) == strlen(rest)
      # A leaf shows its name; a mapping below a group only lends what it
      # points at to the group's derived name, so that stays the plain guess.
      var derived = DeriveDescription(entry, mode, leaf)
      AddNode(level, key, leaf ? derived : '', !leaf, 'map', leaf ? '' : derived)
    endfor
  endfor
enddef

# The longest beginning every text shares, cut back to a word boundary so a
# half-word ('SimpleGitSta') can never become a name.  Word starts are capital
# letters and anything after a separator, which covers both CamelCase command
# names and 'git status' style ones.
def SharedPrefix(texts: list<string>): string
  if len(texts) < 2
    return ''
  endif
  var shared = strchars(texts[0])
  var shortest = shared
  for text in texts[1 : ]
    if empty(text)
      return ''
    endif
    var index = 0
    while index < shared && index < strchars(text)
          && strcharpart(texts[0], index, 1) ==# strcharpart(text, index, 1)
      index += 1
    endwhile
    shared = index
    shortest = min([shortest, strchars(text)])
    if shared == 0
      return ''
    endif
  endfor
  var chars = split(texts[0], '\zs')
  var cut = 0
  # Measured against the shortest text rather than against texts[0], because
  # which of them the mapping table happens to list first is no business of
  # the name a user reads.
  if shared == shortest
    # The whole of the shortest name is what the others begin with, so it is
    # already a word boundary and the name is all of it: ':SimpleGit' in front
    # of ':SimpleGitStatusExtra' is 'SimpleGit', not 'Simple'.
    cut = shared
  else
    for index in range(1, min([shared, len(chars) - 1]))
      if chars[index] =~# '\u' || chars[index - 1] =~# '[^0-9A-Za-z]'
        cut = index
      endif
    endfor
  endif
  var prefix = substitute(strcharpart(texts[0], 0, cut), '[^0-9A-Za-z]\+$', '', '')
  # A name has to dominate what it names.  'echo' in front of two different
  # :echo commands is a shared beginning, not a subject; 'SimpleGit' in front
  # of SimpleGitStatus and SimpleGitDiff is the subject.
  if strchars(prefix) < 3 || strchars(prefix) * 2 < shortest
    return ''
  endif
  return prefix
enddef

# Everything that may follow 'sequence', keyed by the raw next key.
def Level(mode: string, sequence: string): dict<any>
  var level: dict<any> = {}
  if Flag('simplewhichkey_show_builtins', 1)
    CollectBuiltins(level, mode, sequence)
  endif
  CollectMappings(level, mode, sequence)
  # Before the overlay: whether two keys are the same command is a fact about
  # Vim's tables, and the overlay is about to replace the text that says so.
  if Flag('simplewhichkey_hide_aliases', 1)
    DropAliases(level, mode, sequence)
  endif

  for [key, node] in items(level)
    var full = sequence .. key
    if node.group
      var name = RegisteredGroup(mode, full)
      if !empty(name)
        node.desc = name
      elseif empty(node.desc)
        # '+N keys' says how much is behind the key and nothing about what.
        # When every mapping under it is named after the same thing, that
        # shared beginning is the name a user would have written by hand.
        var derived = Flag('simplewhichkey_derive', 1)
          ? SharedPrefix(node.below) : ''
        node.desc = empty(derived)
          ? printf('+%d keys', node.count) : '+' .. derived
      endif
    else
      var description = Registered(mode, full)
      if !empty(description)
        node.desc = description
      endif
    endif
  endfor
  return level
enddef

# Vim gives many window commands a Ctrl variant that does exactly the same
# thing: <C-w><C-v> is <C-w>v.  Listing both doubles the panel without adding
# anything, so the Ctrl form is dropped when a plain key already says it.
#
# Sameness is decided from the built-in table's own wording, which is why this
# runs before registered descriptions overwrite it.  Run afterwards, naming
# <C-w>v renamed only the plain node and every one of the ten window pairs
# stopped looking like a duplicate -- naming your window commands used to fill
# the panel with the phantoms this option exists to remove.
#
# Running first has its own trap, so the registry is still consulted here, for
# one question only: naming the Ctrl form itself.  Describing '<C-w><C-v>' says
# that key is wanted, and dropping it anyway would accept the registration and
# then throw it away with no diagnostic at all.
def DropAliases(level: dict<any>, mode: string, sequence: string)
  var described: dict<bool> = {}
  for [key, node] in items(level)
    if node.source ==# 'builtin' && node.label !~# '^<C-'
      described[node.desc] = true
    endif
  endfor
  for [key, node] in items(level)
    if node.source !=# 'builtin' || node.label !~# '^<C-'
          || !get(described, node.desc, false)
      continue
    endif
    var full = sequence .. key
    if !empty(Registered(mode, full)) || !empty(RegisteredGroup(mode, full))
      continue
    endif
    remove(level, key)
  endfor
enddef

def Entries(level: dict<any>): list<dict<any>>
  var out: list<dict<any>> = []
  for node in values(level)
    add(out, node)
  endfor
  return out
enddef

def Title(sequence: string): string
  var parts: list<string> = []
  for key in simplewhichkey#keys#Split(sequence)
    add(parts, simplewhichkey#keys#Label(key))
  endfor
  return join(parts, ' ')
enddef

# ---------------------------------------------------------------------------
# Hooks
# ---------------------------------------------------------------------------

# Find the exact global mapping even when a buffer-local mapping shadows it in
# maparg(). Install/remove decisions are about the global slot and must never
# overwrite a hidden user mapping or fail to remove a hidden plugin hook.
def IndexGlobals()
  if !globals_ready
    for entry in Mappings()
      iterations += 1
      if get(entry, 'abbr', 0) || get(entry, 'buffer', 0)
        continue
      endif
      var entry_mode = get(entry, 'mode', '')
      for slot_mode in ['n', 'x', 'o', 'i', 'c']
        if !ModeMatches(entry_mode, slot_mode)
          continue
        endif
        for raw in [get(entry, 'lhsrawalt', ''), get(entry, 'lhsraw', '')]
          var slot = slot_mode .. raw
          if !empty(raw) && !has_key(global_index, slot)
            global_index[slot] = entry
            index_slots += 1
          endif
        endfor
      endfor
    endfor
    globals_ready = true
  endif
enddef

def GlobalMapping(lhs: string, mode: string): dict<any>
  IndexGlobals()
  var wanted = mode .. simplewhichkey#keys#Termcodes(lhs)
  var entry = get(global_index, wanted, {})
  if !empty(entry)
    iterations += 1
  endif
  return entry
enddef

# True when the global mapping slot is free or already held by a hook.  A
# buffer-local mapping does not block the global hook: it simply wins locally.
def Available(lhs: string, mode: string): bool
  var entry = GlobalMapping(lhs, mode)
  return empty(entry) || get(entry, 'rhs', '') =~# HOOK_MARKER
enddef

# Installing and removing hooks changes the mapping table, so at first sight a
# snapshot has no business being held across either loop.  It is safe for the
# reason the loops are shaped the way they are: every iteration asks about one
# lhs and writes at most that same lhs, and Setup() has already made the
# prefixes of a mode unique.  The snapshot is therefore only ever consulted for
# prefixes nothing has touched yet, and those the mutations cannot reach --
# neither the mode split Vim performs when :nnoremap lands on top of a :map,
# nor a buffer-local mapping, changes another prefix's global slot.
#
# Without it a default configuration paid 30 full maplist() copies per phase:
# 60 for Setup(), and Setup() is not only startup -- it is also what
# :SimpleWhichKeyRefresh runs, and Restore() reinstalls a mode's hooks after
# every panel the user dismisses.
def InstallHooks(only_mode: string = '')
  OpenSnapshot()
  defer CloseSnapshot()
  for [mode, prefixes] in items(hooks)
    if only_mode !=# '' && mode !=# only_mode
      continue
    endif
    for lhs in prefixes
      if !Available(lhs, mode)
        continue
      endif
      if mode ==# 'o'
        execute printf(
          '%s <silent> <expr> %s simplewhichkey#OperatorHook(%s)',
          MapCommand(mode), lhs, string(lhs))
      elseif index(EXPR_MODES, mode) >= 0
        execute printf(
          '%s <silent> <expr> %s simplewhichkey#InsertHook(%s, %s)',
          MapCommand(mode), lhs, string(lhs), string(mode))
      else
        execute printf(
          '%s <silent> %s <Cmd>call simplewhichkey#Start(%s, %s)<CR>',
          MapCommand(mode), lhs, string(lhs), string(mode))
      endif
    endfor
  endfor
enddef

def RemoveHooks(only_mode: string = '')
  OpenSnapshot()
  defer CloseSnapshot()
  for [mode, prefixes] in items(hooks)
    if only_mode !=# '' && mode !=# only_mode
      continue
    endif
    for lhs in prefixes
      var entry = GlobalMapping(lhs, mode)
      if get(entry, 'rhs', '') =~# HOOK_MARKER
        execute printf('silent! %s %s', UnmapCommand(mode), lhs)
      endif
    endfor
  endfor
enddef

export def Setup()
  var configured = get(g:, 'simplewhichkey_prefixes', {})
  if type(configured) != v:t_dict
    return
  endif
  RemoveHooks()
  hooks = {}
  # The prefixes are read through the leader, so this is the call that runs
  # after 'mapleader' changed; nothing canonical from before it is trusted.
  plug_keys = {}
  for [mode, prefixes] in items(configured)
    if index(['n', 'x', 'o', 'i', 'c'], mode) < 0 || type(prefixes) != v:t_list
      continue
    endif
    var canonical: list<string> = []
    for notation in prefixes
      if type(notation) != v:t_string
        continue
      endif
      var raw = simplewhichkey#keys#Termcodes(notation)
      if empty(raw)
        continue
      endif
      var lhs = simplewhichkey#keys#Label(raw)
      if index(canonical, lhs) < 0
        add(canonical, lhs)
      endif
    endfor
    if !empty(canonical)
      hooks[mode] = canonical
    endif
  endfor
  if Flag('simplewhichkey_enable', 1)
    InstallHooks()
  endif
enddef

export def Enable()
  g:simplewhichkey_enable = 1
  InstallHooks()
enddef

export def Disable()
  g:simplewhichkey_enable = 0
  RemoveHooks()
enddef

export def Toggle()
  if Flag('simplewhichkey_enable', 1)
    Disable()
    echo '[SimpleWhichKey] off'
  else
    Enable()
    echo '[SimpleWhichKey] on'
  endif
enddef

# ---------------------------------------------------------------------------
# Replay
# ---------------------------------------------------------------------------

def Suspend(mode: string)
  if get(suspended_modes, mode, false)
    return
  endif
  # Only the mappings that could catch this replay need to disappear. Keeping
  # the other modes live is essential when a Normal command such as g@, g~,
  # gu, gU or gq finishes its replay waiting for an operator motion.
  RemoveHooks(mode)
  suspended_modes[mode] = true
enddef

export def Restore()
  if restore_timer >= 0
    timer_stop(restore_timer)
    restore_timer = -1
  endif
  execute 'silent! autocmd! ' .. RESTORE_GROUP
  pending_feeds = 0
  var modes = keys(suspended_modes)
  suspended_modes = {}
  if Flag('simplewhichkey_enable', 1)
    for mode in modes
      InstallHooks(mode)
    endfor
  endif
enddef

export def RestoreWhenIdle()
  if empty(state('mo'))
    Restore()
  endif
enddef

def RestoreTick(_: number)
  # 'm' means a mapping or :normal is still halfway; restoring the hooks then
  # could feed the replayed keys straight back into Start().
  if !empty(state('mo'))
    return
  endif
  RestoreWhenIdle()
enddef

def ScheduleRestore()
  execute 'augroup ' .. RESTORE_GROUP
  execute 'autocmd!'
  # SafeState is the accurate signal: it fires only once nothing is pending.
  # The others cover the states SafeState does not reach, such as sitting in
  # Insert mode after a mapping that ends there.
  autocmd SafeState * ++once simplewhichkey#RestoreWhenIdle()
  autocmd InsertLeave,CmdlineLeave,CursorHold * ++once simplewhichkey#RestoreWhenIdle()
  augroup END
  if restore_timer >= 0
    timer_stop(restore_timer)
  endif
  restore_timer = timer_start(200, RestoreTick, {repeat: -1})
enddef

def Feed(sequence: string, mode: string)
  if empty(sequence)
    Restore()
    return
  endif
  if pending_feeds >= 3
    # Three replays without ever reaching a quiet moment means something is
    # feeding us our own keys; stop rather than spin.
    Notify('key replay did not settle, hints skipped for this keystroke')
    Restore()
    return
  endif
  # Preserve only the transition this feature needs: a Normal replay may end
  # waiting for an operator motion, so its o-mode hints stay installed. Other
  # replay entry points may cross back through Normal mode, therefore all
  # prefix modes are suspended for those paths.
  Suspend('n')
  Suspend('x')
  if mode !=# 'n'
    Suspend('o')
  endif
  pending_feeds += 1
  # Replay the selected prefix before keys already queued after the choice.
  # Appending lets a following motion argument run before its <Plug> mapping.
  feedkeys(sequence, 'mit')
  ScheduleRestore()
enddef

# ---------------------------------------------------------------------------
# The panel loop
# ---------------------------------------------------------------------------

def PollKey(delay: number): string
  var char = getcharstr(0)
  if !empty(char) || delay <= 0
    return char
  endif
  var waited = 0
  while waited < delay
    sleep 10m
    waited += 10
    char = getcharstr(0)
    if !empty(char)
      return char
    endif
  endwhile
  return ''
enddef

# Vim waits 'timeoutlen' by itself when other mappings extend the prefix, so by
# the time Start() runs the user has already paused.  Waiting again would only
# add lag; the extra delay is for prefixes Vim dispatches immediately.
#
# This runs before drawing. Only mappings under this prefix can make it
# ambiguous, and the same snapshot has already had to list those candidates.
def Ambiguous(mode: string, sequence: string): bool
  for entries in PrefixMappings(mode, sequence)
    for entry in entries
      iterations += 1
      if !empty(MatchingLhs(entry, sequence))
            && get(entry, 'rhs', '') !~# HOOK_MARKER
        return true
      endif
    endfor
  endfor
  return false
enddef

# How long this particular prefix waits.  One number applies everywhere; a
# dictionary lets prefixes differ, which they need to: the leader has already
# cost a full 'timeoutlen' before the hook runs, <C-w> is dispatched instantly
# and wants a real pause, and a text object introducer sits on the hottest key
# in the language and wants almost none.  Lookup order is 'mode:prefix'
# ("o:i"), then 'prefix', then 'default'.  Prefix keys are compared after
# termcode expansion, so '<leader>', '<Space>' and a literal ' ' are one key.
def ConfiguredDelay(mode: string, sequence: string): number
  var configured = get(g:, 'simplewhichkey_delay', 200)
  if type(configured) == v:t_number
    return min([5000, max([0, configured])])
  endif
  if type(configured) != v:t_dict
    return 200
  endif
  var fallback = 200
  var plain = -1
  var scoped = -1
  for [key, value] in items(configured)
    if type(value) != v:t_number || value < 0
      continue
    endif
    var clamped = min([5000, value])
    if key ==# 'default'
      fallback = clamped
      continue
    endif
    var notation = key
    var qualifies = key =~# '^[nxoic]:'
    if qualifies
      if key[0] !=# mode
        continue
      endif
      notation = strpart(key, 2)
    endif
    if simplewhichkey#keys#Termcodes(notation) !=# sequence
      continue
    endif
    if qualifies
      scoped = clamped
    else
      plain = clamped
    endif
  endfor
  if scoped >= 0
    return scoped
  endif
  return plain >= 0 ? plain : fallback
enddef

# The delay a prefix resolves to, for :SimpleWhichKeyHealth and for tests.
export def ResolvedDelay(mode: string, prefix: string): number
  return ConfiguredDelay(mode, simplewhichkey#keys#Termcodes(prefix))
enddef

def InitialDelay(mode: string, sequence: string): number
  return Ambiguous(mode, sequence) ? 0 : ConfiguredDelay(mode, sequence)
enddef

def SelectSequence(raw_prefix: string, mode: string): dict<any>
  active = true
  var sequence = raw_prefix
  var stack: list<string> = []
  var pending = ''
  var aborted = false
  var snapshot_open = false
  var origin_window = win_getid()
  var origin_buffer = bufnr()
  var origin_tick = b:changedtick

  try
    # Nothing installs or removes a mapping between here and the choice, so one
    # sweep answers every Level() and Ambiguous() of the whole session.  Both
    # opening it and the initial sleep belong inside this try: CTRL-C can
    # interrupt PollKey(), and an escaped interrupt must not pin `active` or a
    # stale mapping snapshot for the rest of the Vim process.
    OpenSnapshot()
    snapshot_open = true
    pending = PollKey(InitialDelay(mode, raw_prefix))
    # What may follow the sequence can only change when the sequence does.
    # Rebuilding it once per pass meant a scroll wheel tick, a page key or a
    # stray mouse event -- none of which moves the sequence -- read every
    # mapping in the editor again while the panel just sat there.  The
    # snapshot hid that from the sweep count without making it any cheaper.
    var level = Level(mode, sequence)
    var built = sequence
    while true
      if win_getid() != origin_window || bufnr() != origin_buffer
          || b:changedtick != origin_tick
        aborted = true
        break
      endif
      if built !=# sequence
        level = Level(mode, sequence)
        built = sequence
      endif
      if empty(level)
        break
      endif
      if empty(pending)
        pending = getcharstr(0)
      endif
      if empty(pending)
        simplewhichkey#panel#Show(
          Title(sequence), Entries(level), mode .. "\x01" .. sequence)
        pending = getcharstr()
      endif
      # Timers/autocommands can change the editing context while getcharstr()
      # waits. Never replay a choice against a different buffer/window, or
      # against text changed since the mapping snapshot was displayed.
      if win_getid() != origin_window || bufnr() != origin_buffer
          || b:changedtick != origin_tick
        aborted = true
        break
      endif
      var char = pending
      pending = ''

      if empty(char) || char ==# ESCAPE_KEY || char ==# INTERRUPT_KEY
        aborted = true
        break
      endif
      var page = simplewhichkey#keys#PageDirection(char)
      if page != 0 && !has_key(level, char) && simplewhichkey#panel#Scroll(page)
        continue
      endif
      var scroll = simplewhichkey#keys#ScrollDirection(char)
      if scroll != 0
        simplewhichkey#panel#Scroll(scroll)
        continue
      endif
      if simplewhichkey#keys#IsMouse(char)
        continue
      endif
      if char ==# BACKSPACE_KEY && !empty(stack)
        sequence = remove(stack, -1)
        continue
      endif

      add(stack, sequence)
      sequence ..= char
      var node = get(level, char, {})
      if !empty(node) && node.group
        continue
      endif
      break
    endwhile
  catch /^Vim:Interrupt$/
    aborted = true
  finally
    try
      simplewhichkey#panel#Close()
    finally
      active = false
      # Before the caller suspends hooks, which is a change to the very table
      # the snapshot froze.  The guard also covers an interrupt while the
      # initial maplist() sweep itself is still opening the snapshot.
      if snapshot_open
        CloseSnapshot()
      endif
    endtry
  endtry

  return {aborted: aborted, sequence: sequence}
enddef

# Reasons never to interrupt with a panel while text is being typed.  A live
# completion menu is state a redraw would disturb; a register being replayed is
# a machine rather than a person pausing to think; and keys already queued
# behind the prefix -- the rest of a mapping, a :normal or a feedkeys() -- are
# about to answer the panel's question themselves.
#
# Vim reports queued keys, not where a key came from: state('m') is empty as
# soon as the prefix is the *last* key of a mapping or a feedkeys(), and
# nothing distinguishes that from a person pressing the same key.  There the
# panel does open, which is also what Vim does with the prefix either way --
# CTRL-R and CTRL-X both wait for the next key.  reg_executing() is the one
# origin Vim does report, so a register keeps its native speed to its last key.
def Occupied(mode: string): bool
  if mode !=# 'i' && mode !=# 'c'
    return false
  endif
  return pumvisible() || !empty(reg_executing()) || !empty(state('m'))
enddef

# The body every <expr> hook shares.  Selection happens while Vim's own state
# is still live -- a pending operator, a half-written line -- and the chosen
# keys are returned rather than fed, so that state is never reconstructed.
def ExprHook(prefix: string, mode: string): string
  var raw_prefix = simplewhichkey#keys#Termcodes(prefix)
  if empty(raw_prefix)
    return ''
  endif
  # One snapshot covers both the "is anything listed here" question and the
  # session that follows, so a prefix costs one sweep rather than two.
  var selected: dict<any> = {}
  OpenSnapshot()
  try
    if !Flag('simplewhichkey_enable', 1) || active || Occupied(mode)
          \ || empty(Level(mode, raw_prefix))
      selected = {}
    else
      selected = SelectSequence(raw_prefix, mode)
    endif
  finally
    CloseSnapshot()
  endtry
  if empty(selected)
    Suspend(mode)
    ScheduleRestore()
    return IGNORE_KEY .. raw_prefix
  endif
  if selected.aborted
    # Esc cancels the pending operator, which is what was asked for.  While
    # typing, the same key would leave Insert mode or throw away the command
    # line, so there the panel just goes away and the prefix is dropped.
    return mode ==# 'o' ? ESCAPE_KEY : ''
  endif
  # A recursive expr mapping normally suppresses remapping of its first result
  # byte to prevent self-recursion. <Ignore> forms a harmless boundary; after
  # the hook is removed, the complete returned sequence can resolve user
  # mappings, <Plug> targets and expr mappings exactly as typed.
  Suspend(mode)
  ScheduleRestore()
  return IGNORE_KEY .. selected.sequence
enddef

# Called as an operator-pending <expr> mapping. Vim retains the exact
# operator/count/register state across the selection.
export def OperatorHook(prefix: string): string
  return ExprHook(prefix, 'o')
enddef

# Called as an Insert or command-line <expr> mapping.  The same contract: the
# text typed so far, the cursor and the command line are Vim's, untouched.
export def InsertHook(prefix: string, mode: string): string
  return ExprHook(prefix, mode)
enddef

export def Start(prefix: string, mode: string = 'n')
  # Normal/Visual prefixes are replayed from their mapping context, so capture
  # count/register before waiting or drawing. Operator hooks never come here:
  # they preserve Vim's live pending state and replay only a motion above.
  var captured_count = v:count
  var captured_register = v:register
  var captured_default_register = DefaultRegister()
  var raw_prefix = simplewhichkey#keys#Termcodes(prefix)
  if empty(raw_prefix)
    return
  endif
  var count = captured_count > 0 ? string(captured_count) : ''
  var register = captured_register ==# captured_default_register
    ? '' : '"' .. captured_register
  var replay_head = count .. register

  # Disabled, re-entered, or nothing known under this prefix: hand the key back
  # without waiting, so a key that has nothing to show keeps its native speed.
  # One snapshot covers that question and the session that follows; it is
  # closed before Feed(), which suspends hooks and so changes the table.
  var selected: dict<any> = {}
  OpenSnapshot()
  try
    if !Flag('simplewhichkey_enable', 1) || active
          \ || empty(Level(mode, raw_prefix))
      selected = {aborted: false, sequence: raw_prefix}
    else
      selected = SelectSequence(raw_prefix, mode)
    endif
  finally
    CloseSnapshot()
  endtry
  if selected.aborted
    return
  endif
  Feed(replay_head .. selected.sequence, mode)
enddef

# What the panel would list for a prefix, without opening it.  Useful to check
# a configuration ( :echo simplewhichkey#Keys('n', '<C-w>') ) and in tests.
export def Keys(mode: string, prefix: string): dict<any>
  var out: dict<any> = {}
  OpenSnapshot()
  try
    for [key, node] in items(Level(mode, simplewhichkey#keys#Termcodes(prefix)))
      out[simplewhichkey#keys#Label(key)] = {
        desc: node.desc,
        group: node.group,
        source: node.source,
      }
    endfor
  finally
    CloseSnapshot()
  endtry
  return out
enddef

# Browse a level without executing what is chosen.  :SimpleWhichKeyOperator is
# typed on the command line, so no operator is pending behind it and the motion
# it lists means nothing on its own.  Replaying the selection would run it in
# Normal mode, where the same keys are a different command entirely -- with
# `onoremap gx iw` the panel advertises a text object and choosing it would
# open the URL under the cursor.  So report the sequence instead.
#
# :SimpleWhichKeyVisual has exactly the same problem: typing ':' leaves Visual
# mode, so there is no selection behind the command either, and an xmap chosen
# from that panel would run as the unrelated Normal-mode command of the same
# name.  It browses too -- unless a selection really is live, which is the case
# when the command is reached through <Cmd> from a Visual mapping.
def Browse(prefix: string, mode: string)
  var raw_prefix = simplewhichkey#keys#Termcodes(prefix)
  if empty(raw_prefix) || !Flag('simplewhichkey_enable', 1) || active
    return
  endif
  if empty(Level(mode, raw_prefix))
    Notify('nothing is listed under ' .. simplewhichkey#keys#Label(raw_prefix))
    return
  endif
  var selected = SelectSequence(raw_prefix, mode)
  if selected.aborted
    return
  endif
  echo printf('[SimpleWhichKey] %s: %s',
    mode ==# 'o' ? 'operator-pending motion' : 'visual mode sequence',
    Title(selected.sequence))
enddef

# True while a Visual or Select selection is live, so a replayed sequence lands
# in the mode the panel listed.
def Selecting(): bool
  return mode() =~# "^[vVsS\<C-V>\<C-S>]"
enddef

# :SimpleWhichKey [prefix]
export def Show(argument: string, mode: string = 'n')
  var prefix = empty(argument) ? (mode ==# 'o' ? 'g' : '<leader>') : argument
  if mode ==# 'o' || (mode ==# 'x' && !Selecting())
    Browse(prefix, mode)
    return
  endif
  Start(prefix, mode)
enddef

# ---------------------------------------------------------------------------
# The whole tree
# ---------------------------------------------------------------------------

# The panel answers "what may follow this key", one level at a time, which is
# the right question while typing and the wrong one while configuring: you
# cannot grep a popup, and nothing else in Vim can print a keymap that mixes
# built-in commands with your mappings.  Tree() walks the same Level() the
# panel draws and returns it flat.
#
# Depth is bounded because the tree is not: '"' leads to the registers, a
# register name leads nowhere, but a mistaken group could recurse as deep as
# the sequence can grow.
def ListDepth(requested: number): number
  if requested > 0
    return min([requested, 16])
  endif
  var configured = get(g:, 'simplewhichkey_list_depth', 4)
  if type(configured) != v:t_number || configured <= 0
    return 4
  endif
  return min([configured, 16])
enddef

def Walk(mode: string, sequence: string, remaining: number, out: list<dict<any>>)
  if remaining <= 0
    return
  endif
  var nodes: list<dict<any>> = []
  for [key, node] in items(Level(mode, sequence))
    add(nodes, extend(copy(node), {key: key}))
  endfor
  for node in simplewhichkey#panel#SortEntries(nodes)
    var full = sequence .. node.key
    add(out, {
      keys: simplewhichkey#keys#Label(full),
      label: node.label,
      desc: node.desc,
      group: node.group,
      source: node.source,
    })
    if node.group
      Walk(mode, full, remaining - 1, out)
    endif
  endfor
enddef

# Every sequence reachable under {prefix}, depth first, in the panel's own
# order.  With no prefix, every hooked prefix of that mode in turn.
export def Tree(mode: string = 'n', prefix: string = '', depth: number = 0): list<dict<any>>
  var limit = ListDepth(depth)
  var out: list<dict<any>> = []
  # A walk touches Level() once per group; without one snapshot around the
  # whole thing that is one sweep of every mapping in the editor per group.
  OpenSnapshot(true)
  try
    if !empty(prefix)
      Walk(mode, simplewhichkey#keys#Termcodes(prefix), limit, out)
      return out
    endif
    for lhs in get(hooks, mode, [])
      var raw = simplewhichkey#keys#Termcodes(lhs)
      var level = Level(mode, raw)
      if empty(level)
        continue
      endif
      var name = RegisteredGroup(mode, raw)
      add(out, {
        keys: simplewhichkey#keys#Label(raw),
        label: simplewhichkey#keys#Label(raw),
        desc: empty(name) ? printf('+%d keys', len(level)) : name,
        group: true,
        source: 'prefix',
      })
      Walk(mode, raw, limit, out)
    endfor
  finally
    CloseSnapshot()
  endtry
  return out
enddef

# Completion for the commands that take a mode.  Only the modes something is
# actually hooked in are offered, so the list never suggests an empty answer.
export def CompleteMode(lead: string, _: string, _2: number): list<string>
  var out: list<string> = []
  for mode in ['n', 'x', 'o', 'i', 'c']
    if !empty(get(hooks, mode, [])) && stridx(mode, lead) == 0
      add(out, mode)
    endif
  endfor
  return out
enddef

# :SimpleWhichKeyList [mode] and :SimpleWhichKeyList! [mode]
export def List(mode_argument: string, to_quickfix: bool)
  var mode = empty(mode_argument) ? 'n' : mode_argument
  if index(['n', 'x', 'o', 'i', 'c'], mode) < 0
    Notify('unknown mode: ' .. mode .. ' (use n, x, o, i or c)')
    return
  endif
  var rows = Tree(mode)
  if empty(rows)
    Notify('nothing is hooked in mode ' .. mode)
    return
  endif
  if to_quickfix
    # Append at the end even when the user is inspecting an older list.
    if setqflist([], ' ', {
      nr: '$',
      title: 'SimpleWhichKey ' .. mode,
      items: mapnew(rows, (_, row) => ({
        text: printf("%s\t%s", row.keys, row.desc),
      })),
    }) != 0
      Notify('could not publish the key tree to quickfix')
      return
    endif
    copen
    if exists('#User#SimpleResultsChanged')
      try
        silent doautocmd <nomodeline> User SimpleResultsChanged
      catch
        # An optional observer cannot invalidate a successful export.
      endtry
    endif
    return
  endif
  var key_width = 0
  var desc_width = 0
  for row in rows
    key_width = max([key_width, strdisplaywidth(row.keys)])
    desc_width = max([desc_width, strdisplaywidth(row.desc)])
  endfor
  var lines = [
    printf('" SimpleWhichKey: mode %s, %d sequences, depth %d',
      mode, len(rows), ListDepth(0)),
    '" Search with /, close with :q',
    '',
  ]
  for row in rows
    # Pad by display width, not by character count: a description may hold
    # register contents, and those are whatever the buffer held.
    add(lines, printf('%s%s  %s%s  %s',
      row.keys, repeat(' ', max([0, key_width - strdisplaywidth(row.keys)])),
      row.desc, repeat(' ', max([0, desc_width - strdisplaywidth(row.desc)])),
      row.source))
  endfor
  new
  setline(1, lines)
  setlocal buftype=nofile bufhidden=wipe noswapfile nomodified nomodifiable
  setlocal filetype=simplewhichkeylist
  cursor(1, 1)
enddef

# ---------------------------------------------------------------------------
# Reporting
# ---------------------------------------------------------------------------

# Description lookups need both raw encodings of each user mapping.
# Exclude the plugin's own hooks.
def UserMappings(mode: string): list<string>
  var seen: dict<bool> = {}
  for entry in Mappings()
    iterations += 1
    if get(entry, 'abbr', 0) || !ModeMatches(get(entry, 'mode', ''), mode)
      continue
    endif
    if get(entry, 'rhs', '') =~# HOOK_MARKER
      continue
    endif
    for raw in [get(entry, 'lhsraw', ''), get(entry, 'lhsrawalt', '')]
      if !empty(raw)
        seen[raw] = true
      endif
    endfor
  endfor
  return sort(keys(seen))
enddef

# Exact local/global collisions are different from ambiguous prefixes.
# A single snapshot also catches globals that maparg() cannot see. Prefer
# Vim's alternate encoding (<Tab> for <C-I>) and emit one row per binding.
export def Overrides(mode: string = 'n'): list<dict<any>>
  if index(['n', 'x', 'o', 'i', 'c'], mode) < 0
    return []
  endif
  OpenSnapshot()
  defer CloseSnapshot()
  IndexGlobals()
  var pairs: dict<dict<any>> = {}
  for entry in Mappings()
    iterations += 1
    if !entry.buffer || entry.abbr || !ModeMatches(entry.mode, mode) || entry.rhs =~# HOOK_MARKER
      continue
    endif
    var raw = MatchingLhs(entry, '')
    var hidden = get(global_index, mode .. raw, {})
    if empty(raw) || empty(hidden) || hidden.rhs =~# HOOK_MARKER
      continue
    endif
    pairs[raw] = {keys: simplewhichkey#keys#Label(raw), mode: mode,
      local: copy(entry), global: copy(hidden)}
  endfor
  return mapnew(sort(keys(pairs)), (_, raw) => pairs[raw])
enddef

def Definition(binding: dict<any>, scripts: dict<string>): dict<any>
  var path = get(scripts, binding.sid, '')
  var lnum = get(binding, 'lnum', 0)
  return {path: path, lnum: lnum, label: path !=# '' && lnum > 0
    ? strtrans(path) .. ':' .. lnum : '(source unavailable)'}
enddef

def OpenDefinition(source: dict<any>, openmode: string)
  if source.lnum < 1 || empty(source.path) || !filereadable(source.path)
    Notify('this mapping has no readable source file')
    return
  endif
  # Always use a new window, even with 'nohidden' and unsaved edits.
  if index(['edit', 'split', 'vsplit', 'tabedit'], openmode) >= 0
    execute (openmode ==# 'edit' ? 'split' : openmode) .. ' ' .. fnameescape(source.path)
    cursor(source.lnum, 1)
    normal! zv
  endif
enddef

def OpenOverride(row: dict<any>, openmode: string)
  OpenDefinition(openmode ==# 'vsplit' ? row.hidden : row.active, openmode)
enddef

export def CompleteOverrideMode(lead: string, _: string, _2: number): list<string>
  return filter(['n', 'x', 'o', 'i', 'c'], (_, mode) => stridx(mode, lead) == 0)
enddef

export def ShowOverrides(argument: string)
  var mode = empty(argument) ? 'n' : argument
  if index(['n', 'x', 'o', 'i', 'c'], mode) < 0
    Notify('unknown mode: ' .. mode .. ' (use n, x, o, i or c)')
    return
  endif
  var pairs = Overrides(mode)
  if empty(pairs)
    echo '[SimpleWhichKey] no buffer overrides in mode ' .. mode
    return
  endif
  var scripts: dict<string> = {}
  for script in getscriptinfo()
    scripts[script.sid] = script.name
  endfor
  var finder = exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
  var rows: list<dict<any>> = []
  var report = ['[SimpleWhichKey] buffer overrides in mode ' .. mode]
  for pair in pairs
    var local_source = Definition(pair.local, scripts)
    var hidden = Definition(pair.global, scripts)
    var display = pair.keys .. '  ' .. local_source.label .. '  overrides  ' .. hidden.label
    if !finder
      add(report, display)
      continue
    endif
    # Keep RHS text out of the message history. It is only preview/search
    # data and can contain commands, control characters or expressions.
    var preview = [pair.keys .. '  (' .. mode .. ')', '', 'Buffer  ' .. local_source.label,
      strtrans(pair.local.rhs), '', 'Global  ' .. hidden.label, strtrans(pair.global.rhs)]
    add(rows, {display: display, search: join(preview, ' '), preview_lines: preview,
      preview_title: 'Mapping definitions', active: local_source, hidden: hidden})
  endfor
  if !finder
    echo join(report, "\n")
    return
  endif
  simplefinder#Pick({title: 'Buffer overrides (' .. mode .. ')', key: 'search', items: rows,
    hint: '⏎ buffer source  ^v global source  ^f filter  ^e preview  esc', Accept: OpenOverride})
enddef

def SameMapping(entry: dict<any>, layer: string): bool
  var current = maparg(entry.lhs, layer, false, true)
  if empty(current)
    return false
  endif
  for field in ['lhsraw', 'rhs', 'expr', 'noremap', 'buffer', 'sid', 'lnum', 'script', 'nowait']
    if get(entry, field, v:null) !=# get(current, field, v:null)
      return false
    endif
  endfor
  return true
enddef

def MappingOrigin(): list<number>
  # Changing a selection can leave both the cursor and changedtick intact.
  return [win_getid(), bufnr(), b:changedtick, line('.'), col('.'),
    get(b:, 'simplemulti_revision', 0)]
enddef

def RunMapping(row: dict<any>, openmode: string)
  if openmode !=# 'edit'
    if row.path ==# '' || row.lnum < 1 || !filereadable(row.path)
      Notify('this mapping has no readable source file')
      return
    endif
    if index(['split', 'vsplit', 'tabedit'], openmode) >= 0
      execute openmode .. ' ' .. fnameescape(row.path)
      cursor(row.lnum, 1)
      normal! zv
    endif
    return
  endif
  # Never execute RHS text or replay forgotten keys as ordinary motions.
  # A resumed search can outlive a filetype, a binding or its <Plug> target.
  if MappingOrigin() != row.origin
      || !SameMapping(row.binding, row.layer)
      || (!empty(row.target) && !SameMapping(row.target, row.layer))
      || (row.layer ==# 'x' && VisualContext() !=# row.visual)
      || Ignored(row.raw, IgnoreRules())
    Notify('mapping or editing context changed. Run :SimpleWhichKeySearch again')
    return
  endif
  if row.layer ==# 'x'
    normal! gv
    # Vim 9.1 reports Ex mode throughout a headless script, even with
    # Visual active. The saved marks and visualmode() were verified above.
    if mode() !=# row.visual[0] && mode(1) !~# '^c[ev]$'
      execute "normal! \<Esc>"
      return
    endif
  endif
  Feed(row.raw, row.layer)
enddef

def VisualContext(): list<any>
  return [visualmode(), getpos("'<"), getpos("'>"), &selection]
enddef

export def SearchVisual(query: string = '')
  if index(['v', 'V', "\<C-v>"], mode()) >= 0
    execute "normal! \<Esc>"
  endif
  if line("'<") <= 0 || line("'>") <= 0 || empty(visualmode())
    Notify('select text first')
    return
  endif
  SearchMappings(query, 'x')
enddef

export def Search(query: string = '')
  SearchMappings(query, 'n')
enddef

# Resolve local precedence and alternate encodings once per operation.
def EffectiveMappings(layer: string): dict<dict<any>>
  var effective: dict<dict<any>> = {}
  for entry in Mappings()
    iterations += 1
    if get(entry, 'abbr', 0) || !ModeMatches(get(entry, 'mode', ''), layer)
      continue
    endif
    var raw = MatchingLhs(entry, '')
    if raw !=# '' && (!has_key(effective, raw) || get(entry, 'buffer', 0))
      effective[raw] = entry
    endif
  endfor
  return effective
enddef

# Snapshot the effective bindings once. A plug target already
# exposed by a shortcut is searchable on that shortcut's row. Include the
# suite's remaining targets so new commands need no new default bindings.
def SearchMappings(query: string, layer: string)
  if exists(':SimpleFinderFiles') != 2 && !exists('*simplefinder#Pick')
    Notify('search requires SimpleFinder. Use :SimpleWhichKeyList to browse')
    return
  endif
  var effective = EffectiveMappings(layer)
  # A shortcut may invoke the same command directly. Only recognize an
  # identical, unambiguous <Cmd>Name<CR> or <Cmd>Name!<CR> pair. Script-local
  # calls, expressions, command arguments and sequences keep their own rows.
  var commands: dict<string> = {}
  for [raw, entry] in items(effective)
    if entry.lhs =~? '^<Plug>(simple' && !entry.expr && entry.rhs =~# '^<Cmd>\u\w*!\=<CR>$'
      commands[entry.rhs] = has_key(commands, entry.rhs) ? '' : raw
    endif
  endfor
  var bound: dict<bool> = {}
  for [raw, entry] in items(effective)
    if entry.rhs =~? '^<Plug>'
      bound[simplewhichkey#keys#Termcodes(entry.rhs)] = true
    elseif !entry.expr && get(commands, entry.rhs, '') !=# ''
        && entry.lhs !~? '^<\%(Plug\|SNR\)>' && !simplewhichkey#keys#IsMouse(raw)
      bound[commands[entry.rhs]] = true
    endif
  endfor
  var scripts: dict<string> = {}
  for script in getscriptinfo()
    scripts[script.sid] = script.name
  endfor
  var origin = MappingOrigin()
  var visual = layer ==# 'x' ? VisualContext() : []
  var layer_name = layer ==# 'x' ? 'Visual' : 'Normal'
  var chinese = v:lang =~? '^zh' || query =~# '[一-龥]'
  var rows: list<dict<any>> = []
  var rules = IgnoreRules()
  for raw in sort(keys(effective))
    var entry = effective[raw]
    var keys = simplewhichkey#keys#Label(raw)
    var plug = keys =~? '^<Plug>'
    if entry.rhs ==# '' || entry.rhs =~# HOOK_MARKER || entry.rhs =~? '^<Nop>$'
        || keys ==? '<Plug>(simplewhichkey-search)'
        || entry.rhs =~? 'SimpleWhichKey#\=Search\|<Plug>(simplewhichkey-search)'
        || keys =~? '^<SNR>' || (!plug && simplewhichkey#keys#IsMouse(raw))
        || (plug && (keys !~? '^<Plug>(simple' || has_key(bound, raw))) || Ignored(raw, rules)
      continue
    endif
    var target: dict<any> = {}
    var direct = !plug && !entry.expr && get(commands, entry.rhs, '') !=# ''
    if entry.rhs =~? '^<Plug>'
      target = get(effective, simplewhichkey#keys#Termcodes(entry.rhs), {})
      if empty(target)
        continue
      endif
    elseif direct
      target = effective[commands[entry.rhs]]
    endif
    var label = Registered(layer, raw)
    if direct && label ==# ''
      label = get(plug_descriptions, target.lhs, '')
    endif
    if label ==# ''
      label = plug ? get(plug_descriptions, keys, '') : DeriveDescription(entry, layer)
    endif
    var action = plug ? substitute(keys, '\c^<Plug>(\(.*\))$', '\1', '') : keys
    var terms = ''
    if plug || !empty(target)
      var name = plug ? action : substitute(target.lhs, '\c^<Plug>(\(.*\))$', '\1', '')
      terms = simplewhichkey#actions#Terms(name, layer)
      if chinese && terms !=# '' && (label ==# '' || label ==# name)
        label = matchstr(terms, '^\S\+')
      endif
    elseif layer ==# 'n' && !entry.expr && stridx(entry.rhs, '<Cmd>') == 0
      terms = simplewhichkey#actions#CommandTerms(entry.rhs)
    endif
    var display = label ==# '' || label ==# action ? action : action .. '  ' .. label
    var path = get(scripts, entry.sid, '')
    var lnum = path ==# '' ? 0 : get(entry, 'lnum', 0)
    var scope = get(entry, 'buffer', 0) ? 'Buffer' : 'Global'
    var preview = [display, '', scope .. ' · ' .. layer_name, keys, '→ ' .. entry.rhs]
    if direct
      add(preview, '≡ ' .. target.lhs)
    elseif !empty(target)
      add(preview, '→ ' .. target.rhs)
    endif
    if terms !=# '' && terms !=# label
      add(preview, terms)
    endif
    if lnum > 0
      extend(preview, ['', path .. ':' .. lnum, 'Ctrl-V  Open definition'])
    endif
    var search = display .. ' ' .. terms .. ' ' .. entry.rhs .. ' '
      .. (direct ? target.lhs : get(target, 'rhs', ''))
    add(rows, {display: display, text: display, search: search,
      aliases: [label, action] + split(terms),
      path: path, lnum: lnum, col: 1, preview_lines: preview, preview_title: 'Mapping',
      raw: raw, binding: entry, target: target, origin: origin, layer: layer, visual: visual})
  endfor
  if empty(rows)
    Notify('no searchable ' .. layer_name .. ' mappings in this buffer')
    return
  endif
  simplefinder#Pick({title: layer ==# 'x' ? 'Visual actions' : 'Keys & actions', query: query, key: 'search', exact_key: 'aliases',
    hint: '⏎ run  ^v source  ^f edit  ^e preview  esc', items: rows, Accept: RunMapping})
enddef

# Sorted raw LHS values make continuations adjacent. Indexing by the
# effective binding also collapses control-key aliases and hidden globals.
def PrefixPairs(mode: string, limit: number = 0): list<dict<any>>
  var bindings = EffectiveMappings(mode)
  var raws = sort(filter(keys(bindings), (_, raw) => bindings[raw].rhs !~# HOOK_MARKER))
  var pairs: list<dict<any>> = []
  for i in range(len(raws))
    var j = i + 1
    while j < len(raws) && simplewhichkey#keys#StartsWith(raws[j], raws[i])
      add(pairs, {short: simplewhichkey#keys#Label(raws[i]), long: simplewhichkey#keys#Label(raws[j]),
        first: bindings[raws[i]], second: bindings[raws[j]]})
      if limit > 0 && len(pairs) >= limit
        return pairs
      endif
      j += 1
    endwhile
  endfor
  return pairs
enddef

export def Conflicts(mode: string = 'n'): list<dict<string>>
  return mapnew(PrefixPairs(mode), (_, pair) => ({short: pair.short, long: pair.long}))
enddef

def OpenPrefix(row: dict<any>, openmode: string)
  if row.origin !=# [win_getid(), bufnr()] || !SameMapping(row.first, row.layer)
        || !SameMapping(row.second, row.layer)
    Notify('mapping or source window changed. Run :SimpleWhichKeyPrefixes again')
    return
  endif
  OpenDefinition(openmode ==# 'vsplit' ? row.extended : row.prefix, openmode)
enddef

def Scope(binding: dict<any>): string
  return (binding.buffer ? 'Buffer' : 'Global') .. (binding.nowait ? ' <nowait>' : '')
enddef

# One short binding can occur in thousands of rows. Bound copies of its
# right-hand side in both the Finder search text and preview.
def PrefixRhs(rhs: string): string
  var head = strcharpart(rhs, 0, 512)
  return strtrans(head) .. (len(head) < len(rhs) ? '…' : '')
enddef

# Keep potentially sensitive RHS text in the interactive preview only.
# A <nowait> flag by itself cannot predict the order of Vim's matches.
export def ShowPrefixes(argument: string = '')
  var mode = empty(argument) ? 'n' : argument
  if index(['n', 'x', 'o', 'i', 'c'], mode) < 0
    Notify('unknown mode: ' .. mode .. ' (use n, x, o, i or c)')
    return
  endif
  const LIMIT = 2048
  var pairs = PrefixPairs(mode, LIMIT + 1)
  if empty(pairs)
    echo '[SimpleWhichKey] no shared mapping prefixes in mode ' .. mode
    return
  endif
  var title = printf('Mapping prefixes (%s, %s)', mode, &timeout ? &timeoutlen .. ' ms' : 'notimeout')
  if len(pairs) > LIMIT
    remove(pairs, -1)
    title ..= ' [first ' .. LIMIT .. ']'
  endif
  var scripts: dict<string> = {}
  for script in getscriptinfo()
    scripts[script.sid] = script.name
  endfor
  var finder = exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
  var origin = [win_getid(), bufnr()]
  var rows: list<dict<any>> = []
  var report = ['[SimpleWhichKey] ' .. title]
  for pair in pairs
    var prefix = Definition(pair.first, scripts)
    var extended = Definition(pair.second, scripts)
    var display = pair.short .. ' → ' .. pair.long .. '  ' .. Scope(pair.first) .. ' / ' .. Scope(pair.second)
    if !finder
      add(report, display .. '  ' .. prefix.label .. '  ' .. extended.label)
      continue
    endif
    var preview = [pair.short .. '  ' .. Scope(pair.first), prefix.label, PrefixRhs(pair.first.rhs),
      '', pair.long .. '  ' .. Scope(pair.second), extended.label, PrefixRhs(pair.second.rhs)]
    add(rows, {display: display, search: join(preview, ' '), preview_lines: preview,
      preview_title: 'Mapping definitions', prefix: prefix, extended: extended, layer: mode,
      first: pair.first, second: pair.second, origin: origin})
  endfor
  if !finder
    echo join(report, "\n")
    return
  endif
  simplefinder#Pick({title: title, key: 'search', items: rows, Accept: OpenPrefix,
    hint: '⏎ short source  ^v long source  ^f filter  ^e preview  esc'})
enddef

# The first sorted key that is at least the requested sequence is either an
# exact match, a continuation, or already past every possible continuation.
def Covers(known: list<string>, sequence: string): bool
  var lo = 0
  var hi = len(known)
  while lo < hi
    var mid = (lo + hi) / 2
    if known[mid] <# sequence
      lo = mid + 1
    else
      hi = mid
    endif
  endwhile
  return lo < len(known) && stridx(known[lo], sequence) == 0
enddef

# Registered descriptions that name a sequence nothing provides.  A description
# for a key that does not exist is silently ignored everywhere else, so a typo
# in Describe() has no other symptom than the name never appearing.
export def Orphans(mode: string = 'n'): list<string>
  var known = sort(UserMappings(mode) + keys(simplewhichkey#builtin#Table(mode)))
  var out: list<string> = []
  for registry in [get(descriptions, mode, {}), get(group_names, mode, {})]
    for sequence in keys(registry)
      if !Covers(known, sequence)
        add(out, simplewhichkey#keys#Label(sequence))
      endif
    endfor
  endfor
  return sort(out)
enddef

# :SimpleWhichKeyConflicts
export def Report()
  OpenSnapshot()
  defer CloseSnapshot()
  var lines = ['[SimpleWhichKey] conflicts']
  if !&timeout
    add(lines, "  [WARN] 'notimeout' is set: Vim never dispatches an ambiguous")
    add(lines, '         prefix on its own, so a prefix that other mappings')
    add(lines, '         extend can never reach the panel')
  elseif &timeoutlen > 1000
    add(lines, printf('  [WARN] timeoutlen is %d ms: every prefix that other',
      &timeoutlen))
    add(lines, '         mappings extend waits that long before its panel opens')
  endif
  for mode in sort(keys(hooks))
    add(lines, printf('  mode %s', mode))
    var conflicts = Conflicts(mode)
    if empty(conflicts)
      add(lines, '    no shared mapping prefixes')
    endif
    for pair in conflicts
      add(lines, printf('    %-16s also starts %s', pair.short, pair.long))
    endfor
    for pair in Overrides(mode)
      add(lines, printf('    %-16s buffer overrides global (:SimpleWhichKeyOverrides %s)',
        pair.keys, mode))
    endfor
    for label in Orphans(mode)
      add(lines, printf('    %-16s described, but nothing is mapped there',
        label))
    endfor
    for lhs in get(hooks, mode, [])
      if empty(Level(mode, simplewhichkey#keys#Termcodes(lhs)))
        # Registers and marks come from live state, so "nothing" here can be a
        # true but momentary answer; say so rather than implying it is broken.
        add(lines, printf('    %-16s hooked, but lists nothing right now', lhs))
      endif
    endfor
  endfor
  echo join(lines, "\n")
enddef

# ---------------------------------------------------------------------------
# Highlights and health
# ---------------------------------------------------------------------------

export def SetupHighlights()
  highlight default link SimpleWhichKeyNormal Normal
  highlight default link SimpleWhichKeyBorder Comment
  highlight default link SimpleWhichKeyKey Identifier
  highlight default link SimpleWhichKeyDesc Normal
  highlight default link SimpleWhichKeyGroup Function
  highlight default link SimpleWhichKeySeparator Comment
  simplewhichkey#panel#ResetProps()
enddef

def CountMappings(mode: string, sequence: string): number
  var total = 0
  for entries in PrefixMappings(mode, sequence)
    for entry in entries
      iterations += 1
      if get(entry, 'rhs', '') !~# HOOK_MARKER && !empty(MatchingLhs(entry, sequence))
        total += 1
      endif
    endfor
  endfor
  return total
enddef

export def Health()
  OpenSnapshot(true)
  defer CloseSnapshot()
  var lines = ['[SimpleWhichKey] health']
  add(lines, printf('  vim            : %d.%d patch %d',
    v:version / 100, v:version % 100, v:versionlong % 10000))
  add(lines, printf('  popup window   : %s', has('popupwin') ? 'yes' : 'NO'))
  add(lines, printf('  text properties: %s', has('textprop') ? 'yes' : 'NO'))
  add(lines, printf('  enabled        : %s', Flag('simplewhichkey_enable', 1) ? 'yes' : 'no'))
  var configured_delay = get(g:, 'simplewhichkey_delay', 200)
  add(lines, printf('  delay          : %s (timeoutlen %d ms)',
    type(configured_delay) == v:t_number
      ? printf('%d ms', configured_delay)
      : string(configured_delay),
    &timeoutlen))
  var description_count = 0
  var group_count = 0
  for registered in values(descriptions)
    description_count += len(registered)
  endfor
  for registered in values(group_names)
    group_count += len(registered)
  endfor
  add(lines, printf('  descriptions   : %d entries, %d groups, %d by target',
    description_count, group_count, len(plug_descriptions)))
  var shadowed = 0
  var unknown = 0
  for mode in keys(hooks)
    shadowed += len(Conflicts(mode))
    unknown += len(Orphans(mode))
  endfor
  add(lines, printf(
    '  conflicts      : %d mapping(s) waiting for a longer one, '
    .. '%d description(s) naming nothing (:SimpleWhichKeyConflicts)',
    shadowed, unknown))
  if !&timeout
    add(lines, "  [WARN] 'notimeout' keeps an ambiguous prefix from dispatching")
  endif
  for [mode, prefixes] in items(hooks)
    add(lines, printf('  mode %s', mode))
    for lhs in prefixes
      # maparg() reports a current-buffer mapping first and can hide the
      # global slot whose ownership Health is describing.
      var entry = GlobalMapping(lhs, mode)
      var status = 'MISSING'
      if !empty(entry) && get(entry, 'rhs', '') =~# HOOK_MARKER
        status = 'hooked'
      elseif !empty(entry)
        status = 'taken by another mapping'
      endif
      var raw = simplewhichkey#keys#Termcodes(lhs)
      # The resolved delay belongs next to the prefix it applies to: with a
      # per-prefix table it is the only place the effective value is visible.
      add(lines, printf(
        '    %-10s %-24s %d mapping(s), %d built-in(s), %d ms',
        lhs,
        status,
        CountMappings(mode, raw),
        len(filter(
          keys(simplewhichkey#builtin#Table(mode)),
          (_, key) => simplewhichkey#keys#StartsWith(key, raw))),
        ConfiguredDelay(mode, raw)))
    endfor
  endfor
  echo join(lines, "\n")
enddef
