scriptencoding utf-8

" 有道词典：无 key、无签名 https://dict.youdao.com/jsonapi
" 返回音标（英/美）+ 按词性分组的中文释义 + 双语例句，音频可直接播

" ===============
" 请求
" ===============

function! translate#dict#youdao(text, ctx) abort
    let a:ctx.dict_raw = []
    let a:ctx.dict_err = []
    let cmd = translate#curl#prefix()
    call extend(cmd, [
                \ '--get',
                \ '-H', 'User-Agent: Mozilla/5.0',
                \ '--data-urlencode', 'q=' . a:text,
                \ get(g:, 'translate_youdao_url', 'https://dict.youdao.com/jsonapi'),
                \ ])
    call translate#proc#start(cmd, {
                \ 'line': function('s:on_line', [a:ctx]),
                \ 'err': function('s:on_err', [a:ctx]),
                \ 'done': function('s:on_done', [a:ctx]),
                \ })
endfunction

function! s:on_line(ctx, line) abort
    if has_key(a:ctx, 'dict_raw')
        call add(a:ctx.dict_raw, a:line)
    endif
endfunction

function! s:on_err(ctx, line) abort
    if !empty(trim(a:line)) && has_key(a:ctx, 'dict_err')
        call add(a:ctx.dict_err, a:line)
    endif
endfunction

function! s:on_done(ctx, status) abort
    if a:ctx.finished
        return
    endif
    let lines = []
    if a:status <= 0
        let lines = translate#dict#render(join(a:ctx.dict_raw, ''), a:ctx.text)
    endif
    if !empty(a:ctx.dict_err) && has_key(a:ctx, 'errors')
        call add(a:ctx.errors, join(a:ctx.dict_err, ' '))
    endif
    " 空 = 没查到词条，由上层退回到下一个源
    call translate#ctx_dict(a:ctx, lines)
endfunction

" ===============
" 解析 + 渲染
" ===============

" l.i 有时是字符串、有时是列表，统一成列表
function! s:l_text(node) abort
    let v = get(get(a:node, 'l', {}), 'i', '')
    if type(v) == v:t_list
        return v
    elseif type(v) == v:t_string
        return [v]
    endif
    return []
endfunction

" 从 jsonapi 的 JSON 里抽出一条词条；抽不到返回 {}
" a:1 可给查询词，用作查不到 return-phrase 时的兜底
function! translate#dict#entry(json, ...) abort
    if type(a:json) != v:t_string || empty(trim(a:json))
        return {}
    endif
    try
        let data = json_decode(a:json)
    catch
        return {}
    endtry
    if type(data) != v:t_dict
        return {}
    endif
    let words = get(get(data, 'ec', {}), 'word', [])
    if type(words) != v:t_list || empty(words) || type(words[0]) != v:t_dict
        return {}
    endif
    let w = words[0]

    let head = s:l_text(get(w, 'return-phrase', {}))
    let entry = {
                \ 'word': empty(head) ? (a:0 ? a:1 : '') : head[0],
                \ 'uk': get(w, 'ukphone', ''),
                \ 'us': get(w, 'usphone', ''),
                \ 'senses': [],
                \ 'examples': [],
                \ }

    for tr in get(w, 'trs', [])
        if type(tr) != v:t_dict
            continue
        endif
        for item in get(tr, 'tr', [])
            for str in s:l_text(item)
                if type(str) != v:t_string || empty(trim(str))
                    continue
                endif
                " 大多数释义带词性前缀，如 "int. 喂，你好…"；短语可能没有
                let m = matchlist(str, '^\(\a[A-Za-z.]\{0,8}\.\)\s\+\(.*\)$')
                if empty(m)
                    call add(entry.senses, ['', trim(str)])
                else
                    call add(entry.senses, [m[1], trim(m[2])])
                endif
            endfor
        endfor
    endfor

    if empty(entry.senses)
        return {}
    endif

    if get(g:, 'translate_dict_examples', 0)
        let pairs = get(get(data, 'blng_sents_part', {}), 'sentence-pair', [])
        if type(pairs) == v:t_list
            for p in pairs
                if type(p) != v:t_dict
                    continue
                endif
                let en = trim(get(p, 'sentence', ''))
                let zh = trim(get(p, 'sentence-translation', ''))
                if !empty(en)
                    call add(entry.examples, [en, zh])
                endif
            endfor
        endif
    endif

    return entry
endfunction

function! translate#dict#render(json, ...) abort
    let entry = translate#dict#entry(a:json, a:0 ? a:1 : '')
    if empty(entry)
        return []
    endif
    return translate#dict#lines(entry)
endfunction

" 词条 → 弹窗行（带 kind / spans 供高亮用）
function! translate#dict#lines(entry) abort
    let width = translate#dict#width()
    let rows = []

    let head = a:entry.word
    let phones = filter([a:entry.uk, a:entry.us], '!empty(v:val)')
    let phone = join(uniq(phones), ' / ')
    if empty(head)
        let head = ' '
    endif

    if empty(phone)
        call add(rows, {'text': head, 'spans': [[1, strlen(head) + 1, 'TranslateWord']]})
    elseif strdisplaywidth(head) + 2 + strdisplaywidth(phone) <= width
        let pad = width - strdisplaywidth(head) - strdisplaywidth(phone)
        let text = head . repeat(' ', pad) . phone
        " 只用 span 着色：单词一段、音标一段，中间的空白保持原样
        call add(rows, {
                    \ 'text': text,
                    \ 'kind': '',
                    \ 'spans': [[1, strlen(head) + 1, 'TranslateWord'],
                    \           [strlen(head) + pad + 1, strlen(text) + 1, 'TranslatePhone']],
                    \ })
    else
        call add(rows, {'text': head, 'spans': [[1, strlen(head) + 1, 'TranslateWord']]})
        call add(rows, {'text': '  ' . phone, 'kind': 'phone'})
    endif

    let maxn = max([1, get(g:, 'translate_dict_max_senses', 6)])
    let maxl = max([1, get(g:, 'translate_dict_sense_lines', 4)])
    let indent = 6
    let shown = 0
    for [pos, def] in a:entry.senses
        if shown >= maxn
            break
        endif
        let chunks = translate#dict#wrap(def, width - indent)
        if empty(chunks)
            continue
        endif
        let shown += 1
        call add(rows, {
                    \ 'text': printf('%-5s%s', empty(pos) ? '' : pos, chunks[0]),
                    \ 'kind': 'def',
                    \ 'spans': empty(pos) ? [] : [[1, 6, 'TranslatePos']],
                    \ })
        let cap = min([len(chunks) - 1, maxl - 1])
        for rest in chunks[1 : cap]
            call add(rows, {'text': repeat(' ', indent) . rest, 'kind': 'def'})
        endfor
        if len(chunks) > maxl
            call add(rows, {'text': repeat(' ', indent) . '…', 'kind': 'note'})
        endif
    endfor
    let total = len(a:entry.senses)
    if total > shown
        call add(rows, {'text': printf('%-5s… 还有 %d 条释义', '', total - shown), 'kind': 'note'})
    endif

    if !empty(a:entry.examples)
        call add(rows, {'text': ''})
        for pair in a:entry.examples[:1]
            for line in translate#dict#wrap(pair[0], width - 2)
                call add(rows, {'text': '  ' . line, 'kind': 'src'})
            endfor
            for line in translate#dict#wrap(pair[1], width - 2)
                call add(rows, {'text': '  ' . line, 'kind': 'def'})
            endfor
        endfor
    endif

    return rows
endfunction

" 弹窗可用内容宽度（减去边框和 padding，留一点余量）
function! translate#dict#width() abort
    return max([20, get(g:, 'translate_width', 60) - 7])
endfunction

" 不能出现在行首的标点（避头）
let s:nobreak_head = '，。；：！？、）】》」』”’…—～·%'
" 不能出现在行尾的标点（避尾）
let s:nobreak_tail = '（【《「『“‘'

" 按显示宽度折行，中文算 2 列，并做简单的避头尾处理
function! translate#dict#wrap(text, width) abort
    let out = []
    let cur = ''
    for ch in split(a:text, '\zs')
        if empty(cur) || strdisplaywidth(cur . ch) <= a:width
            let cur .= ch
            continue
        endif
        if stridx(s:nobreak_head, ch) >= 0
            " 行首禁则：宁可让这行超一点，也别把标点甩到下一行
            let cur .= ch
            continue
        endif
        let last = matchstr(cur, '.$')
        if !empty(last) && stridx(s:nobreak_tail, last) >= 0
            " 行尾禁则：把开括号挪到下一行
            call add(out, strpart(cur, 0, strlen(cur) - strlen(last)))
            let cur = last . ch
            continue
        endif
        " 英文按词折行，别把单词劈成两半
        if ch =~# '^[0-9A-Za-z]$' && last =~# '^[0-9A-Za-z]$'
            let cut = strridx(cur, ' ')
            if cut > 0
                call add(out, strpart(cur, 0, cut))
                let cur = trim(strpart(cur, cut + 1)) . ch
                continue
            endif
        endif
        call add(out, cur)
        let cur = ch
    endfor
    if !empty(cur)
        call add(out, cur)
    endif
    return out
endfunction

" ===============
" 发音
" ===============

" type: 1 = 英音，2 = 美音
function! translate#dict#speak(word, ...) abort
    let type = a:0 ? a:1 : get(g:, 'translate_speech_accent', 2)
    let word = trim(a:word)
    if empty(word)
        return
    endif
    let base = get(g:, 'translate_youdao_voice',
                \ 'https://dict.youdao.com/dictvoice')
    let url = base . '?audio=' . substitute(word, ' ', '%20', 'g') . '&type=' . type

    let cmd = s:player_cmd(url)
    if empty(cmd)
        echohl WarningMsg
        echomsg 'translate: 找不到播放器（mpv / ffplay）'
        echohl None
        return
    endif
    call translate#proc#start(cmd, {})
endfunction

function! s:player_cmd(url) abort
    let custom = get(g:, 'translate_player', '')
    if !empty(custom)
        return split(custom) + [a:url]
    endif
    let proxy = translate#curl#proxy()
    if executable('mpv')
        let cmd = ['mpv', '--no-video', '--really-quiet', '--no-terminal']
        if !empty(proxy)
            call extend(cmd, ['--http-proxy', proxy])
        endif
        return cmd + [a:url]
    elseif executable('ffplay')
        let cmd = ['ffplay', '-nodisp', '-autoexit', '-loglevel', 'quiet']
        if !empty(proxy)
            call extend(cmd, ['-http_proxy', proxy])
        endif
        return cmd + [a:url]
    endif
    return []
endfunction
