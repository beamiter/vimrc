vim9script

set nomore
execute 'set runtimepath^=' .. fnameescape(getcwd())
g:simpleplug_auto_install = 0
g:simpleplug_daemon_path = getcwd() .. '/target/debug/simpleplug-daemon'
g:simpleplug_git_timeout = 15
g:simpleplug_hook_timeout = 15
g:simpleplug_sync_timeout = 20
runtime plugin/simpleplug.vim
g:activated = 0
simpleplug#Begin($BATCH .. '/home')
simpleplug#Plug($BATCH .. '/origin', {as: 'project', do: 'sh hook.sh'})
simpleplug#End()
writefile([], $BATCH .. '/ready' .. $CLIENT)
while !filereadable($BATCH .. '/go')
  sleep 20m
endwhile
PlugInstall!
var result = simpleplug#LastResult()
writefile([json_encode([result.installed, result.ok, g:activated])], $BATCH .. '/result' .. $CLIENT)
qa!
