scriptencoding utf-8

" 单例弹窗：Vim 用 popup，Neovim 用浮动窗口
let s:popup = 0
let s:buf = -1
let s:win = -1
let s:rows = []
let s:last_error = ''
" 打开时刻：用来忽略命令收尾时 Vim 自己挪光标引发的 CursorMoved
let s:opened_at = reltime()
" 已经建过的 prop type，key 是高亮组名
let s:prop_types = {}
let s:ns = -1

" 行 kind → 高亮组
let s:kind_groups = {
            \ 'word':  'TranslateWord',
            \ 'phone': 'TranslatePhone',
            \ 'pos':   'TranslatePos',
            \ 'def':   'TranslateDef',
            \ 'trans': 'TranslateTrans',
            \ 'src':   'TranslateSource',
            \ 'idx':   'TranslateIndex',
            \ 'note':  'TranslateNote',
            \ }

" 重新挂上「用户一动手就关」的自动命令
function! s:arm_close() abort
    augroup translate_popup_close
        autocmd!
        autocmd CursorMoved,InsertEnter,CmdlineEnter,WinLeave,BufLeave *
                    \ ++once call s:on_user_action()
    augroup END
endfunction

function! s:on_user_action() abort
    if !translate#ui#is_open()
        return
    endif
    " 视觉选区/命令行命令收尾时 Vim 会把光标挪回选区开头，这不是用户动作，
    " 忽略一次并重新挂上
    if reltimefloat(reltime(s:opened_at)) < get(g:, 'translate_close_grace', 0.25)
        call s:arm_close()
        return
    endif
    call translate#ui#close()
endfunction

function! s:kind_group(kind) abort
    return get(s:kind_groups, a:kind, '')
endfunction

function! s:width() abort
    return get(g:, 'translate_width', 60)
endfunction

function! s:maxheight() abort
    return get(g:, 'translate_maxheight', 20)
endfunction

" 允许传字符串列表，也允许传 {'text', 'kind', 'spans'} 的行
function! s:normalize(rows) abort
    let out = []
    for row in a:rows
        if type(row) == v:t_dict
            call add(out, {
                        \ 'text': get(row, 'text', ''),
                        \ 'kind': get(row, 'kind', ''),
                        \ 'spans': get(row, 'spans', []),
                        \ })
        else
            call add(out, {'text': row, 'kind': '', 'spans': []})
        endif
    endfor
    return empty(out) ? [{'text': '', 'kind': '', 'spans': []}] : out
endfunction

function! translate#ui#open(title) abort
    let s:opened_at = reltime()
    call translate#ui#close()
    let s:rows = []
    if has('nvim')
        call s:nvim_open(a:title)
    else
        call s:vim_open(a:title)
    endif
endfunction

function! translate#ui#set(rows) abort
    let rows = s:normalize(a:rows)
    let s:rows = rows
    if has('nvim')
        call s:nvim_set(rows)
    else
        call s:vim_set(rows)
    endif
endfunction

function! translate#ui#close() abort
    if has('nvim')
        if s:win != -1 && nvim_win_is_valid(s:win)
            call nvim_win_close(s:win, v:true)
        endif
        let s:win = -1
        let s:buf = -1
    else
        if s:popup != 0
            if !empty(popup_getpos(s:popup))
                call popup_close(s:popup)
            endif
            let s:popup = 0
        endif
    endif
endfunction

function! translate#ui#last_error() abort
    return s:last_error
endfunction

function! translate#ui#is_open() abort
    if has('nvim')
        return s:win != -1 && nvim_win_is_valid(s:win)
    endif
    return s:popup != 0 && !empty(popup_getpos(s:popup))
endfunction

" 当前内容的纯文本行（测试 / 别的插件取用）
function! translate#ui#text() abort
    return map(copy(s:rows), 'v:val.text')
endfunction

" ===============
" Vim popup
" ===============

function! s:vim_open(title) abort
    try
        let s:popup = popup_atcursor(['…'], {
                    \ 'title': ' ' . a:title . ' ',
                    \ 'border': [],
                    \ 'padding': [0, 1, 0, 1],
                    \ 'minwidth': s:width(),
                    \ 'maxwidth': s:width(),
                    \ 'maxheight': s:maxheight(),
                    \ 'scrollbar': 1,
                    \ 'wrap': 1,
                    \ 'mapping': 1,
                    \ 'filter': function('s:vim_filter'),
                    \ })
        " 关弹窗只认 <Esc> 和真实动作，不吞任意按键
        call s:arm_close()
    catch
        " 无界面（ex 模式等）时退化为静默
        let s:last_error = v:exception
        let s:popup = 0
    endtry
endfunction

function! s:vim_set(rows) abort
    if s:popup == 0 || empty(popup_getpos(s:popup))
        return
    endif
    call popup_settext(s:popup, map(copy(a:rows), 'v:val.text'))
    call s:vim_props(a:rows)
endfunction

" 给每一行按 kind / spans 加 text property
function! s:vim_props(rows) abort
    let buf = winbufnr(s:popup)
    if buf <= 0
        return
    endif
    " 弹窗文本换过以后，旧属性的位置就没意义了
    silent! call prop_clear(1, max([1, len(a:rows) + 50]), {'bufnr': buf})

    for i in range(len(a:rows))
        let row = a:rows[i]
        let group = s:kind_group(row.kind)
        if !empty(group) && !empty(row.text)
            call s:add_prop(buf, i + 1, 1, strlen(row.text) + 1, group)
        endif
        for span in row.spans
            if len(span) >= 3 && span[1] > span[0]
                call s:add_prop(buf, i + 1, span[0], span[1], span[2])
            endif
        endfor
    endfor
endfunction

function! s:add_prop(buf, lnum, col, endcol, group) abort
    let type = 'translate_' . tolower(a:group)
    if !has_key(s:prop_types, a:group)
        silent! call prop_type_add(type, {'highlight': a:group})
        let s:prop_types[a:group] = type
    endif
    call prop_add_list({'bufnr': a:buf, 'type': s:prop_types[a:group]},
                \ [[a:lnum, a:col, a:lnum, a:endcol]])
endfunction

function! s:vim_filter(id, key) abort
    " 只吃 <Esc>；其他键原样放行，由 autocmd 负责收弹窗
    if a:key !=# "\<Esc>"
        return 0
    endif
    call popup_close(a:id)
    let s:popup = 0
    return 1
endfunction

" ===============
" Neovim float
" ===============

function! s:nvim_open(title) abort
    try
        if s:ns == -1
            let s:ns = nvim_create_namespace('vim-translate')
        endif
        let s:buf = nvim_create_buf(v:false, v:true)
        let s:win = nvim_open_win(s:buf, v:false, {
                    \ 'relative': 'cursor',
                    \ 'row': 1,
                    \ 'col': 0,
                    \ 'width': s:width(),
                    \ 'height': 1,
                    \ 'style': 'minimal',
                    \ 'border': 'single',
                    \ 'title': ' ' . a:title . ' ',
                    \ 'title_pos': 'left',
                    \ })
        call nvim_buf_set_keymap(s:buf, 'n', '<Esc>',
                    \ ':call translate#ui#close()' . "\<CR>",
                    \ {'noremap': v:true, 'silent': v:true})
        call s:arm_close()
    catch
        let s:last_error = v:exception
        let s:win = -1
        let s:buf = -1
    endtry
endfunction

function! s:nvim_set(rows) abort
    if s:win == -1 || !nvim_win_is_valid(s:win)
        return
    endif
    let h = max([1, min([len(a:rows), s:maxheight()])])
    call nvim_win_set_height(s:win, h)
    call nvim_buf_set_lines(s:buf, 0, -1, v:false,
                \ map(copy(a:rows), 'v:val.text'))
    call nvim_buf_clear_namespace(s:buf, s:ns, 0, -1)

    for i in range(len(a:rows))
        let row = a:rows[i]
        let group = s:kind_group(row.kind)
        if !empty(group) && !empty(row.text)
            call nvim_buf_add_highlight(s:buf, s:ns, group, i, 0, -1)
        endif
        for span in row.spans
            if len(span) >= 3 && span[1] > span[0]
                call nvim_buf_add_highlight(s:buf, s:ns, span[2], i,
                            \ span[0] - 1, span[1] - 1)
            endif
        endfor
    endfor
endfunction
