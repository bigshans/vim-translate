scriptencoding utf-8
if exists('g:loaded_translate')
    finish
endif
let g:loaded_translate = 1

" 刚 clone 下来时没有 doc/tags（用 :helptags 生成，不进仓库）
if !filereadable(expand('<sfile>:p:h:h') . '/doc/tags')
    silent! execute 'helptags ' . fnameescape(expand('<sfile>:p:h:h') . '/doc')
endif

" ===============
" 高亮
" ===============
" 都是 default link，可以在自己的配置里 highlight 覆盖
highlight default link TranslateWord    Title
highlight default link TranslatePhone   Directory
highlight default link TranslatePos     Type
highlight default link TranslateDef     Normal
highlight default link TranslateTrans   Normal
highlight default link TranslateSource  Comment
highlight default link TranslateIndex   LineNr
highlight default link TranslateNote    Comment

" ===============
" 命令
" ===============
" 一个命令管全部，行为靠参数决定：
"   --to=LANG        目标语言（等价 --target=）
"   --from=LANG      源语言（等价 --source=）
"   --replace        原地替换，不弹窗
"   --speak          只读发音
"   --provider=NAME  指定源（youdao / google / deepseek）
"   --ai             等价 --provider=deepseek
" 带 ! 在免费源之间轮换。给了范围就作用在范围上，否则用光标所在句子。
command! -range -nargs=* -bang -complete=customlist,translate#complete_args Translate
            \ call translate#cmd(<range>, <line1>, <line2>, <bang>0, <q-args>)

" 配置：显示/切换 dict、translate、ai 三类各用什么源
command! -nargs=* -complete=customlist,translate#provider#complete_config TranslateProvider
            \ call translate#provider#config(<f-args>)

" 翻译缓存：不带参数看条数，--clear 或 ! 清空
command! -bang -nargs=* -complete=customlist,translate#complete_cache TranslateCache
            \ call translate#cache_command(<bang>0 ? '--clear' : <q-args>)

" ===============
" 映射
" ===============
nnoremap <silent> <Plug>(translate-sentence) :<C-u>call translate#from_cursor()<CR>
xnoremap <silent> <Plug>(translate-selection) :<C-u>call translate#from_range(line("'<"), line("'>"))<CR>
nnoremap <silent> <Plug>(translate-replace) :<C-u>call translate#replace_cursor()<CR>
xnoremap <silent> <Plug>(translate-replace) :<C-u>call translate#replace_range(line("'<"), line("'>"))<CR>
nnoremap <silent> <Plug>(translate-speak) :<C-u>call translate#dict#speak(translate#current_word())<CR>

" 默认不设快捷键：需要就自己 map 到上面这些 <Plug>
"   nmap <Leader>tt <Plug>(translate-sentence)
"   xmap <Leader>tt <Plug>(translate-selection)
"   nmap <Leader>tr <Plug>(translate-replace)
"   xmap <Leader>tr <Plug>(translate-replace)
"   nmap <Leader>ts <Plug>(translate-speak)
