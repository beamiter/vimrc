vim9script

# The bundled remote controller disconnects its old transport on reload.
if exists('*g:VimrcConfigureRemote') == 1
  g:VimrcConfigureRemote()
endif

# Plugins may load after vimrc.  Keep this entry point separate from the
# plugin's global function, and resolve that function only when invoked.
def g:VimrcPromptRemoteFind()
  if exists('*g:VimrcRemotePromptFind') == 1
    execute 'call g:VimrcRemotePromptFind()'
    return
  endif
  g:VimrcWarn('SimpleRemote 尚未就绪')
enddef
