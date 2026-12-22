vim9script
if exists('g:loaded_simplepreview')
  finish
endif
g:loaded_simplepreview = true
command! -nargs=* SimplePreviewStart simplepreview#Start([<f-args>])
command! SimplePreviewLogs simplepreview#Logs()
command! -nargs=* SimplePreviewFindLog simplepreview#FindLog(<q-args>)
command! -nargs=* SimplePreviewCopyLog simplepreview#CopyLog(<q-args>)
nnoremap <silent> <Plug>(simplepreview-find-log) <Cmd>SimplePreviewFindLog<CR>
command! -nargs=? SimplePreviewOpen simplepreview#Open(<q-args>)
command! SimplePreviewStatus echo simplepreview#Status()
command! SimplePreviewRestart simplepreview#Restart()
command! SimplePreviewStop simplepreview#Stop()
command! -bang -nargs=? SimplePreviewMedia simplepreview_media#Preview('auto', <q-args>, <bang>0 ? true : false)
command! -bang -nargs=? SimplePreviewImage simplepreview_media#Preview('image', <q-args>, <bang>0 ? true : false)
command! -bang -nargs=? SimplePreviewVideo simplepreview_media#Preview('video', <q-args>, <bang>0 ? true : false)
command! SimplePreviewMediaStatus echo simplepreview_media#Status()
command! SimplePreviewMediaStop simplepreview_media#Stop()
augroup SimplePreview
  autocmd!
  autocmd VimLeavePre * simplepreview#Stop() | simplepreview_media#Stop()
augroup END
