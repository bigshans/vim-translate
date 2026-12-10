scriptencoding utf-8

" 进程内缓存：键为 provider 链 + 目标语言 + 原文
let s:cache = {}
" 当前活动的上下文，用于丢弃过期任务的回调
let s:current = {}
" 最近一次渲染结果（给测试/别的插件取用）
let s:last = []

" ===============
" 对外入口
" ===============

" 命令入口。a:range: 0=未给范围, 1=给了范围
" a:bang: 在免费源之间轮换；a:args: 直接给的文本
function! translate#cmd(range, line1, line2, bang, args) abort
    let parsed = translate#parse_args(a:args)
    let provider = parsed.provider
    if empty(provider) && a:bang
        let provider = translate#provider#rotate()
    endif
    let opts = {'sl': parsed.sl, 'tl': parsed.tl}

    if parsed.speak
        return translate#dict#speak(empty(parsed.text)
                    \ ? translate#current_word() : parsed.text)
    endif

    if parsed.replace
        if !empty(parsed.text)
            echohl WarningMsg
            echomsg 'translate: --replace 作用在光标/选区上，不接受文本参数'
            echohl None
            return
        endif
        if a:range
            return translate#replace_range(a:line1, a:line2, provider, opts)
        endif
        return translate#replace_cursor(provider, opts)
    endif

    return s:dispatch(a:range, a:line1, a:line2, parsed.text, provider, opts)
endfunction

" 三个入口共用：文本 → 选区 → 光标句子
function! s:dispatch(range, line1, line2, text, provider, opts) abort
    if !empty(a:text)
        return translate#submit(a:text, a:provider, a:opts)
    endif
    if a:range
        return translate#submit(join(getline(a:line1, a:line2), "\n"),
                    \ a:provider, a:opts)
    endif
    return translate#submit(translate#cursor_text(), a:provider, a:opts)
endfunction

" 视觉选中的行
function! translate#from_range(line1, line2, ...) abort
    let provider = a:0 ? a:1 : ''
    return translate#submit(join(getline(a:line1, a:line2), "\n"), provider)
endfunction

" 光标所在句子（按标点在本行内扩句；没有标点则整行）
function! translate#from_cursor(...) abort
    let provider = a:0 ? a:1 : ''
    return translate#submit(translate#cursor_text(), provider)
endfunction

" 光标所在句子（没标点就整行）
function! translate#cursor_text() abort
    let line = getline(line('.'))
    let sent = translate#sentence_at(line, col('.') - 1)
    return empty(sent) ? trim(line) : sent
endfunction

" ===============
" 翻译并替换原文
" ===============

" 替换整行（或选中的多行，逐行一对一替换）
function! translate#replace_range(line1, line2, ...) abort
    let provider = a:0 ? a:1 : ''
    let opts = a:0 > 1 ? a:2 : {}
    let lines = getline(a:line1, a:line2)
    if empty(lines)
        return
    endif

    if len(lines) == 1
        let orig = lines[0]
        if empty(trim(orig))
            return
        endif
        call s:replace_submit(trim(orig), provider, {
                    \ 'bufnr': bufnr('%'),
                    \ 'lnum': a:line1,
                    \ 'orig': orig,
                    \ 'expect': trim(orig),
                    \ 'mode': 'line',
                    \ }, opts)
        return
    endif

    let todo = []
    for i in range(len(lines))
        if !empty(trim(lines[i]))
            call add(todo, [a:line1 + i, lines[i]])
        endif
    endfor
    if empty(todo)
        return
    endif
    let max = get(g:, 'translate_replace_maxlines', 20)
    if len(todo) > max
        echohl WarningMsg
        echomsg printf('translate: 一次最多替换 %d 行（当前 %d 行）', max, len(todo))
        echohl None
        return
    endif

    echo printf('translate: 翻译并替换 %d 行…', len(todo))
    let bufnr = bufnr('%')
    for [lnum, orig] in todo
        call s:replace_submit(trim(orig), provider, {
                    \ 'bufnr': bufnr,
                    \ 'lnum': lnum,
                    \ 'orig': orig,
                    \ 'expect': trim(orig),
                    \ 'mode': 'line',
                    \ }, opts)
    endfor
endfunction

" 只替换光标所在的句子，行内其他内容不动
function! translate#replace_cursor(...) abort
    let provider = a:0 ? a:1 : ''
    let opts = a:0 > 1 ? a:2 : {}
    let lnum = line('.')
    let line = getline(lnum)
    let span = s:sentence_span_bytes(line, col('.') - 1)
    if empty(span)
        return translate#replace_range(lnum, lnum, provider, opts)
    endif
    let [sb, eb] = span
    let sent = trim(strpart(line, sb, eb - sb))
    if empty(sent)
        return translate#replace_range(lnum, lnum, provider, opts)
    endif
    call s:replace_submit(sent, provider, {
                \ 'bufnr': bufnr('%'),
                \ 'lnum': lnum,
                \ 'orig': line,
                \ 'expect': trim(line),
                \ 'mode': 'inline',
                \ 'sb': sb,
                \ 'eb': eb,
                \ }, opts)
endfunction

function! s:replace_submit(text, provider, target, opts) abort
    " 替换模式不用词典：词典结果没法塞回原文
    let provider = empty(a:provider) ? translate#provider#default('translate') : a:provider
    if translate#provider#kind(provider) ==# 'dict'
        let provider = translate#provider#default('translate')
    endif
    let opts = copy(a:opts)
    let opts.sink = 'replace'
    let opts.target = a:target
    call translate#submit(a:text, provider, opts)
endfunction

" 异步回调里落地。setbufline() 不需要切窗口，改的又是原来那个 buffer
function! translate#replace_apply(ctx) abort
    let t = a:ctx.target
    if empty(t) || !bufexists(get(t, 'bufnr', -1))
        return
    endif
    let lnum = t.lnum
    let cur = getbufline(t.bufnr, lnum, lnum)
    if empty(cur) || trim(cur[0]) !=# t.expect
        echohl WarningMsg
        echomsg 'translate: 原文已被改动，放弃替换'
        echohl None
        return
    endif

    let text = s:join_text(a:ctx.trans)
    if empty(text)
        return
    endif

    if get(t, 'mode', 'line') ==# 'inline'
        " 保住原来句子两侧的空白，避免中文和西文黏在一起
        let raw = strpart(cur[0], t.sb, t.eb - t.sb)
        let lead = matchstr(raw, '^\s*')
        let trail = matchstr(raw, '\s*$')
        let newline = strpart(cur[0], 0, t.sb) . lead . text . trail
                    \ . strpart(cur[0], t.eb)
        call s:put_line(t.bufnr, lnum, newline)
        return
    endif

    let indent = matchstr(t.orig, '^\s*')
    call s:put_line(t.bufnr, lnum, substitute(indent . text, '\s\+$', '', ''))
endfunction

" 当前 buffer 用 setline()（能 u 撤销）；已经切走就退回 setbufline()
function! s:put_line(bufnr, lnum, text) abort
    if a:bufnr == bufnr('%')
        call setline(a:lnum, a:text)
    else
        call setbufline(a:bufnr, a:lnum, a:text)
    endif
endfunction

" 多段译文合成一行
function! s:join_text(parts) abort
    let out = ''
    for p in a:parts
        let p = trim(p)
        if empty(p)
            continue
        endif
        let out .= empty(out) ? p : s:joiner(out) . p
    endfor
    return out
endfunction

" 光标所在句子的字节区间 [start, end)
function! s:sentence_span_bytes(line, idx) abort
    let chars = split(a:line, '\zs')
    let n = len(chars)
    if n == 0
        return []
    endif
    let ci = len(split(strpart(a:line, 0, a:idx), '\zs'))
    if ci >= n
        let ci = n - 1
    endif
    let chosen = []
    for sp in s:spans(chars)
        if ci >= sp[0] && ci <= sp[1]
            let chosen = sp
            break
        endif
    endfor
    if empty(chosen)
        return []
    endif
    let sb = chosen[0] == 0 ? 0 : strlen(join(chars[0 : chosen[0] - 1], ''))
    let eb = strlen(join(chars[0 : chosen[1]], ''))
    return [sb, eb]
endfunction

" 光标下的词（发音用）
function! translate#current_word() abort
    let word = expand('<cword>')
    if empty(word)
        let word = translate#sentence_at(getline(line('.')), col('.') - 1)
    endif
    return word
endfunction

" ===============
" 语言配置
" ===============

function! translate#lang_source() abort
    return get(g:, 'translate_source_lang', 'auto')
endfunction

function! translate#lang_target() abort
    return get(g:, 'translate_target_lang', 'zh-CN')
endfunction

" 解析参数：--to= / --target= / --from= / --source= / --replace / --speak
"           / --provider= / --ai
" 返回 {'text', 'sl', 'tl', 'replace', 'speak', 'provider'}
function! translate#parse_args(args) abort
    let flags = {}
    let rest = a:args
    while rest =~# '^\s*--'
        let m = matchlist(rest, '^\s*--\([A-Za-z-]\+\)\%(=\(\S*\)\)\?')
        if empty(m)
            break
        endif
        let flags[m[1]] = empty(m[2]) ? '' : m[2]
        let rest = strpart(rest, strlen(m[0]))
    endwhile

    let out = {
                \ 'text': trim(rest),
                \ 'sl': '',
                \ 'tl': '',
                \ 'replace': has_key(flags, 'replace'),
                \ 'speak': has_key(flags, 'speak'),
                \ 'provider': '',
                \ }
    let sl = get(flags, 'from', get(flags, 'source', ''))
    let tl = get(flags, 'to', get(flags, 'target', ''))
    let out.sl = empty(sl) ? translate#lang_source() : sl
    let out.tl = empty(tl) ? translate#lang_target() : tl

    if has_key(flags, 'ai')
        let out.provider = translate#provider#default('ai')
    endif
    if has_key(flags, 'provider') && !empty(flags.provider)
        let out.provider = flags.provider
    endif
    return out
endfunction

" :Translate 的参数补全：--to= / --from= 补语言，--provider= 补 provider
function! translate#complete_args(arglead, cmdline, cursorpos) abort
    if a:arglead =~# '^--\(to\|target\)='
        let prefix = matchstr(a:arglead, '^--\a*=')
        let cur = strpart(a:arglead, strlen(prefix))
        return map(filter(translate#complete_lang(cur, '', 0),
                    \ 'stridx(v:val, cur) == 0'), 'prefix . v:val')
    endif
    if a:arglead =~# '^--\(from\|source\)='
        let prefix = matchstr(a:arglead, '^--\a*=')
        let cur = strpart(a:arglead, strlen(prefix))
        return map(filter(translate#complete_lang(cur, '', 0),
                    \ 'stridx(v:val, cur) == 0'), 'prefix . v:val')
    endif
    if a:arglead =~# '^--provider='
        let prefix = '--provider='
        let cur = strpart(a:arglead, strlen(prefix))
        return map(filter(translate#provider#complete(cur, '', 0),
                    \ 'stridx(v:val, cur) == 0'), 'prefix . v:val')
    endif
    if a:arglead =~# '^--'
        return filter(['--to=', '--from=', '--replace', '--speak',
                    \ '--provider=', '--ai'], 'stridx(v:val, a:arglead) == 0')
    endif
    return []
endfunction

function! translate#complete_lang(arglead, cmdline, cursorpos) abort
    " 常用的排前面，其余按字母序
    let langs = ['auto', 'zh-CN', 'zh-TW', 'zh', 'en', 'en-US', 'en-GB', 'ja',
                \ 'ko', 'fr', 'de', 'ru', 'es', 'pt', 'it',
                \ 'ar', 'bg', 'bn', 'ca', 'cs', 'da', 'el', 'et', 'fa', 'fi',
                \ 'he', 'hi', 'hr', 'hu', 'id', 'lt', 'lv', 'ms', 'nl', 'no',
                \ 'pl', 'ro', 'sk', 'sl', 'sr', 'sv', 'th', 'tr', 'uk', 'ur',
                \ 'vi']
    return filter(langs, 'stridx(v:val, a:arglead) == 0')
endfunction

" ===============
" 提交
" ===============

" a:1 provider（可空），a:2 选项 {sink: 'popup'|'replace', target: {...}}
function! translate#submit(text, ...) abort
    let explicit = a:0 ? a:1 : ''
    let opts = a:0 > 1 ? a:2 : {}
    let sink = get(opts, 'sink', 'popup')
    let sl = empty(get(opts, 'sl', '')) ? translate#lang_source() : opts.sl
    let tl = empty(get(opts, 'tl', '')) ? translate#lang_target() : opts.tl
    let text = translate#normalize(a:text)
    if empty(text)
        echohl WarningMsg
        echomsg 'translate: 没有可翻译的文本'
        echohl None
        return
    endif

    let chain = translate#provider#chain(text, explicit, tl)
    if empty(chain)
        echohl ErrorMsg
        echomsg 'translate: 没有可用的翻译源'
        echohl None
        return
    endif

    let key = join(chain, '+') . "\x00" . sl . '>' . tl . "\x00" . text
    if sink ==# 'popup' && has_key(s:cache, key)
        call translate#ui#open(s:title(chain[0], 1, sl, tl))
        call translate#ui#set(s:cache[key])
        let s:last = s:cache[key]
        return
    endif

    let ctx = {
                \ 'text': text,
                \ 'key': key,
                \ 'sl': sl,
                \ 'tl': tl,
                \ 'chain': chain,
                \ 'provider': chain[0],
                \ 'sentences': translate#split_sentences(text),
                \ 'stream': '',
                \ 'trans': [],
                \ 'src': [],
                \ 'trans_blocks': [],
                \ 'dict_lines': [],
                \ 'has_dict': 0,
                \ 'errors': [],
                \ 'sink': sink,
                \ 'target': get(opts, 'target', {}),
                \ 'finished': 0,
                \ }
    if sink ==# 'popup'
        let s:current = ctx
        call translate#ui#open(s:title(chain[0], 0, sl, tl))
        call translate#ui#set(['…'])
    endif
    call translate#next_provider(ctx)
endfunction

function! s:title(provider, cached, sl, tl) abort
    return 'translate / ' . a:provider . '  ' . a:sl . '→' . a:tl
                \ . (a:cached ? ' (cache)' : '')
endfunction

" 依次尝试 provider 链
function! translate#next_provider(ctx) abort
    if a:ctx.finished
        return
    endif
    let a:ctx.stream = ''
    if empty(a:ctx.chain)
        call translate#ctx_error(a:ctx, '所有源都没给出结果')
        return
    endif
    let a:ctx.provider = remove(a:ctx.chain, 0)
    try
        call translate#provider#request(a:ctx.provider, a:ctx.text, a:ctx)
    catch
        call translate#ctx_error(a:ctx, v:exception)
    endtry
endfunction

" ===============
" provider 回调
" ===============

" 流式输出（AI 翻译用）
function! translate#ctx_append(ctx, chunk) abort
    let a:ctx.stream .= a:chunk
    let a:ctx.trans = split(a:ctx.stream, "\n", 1)
    let a:ctx.src = []
    call translate#refresh(a:ctx)
endfunction

" 词典结果。空列表表示没查到，退到下一个源
function! translate#ctx_dict(ctx, lines) abort
    if a:ctx.finished
        return
    endif
    if empty(a:lines)
        if empty(a:ctx.chain)
            call translate#ctx_error(a:ctx, '词典没查到这个词')
        else
            call translate#next_provider(a:ctx)
        endif
        return
    endif
    let a:ctx.dict_lines = a:lines
    let a:ctx.has_dict = 1
    " 词典命中后，普通翻译附在下面
    if get(g:, 'translate_dict_with_translation', 1) && !empty(a:ctx.chain)
        call translate#refresh(a:ctx)
        call translate#next_provider(a:ctx)
        return
    endif
    call translate#finish(a:ctx)
endfunction

" 翻译结果。还有排队的源（查词时的 google / AI）就先存起来继续跑
function! translate#ctx_finish(ctx, trans, src) abort
    if a:ctx.finished
        return
    endif
    call add(a:ctx.trans_blocks, {
                \ 'provider': a:ctx.provider,
                \ 'trans': a:trans,
                \ 'src': a:src,
                \ })
    let a:ctx.trans = []
    let a:ctx.src = []
    let a:ctx.stream = ''
    if !empty(a:ctx.chain)
        call translate#refresh(a:ctx)
        call translate#next_provider(a:ctx)
        return
    endif
    call translate#finish(a:ctx)
endfunction

function! translate#ctx_error(ctx, msg) abort
    if a:ctx.finished
        return
    endif
    if !empty(a:msg)
        call add(a:ctx.errors, a:msg)
    endif
    " 还有别的源就静默换下一个（词典已经拿到也算，失败不影响展示）
    if !empty(a:ctx.chain)
        call translate#next_provider(a:ctx)
        return
    endif
    " 词典已经拿到了，翻译失败不影响展示
    if a:ctx.has_dict
        call translate#finish(a:ctx)
        return
    endif

    let a:ctx.finished = 1
    let msg = join(a:ctx.errors, ' / ')
    if a:ctx.sink !=# 'replace'
        let lines = map(split('错误: ' . msg, "\n"), '{"text": v:val}')
        let s:last = lines
        if !empty(s:current) && s:current is a:ctx
            call translate#ui#set(lines)
        endif
    endif
    echohl ErrorMsg
    echomsg 'translate: ' . msg
    echohl None
endfunction

" 重新渲染当前上下文（流式 / 词典先出）
function! translate#refresh(ctx) abort
    if !empty(s:current) && s:current is a:ctx
        call translate#ui#set(translate#render(a:ctx))
    endif
endfunction

function! translate#finish(ctx) abort
    if a:ctx.finished
        return
    endif
    let a:ctx.finished = 1
    if a:ctx.sink ==# 'replace'
        call translate#replace_apply(a:ctx)
        return
    endif
    let lines = translate#render(a:ctx)
    let s:cache[a:ctx.key] = lines
    let s:last = lines
    if !empty(s:current) && s:current is a:ctx
        call translate#ui#set(lines)
    endif
endfunction

" ===============
" 渲染
" ===============

" 词典行在前，普通译文在后。每行是 {"text": ..., "kind": ...}，
" kind 决定高亮，ui 层负责落地。
" 查词时可能同时有机翻（google）和 AI 两份译文，按 provider 分段展示。
function! translate#render(ctx) abort
    let rows = []
    if !empty(a:ctx.dict_lines)
        call extend(rows, a:ctx.dict_lines)
    endif
    let blocks = copy(get(a:ctx, 'trans_blocks', []))
    if !empty(a:ctx.trans)
        call add(blocks, {
                    \ 'provider': get(a:ctx, 'provider', ''),
                    \ 'trans': a:ctx.trans,
                    \ 'src': a:ctx.src,
                    \ })
    endif
    let labelled = len(blocks) > 1
    for block in blocks
        let pairs = translate#render_pairs(block.trans, block.src)
        if empty(pairs)
            continue
        endif
        if !empty(rows)
            call add(rows, {'text': ''})
        endif
        if labelled && !empty(get(block, 'provider', ''))
            call add(rows, {'text': block.provider, 'kind': 'note'})
        endif
        call extend(rows, pairs)
    endfor
    return empty(rows) ? [{'text': '…'}] : rows
endfunction

" 译文/原文 → 行（原文用标记 + 高亮区分）
function! translate#render_pairs(trans, src) abort
    let trans = filter(copy(a:trans), '!empty(trim(v:val))')
    let src = filter(copy(a:src), '!empty(trim(v:val))')
    if empty(trans)
        return []
    endif
    let show_src = get(g:, 'translate_show_source', 1)
    if len(trans) == 1 && (empty(src) || !show_src)
        return [{'text': trim(trans[0]), 'kind': 'trans'}]
    endif
    if len(src) != len(trans)
        " 对不上就不展示原文，避免错位
        return map(copy(trans), '{"text": trim(v:val), "kind": "trans"}')
    endif

    let rows = []
    for i in range(len(trans))
        if len(trans) > 1
            let idx = printf('%d.', i + 1) . ' '
            call add(rows, {
                        \ 'text': idx . trim(trans[i]),
                        \ 'kind': 'trans',
                        \ 'spans': [[1, strlen(idx) + 1, 'TranslateIndex']],
                        \ })
        else
            call add(rows, {'text': trim(trans[i]), 'kind': 'trans'})
        endif
        if show_src
            call add(rows, {
                        \ 'text': get(g:, 'translate_source_mark', '   │ ') . trim(src[i]),
                        \ 'kind': 'src',
                        \ })
        endif
        if i < len(trans) - 1
            call add(rows, {'text': ''})
        endif
    endfor
    return rows
endfunction

" ===============
" 文本工具
" ===============

function! translate#normalize(text) abort
    let lines = []
    for line in split(a:text, "\n")
        let line = substitute(line, "\r", '', 'g')
        let line = trim(line)
        if !empty(line)
            call add(lines, line)
        endif
    endfor
    return join(lines, "\n")
endfunction

" 取 a:idx（字节索引）所在的句子
function! translate#sentence_at(line, idx) abort
    if empty(a:line)
        return ''
    endif
    let chars = split(a:line, '\zs')
    let n = len(chars)
    if n == 0
        return ''
    endif
    let ci = len(split(strpart(a:line, 0, a:idx), '\zs'))
    if ci >= n
        let ci = n - 1
    endif

    let spans = s:spans(chars)
    for [start, end] in spans
        if ci >= start && ci <= end
            return trim(join(chars[start : end], ''))
        endif
    endfor
    " 光标落在句间的空白/标点上：取后面那句，没有就取最后一句
    for [start, end] in spans
        if start > ci
            return trim(join(chars[start : end], ''))
        endif
    endfor
    if empty(spans)
        return trim(a:line)
    endif
    let [start, end] = spans[-1]
    return trim(join(chars[start : end], ''))
endfunction

" 逐个字符看是不是句末标点
function! s:is_term(chars, i) abort
    let n = len(a:chars)
    let c = a:chars[a:i]
    if c =~# '^[。！？!?]$'
        return 1
    endif
    if c ==# ';'
        " 分号只在后面跟空白（或行尾）时算句末，别把代码里的 a;b 切断
        return a:i + 1 >= n || a:chars[a:i + 1] =~# '^\s$' ? 1 : 0
    endif
    if c ==# '.'
        let next = a:i + 1 < n ? a:chars[a:i + 1] : ''
        if next ==# '' || next =~# '^\s$'
            let word = tolower(matchstr(join(a:chars[0 : a:i - 1], ''), '\a*$'))
            return index(s:abbrev, word) < 0
        endif
    endif
    return 0
endfunction

" 返回句子的字符下标区间 [[start, end], ...]
function! s:spans(chars) abort
    let spans = []
    let start = 0
    for i in range(len(a:chars))
        if s:is_term(a:chars, i)
            call add(spans, [start, i])
            let start = i + 1
        endif
    endfor
    if start < len(a:chars)
        call add(spans, [start, len(a:chars) - 1])
    endif
    return spans
endfunction

let s:abbrev = ['mr', 'mrs', 'ms', 'dr', 'prof', 'st', 'vs', 'etc', 'eg', 'ie',
            \ 'fig', 'no', 'jr', 'sr', 'inc', 'ltd', 'co', 'al', 'approx', 'p', 'pp']

" 单行切句：中日韩标点直接断；ASCII 的 . 只在后接空白/行尾时断（躲开 3.14）
function! s:split_line(line) abort
    let chars = split(a:line, '\zs')
    let out = []
    for [start, end] in s:spans(chars)
        let part = trim(join(chars[start : end], ''))
        if !empty(part)
            call add(out, part)
        endif
    endfor
    return out
endfunction

" 按句中/句末标点切句，保留原顺序
function! translate#split_sentences(text) abort
    let out = []
    for line in split(a:text, "\n")
        if empty(trim(line))
            continue
        endif
        call extend(out, s:split_line(line))
    endfor
    return out
endfunction

" 按句子边界切块，避免撞 URL 长度上限
function! translate#chunks(text, size) abort
    let sents = translate#split_sentences(a:text)
    if empty(sents)
        return [trim(a:text)]
    endif
    let chunks = []
    let cur = ''
    for s in sents
        if !empty(cur) && strlen(cur) + strlen(s) + 1 > a:size
            call add(chunks, cur)
            let cur = s
        elseif empty(cur)
            let cur = s
        else
            let cur .= s:joiner(cur) . s
        endif
    endfor
    if !empty(cur)
        call add(chunks, cur)
    endif
    return chunks
endfunction

" 中日韩文本直接拼接，西文用空格
function! s:joiner(prev) abort
    let last = matchstr(a:prev, '.$')
    return last =~# '[^\x20-\x7e]' ? '' : ' '
endfunction

" 最近一次渲染结果（测试 / 别的插件取用）
function! translate#last() abort
    return s:last
endfunction

function! translate#clear_cache() abort
    let s:cache = {}
endfunction

" :TranslateCache [--clear]  看 / 清进程内翻译缓存
function! translate#cache_command(...) abort
    let arg = a:0 ? trim(a:1) : ''
    if arg ==# '--clear' || arg ==# 'clear'
        let n = len(s:cache)
        call translate#clear_cache()
        echo printf('translate: 已清理 %d 条翻译缓存', n)
        return
    endif
    if !empty(arg)
        echohl ErrorMsg
        echomsg 'translate: 未知参数 ' . arg . '（只认 --clear）'
        echohl None
        return
    endif
    echo printf('translate: 缓存 %d 条（:TranslateCache --clear 清理）', len(s:cache))
endfunction

function! translate#complete_cache(arglead, cmdline, cursorpos) abort
    return filter(['--clear'], 'stridx(v:val, a:arglead) == 0')
endfunction
