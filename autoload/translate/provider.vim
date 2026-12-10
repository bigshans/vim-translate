scriptencoding utf-8

" provider 注册表。kind:
"   dict      —— 词典查询（音标 + 释义），有免费源
"   translate —— 普通机器翻译，免费
"   ai        —— AI 翻译，要 key、要钱，默认不进自动流程
let s:meta = {
            \ 'youdao':   {'kind': 'dict',      'free': 1, 'func': 'translate#dict#youdao'},
            \ 'google':   {'kind': 'translate', 'free': 1, 'func': 'translate#provider#google'},
            \ 'deepseek': {'kind': 'ai',        'free': 0, 'func': 'translate#provider#deepseek'},
            \ }
let s:order = ['youdao', 'google', 'deepseek']

" ===============
" 注册表查询
" ===============

function! translate#provider#list() abort
    return copy(s:order)
endfunction

function! translate#provider#kind(name) abort
    return get(get(s:meta, a:name, {}), 'kind', '')
endfunction

function! translate#provider#is_free(name) abort
    return get(get(s:meta, a:name, {}), 'free', 0)
endfunction

function! translate#provider#request(name, text, ctx) abort
    if !has_key(s:meta, a:name)
        throw 'translate: 未知 provider ' . a:name
    endif
    call call(s:meta[a:name].func, [a:text, a:ctx])
endfunction

" 各类 provider 的默认值
function! translate#provider#default(kind) abort
    if a:kind ==# 'dict'
        return get(g:, 'translate_dict_provider', 'youdao')
    elseif a:kind ==# 'ai'
        return get(g:, 'translate_ai_provider', 'deepseek')
    endif
    " 兼容旧配置里的 g:translate_provider
    let name = get(g:, 'translate_translate_provider', '')
    if empty(name)
        let name = get(g:, 'translate_provider', 'google')
    endif
    return translate#provider#kind(name) ==# 'translate' ? name : 'google'
endfunction

" ===============
" 决定这串文本该用哪些源
" ===============

" 单个英文词/短词组（含 give up 这种）视为查词
function! translate#provider#looks_like_word(text) abort
    if !get(g:, 'translate_auto_dict', 1)
        return 0
    endif
    let t = trim(a:text)
    if empty(t) || strlen(t) > get(g:, 'translate_word_maxlen', 30)
        return 0
    endif
    if t !~# "^[A-Za-z][A-Za-z' \t.-]*$"
        return 0
    endif
    return len(split(t, '\s\+')) <= get(g:, 'translate_word_maxwords', 3)
endfunction

" 返回要依次尝试的 provider 列表。
" a:2 目标语言（决定要不要查词典）
function! translate#provider#chain(text, explicit, ...) abort
    let tl = a:0 ? a:1 : translate#lang_target()
    if !empty(a:explicit)
        if !has_key(s:meta, a:explicit)
            throw 'translate: 未知 provider ' . a:explicit
        endif
        let chain = [a:explicit]
        " 显式指定词典时，后面照样附一行普通翻译
        if translate#provider#kind(a:explicit) ==# 'dict'
            call add(chain, translate#provider#default('translate'))
        endif
        return uniq(chain)
    endif

    let free_trans = translate#provider#default('translate')
    let chain = []
    " 有道给的是中文释义，只有翻成中文时才有意义
    let is_word = s:target_is_chinese(tl) && translate#provider#looks_like_word(a:text)
    if is_word
        call add(chain, translate#provider#default('dict'))
    endif
    call add(chain, free_trans)

    " 查词时顺手附上 AI 译文；配了 key（或者说「允许」）才走
    if is_word && get(g:, 'translate_dict_with_ai', 1)
        let ai = translate#provider#default('ai')
        if !empty(ai) && translate#provider#available(ai)
            call add(chain, ai)
        endif
    endif

    " AI 要花钱，只有明确打开才进轮换
    if get(g:, 'translate_ai_in_rotation', 0)
        let ai = translate#provider#default('ai')
        if !empty(ai) && translate#provider#available(ai)
            call add(chain, ai)
        endif
    endif
    return uniq(chain)
endfunction

" 目标是中文才用词典
function! s:target_is_chinese(tl) abort
    return a:tl =~? '^zh'
endfunction

" <Plug> / :Translate! 用：在免费源之间轮换
function! translate#provider#rotate() abort
    let free = filter(copy(s:order), 'translate#provider#is_free(v:val)')
    if empty(free)
        return ''
    endif
    let last = get(g:, 'translate_rotate_last', free[0])
    let i = index(free, last)
    let nxt = free[(i + 1) % len(free)]
    let g:translate_rotate_last = nxt
    return nxt
endfunction

" :TranslateProvider [kind] [name]
function! translate#provider#config(...) abort
    if a:0 == 0
        echo 'dict: ' . translate#provider#default('dict')
                    \ . '   translate: ' . translate#provider#default('translate')
                    \ . '   ai: ' . translate#provider#default('ai')
                    \ . ' (' . (translate#provider#available(translate#provider#default('ai'))
                    \           ? 'key 已配置'
                    \           : '无 key，用 :TranslateProvider ai key 写入') . ')'
        echo '全部: ' . join(s:order, ', ')
                    \ . '   免费: ' . join(filter(copy(s:order), 'translate#provider#is_free(v:val)'), ', ')
        return
    endif

    let kind = a:1
    " :TranslateProvider key [--clear]  写入 / 清除密钥文件
    if kind ==# 'key'
        return translate#provider#key_command(a:0 > 1 ? a:2 : '')
    endif
    if index(['dict', 'translate', 'ai'], kind) < 0
        echoerr 'translate: kind 只能是 dict / translate / ai'
        return
    endif
    if a:0 == 1
        echo kind . ': ' . translate#provider#default(kind)
        return
    endif

    let name = a:2

    " ai 类还兼管密钥：
    "   :TranslateProvider ai key          交互输入（推荐）
    "   :TranslateProvider ai key --clear  删除
    "   :TranslateProvider ai sk-xxx       直接给 key（会提示历史泄露风险）
    if kind ==# 'ai'
        if name ==# 'key'
            return translate#provider#key_command(a:0 > 2 ? a:3 : '')
        endif
        if name ==# '--clear' || name ==# 'clear'
            return translate#provider#key_command('--clear')
        endif
        if translate#provider#kind(name) !=# 'ai'
            if name =~# '^sk-\|^\S\{20,}$'
                return translate#provider#key_command(name)
            endif
            echohl ErrorMsg
            echomsg 'translate: ' . name . ' 不是 ai 类 provider'
                        \ . '（保存 key 用 :TranslateProvider ai key）'
            echohl None
            return
        endif
    elseif translate#provider#kind(name) !=# kind
        echohl ErrorMsg
        echomsg 'translate: ' . name . ' 不是 ' . kind . ' 类 provider'
        echohl None
        return
    endif
    if kind ==# 'dict'
        let g:translate_dict_provider = name
    elseif kind ==# 'ai'
        let g:translate_ai_provider = name
    else
        let g:translate_translate_provider = name
    endif
    echo kind . ': ' . name
endfunction

function! translate#provider#complete(arglead, cmdline, cursorpos) abort
    return filter(copy(s:order), 'stridx(v:val, a:arglead) == 0')
endfunction

" 某一类 provider 的名字
function! translate#provider#names(kind) abort
    return filter(copy(s:order), 'translate#provider#kind(v:val) ==# a:kind')
endfunction

function! translate#provider#complete_kind(arglead, cmdline, cursorpos) abort
    return filter(['dict', 'translate', 'ai'], 'stridx(v:val, a:arglead) == 0')
endfunction

" :TranslateProvider [类] [名] 的分位置补全
function! translate#provider#complete_config(arglead, cmdline, cursorpos) abort
    let lead = strpart(a:cmdline, 0, a:cursorpos)
    " 去掉开头的冒号、行范围（'<,'> / % / 1,3 之类）
    let lead = substitute(lead, '^\s*:\?', '', '')
    let lead = substitute(lead, '^\%(<,\?>\|[%.$]\|\d\+\%(,\d\+\)\?\)\s\+', '', '')
    let tokens = split(lead, '\s\+')
    " 已完成参数个数（含命令名本身）
    let done = lead =~# '\s$' ? len(tokens) : len(tokens) - 1

    if done <= 1
        return translate#provider#complete_kind(a:arglead, a:cmdline, a:cursorpos)
    endif
    if done == 2
        let kind = get(tokens, 1, '')
        return filter(translate#provider#names(kind),
                    \ 'stridx(v:val, a:arglead) == 0')
    endif
    return []
endfunction

" ===============
" Google（免费 gtx 接口，无 key）
" ===============

" Google 接口地址可以换成镜像/自建（g:translate_google_url）
" 认两种形态：
"   .../translate_a/single  (client=gtx&dt=t)  → 按句分段，能对齐原文
"   .../translate_a/t       (client=dict-chrome-ex) → 整段返回
function! translate#provider#google(text, ctx) abort
    let url = get(g:, 'translate_google_url',
                \ 'https://translate.googleapis.com/translate_a/single')
    let client_mode = url =~# '/translate_a/t\%($\|[?&]\)'

    let chunks = translate#chunks(a:text, get(g:, 'translate_max_chars', 1200))
    let a:ctx.pending = len(chunks)
    let a:ctx.raw = []
    let a:ctx.segs = []
    let a:ctx.errors = []
    for i in range(len(chunks))
        call add(a:ctx.raw, [])
        call add(a:ctx.segs, [])
    endfor

    for i in range(len(chunks))
        let cmd = translate#curl#prefix()
        call extend(cmd, [
                    \ '-H', 'User-Agent: Mozilla/5.0',
                    \ '--data-urlencode', 'sl=' . get(a:ctx, 'sl', translate#lang_source()),
                    \ '--data-urlencode', 'tl=' . get(a:ctx, 'tl', translate#lang_target()),
                    \ '--data-urlencode', 'q=' . chunks[i],
                    \ ])
        if client_mode
            call add(cmd, '--data-urlencode')
            call add(cmd, 'client=dict-chrome-ex')
            call add(cmd, '--get')
        else
            call extend(cmd, [
                        \ '--data-urlencode', 'client=gtx',
                        \ '--data-urlencode', 'dt=t',
                        \ '--get',
                        \ ])
        endif
        call add(cmd, url)

        call translate#proc#start(cmd, {
                    \ 'line': function('s:google_line', [a:ctx, i]),
                    \ 'err': function('s:google_err', [a:ctx]),
                    \ 'done': function('s:google_done', [a:ctx, i]),
                    \ })
    endfor
endfunction

function! s:google_line(ctx, idx, line) abort
    call add(a:ctx.raw[a:idx], a:line)
endfunction

function! s:google_err(ctx, line) abort
    if !empty(trim(a:line)) && has_key(a:ctx, 'errors')
        call add(a:ctx.errors, a:line)
    endif
endfunction

function! s:google_done(ctx, idx, status) abort
    if a:ctx.finished
        return
    endif

    let pair = s:parse_google(join(a:ctx.raw[a:idx], ''))
    if empty(pair)
        let detail = empty(a:ctx.errors) ? '' : ': ' . join(a:ctx.errors, ' ')
        let msg = a:status > 0
                    \ ? 'curl 退出码 ' . a:status . detail
                    \ : '无法解析 Google 返回' . detail
        call translate#ctx_error(a:ctx, msg)
        return
    endif
    let a:ctx.segs[a:idx] = pair

    let a:ctx.pending -= 1
    if a:ctx.pending > 0
        return
    endif

    let trans = []
    let src = []
    for segs in a:ctx.segs
        for p in segs
            call add(trans, p[0])
            call add(src, p[1])
        endfor
    endfor
    call translate#ctx_finish(a:ctx, trans, src)
endfunction

" 返回 [[译文, 原文], ...]；两种接口形态都认
function! s:parse_google(json) abort
    let out = []
    if empty(trim(a:json))
        return out
    endif
    try
        let data = json_decode(a:json)
    catch
        return out
    endtry
    if type(data) != v:t_list || empty(data)
        return out
    endif

    " /translate_a/single: [[["译","原",...], ...], null, "en", ...]
    if type(data[0]) == v:t_list && !empty(data[0]) && type(data[0][0]) == v:t_list
        for seg in data[0]
            if type(seg) != v:t_list || empty(seg) || type(seg[0]) != v:t_string
                continue
            endif
            let src = (len(seg) > 1 && type(seg[1]) == v:t_string) ? seg[1] : ''
            call add(out, [seg[0], src])
        endfor
        return out
    endif

    " /translate_a/t: [["译","en"]] 或 ["译"]
    if type(data[0]) == v:t_list
        for pair in data
            if type(pair) == v:t_list && !empty(pair) && type(pair[0]) == v:t_string
                call add(out, [pair[0], ''])
            endif
        endfor
        return out
    endif
    if type(data[0]) == v:t_string
        call add(out, [data[0], ''])
    endif
    return out
endfunction

" ===============
" DeepSeek（AI，要 key、要钱；SSE 流式）
" ===============

function! s:api_key() abort
    let key = get(g:, 'translate_deepseek_key', '')
    if !empty(key)
        return trim(key)
    endif
    if !empty($DEEPSEEK_API_KEY)
        return trim($DEEPSEEK_API_KEY)
    endif
    for file in s:key_files()
        if !filereadable(file)
            continue
        endif
        for line in readfile(file)
            let line = trim(line)
            if empty(line) || line[0] ==# '#'
                continue
            endif
            " 支持直接放 key，也支持 DEEPSEEK_API_KEY=... / export ...
            let eq = stridx(line, '=')
            let val = eq < 0 ? line : trim(strpart(line, eq + 1))
            let val = substitute(val, '^[''"]\(.*\)[''"]$', '\1', '')
            if !empty(val)
                return val
            endif
        endfor
    endfor
    return ''
endfunction

function! s:key_files() abort
    let files = []
    if !empty(get(g:, 'translate_key_file', ''))
        call add(files, expand(g:translate_key_file))
    endif
    let xdg = empty($XDG_CONFIG_HOME) ? expand('~/.config') : $XDG_CONFIG_HOME
    call add(files, xdg . '/vim-translate/deepseek.key')
    call add(files, xdg . '/vim-translate/env')
    call add(files, expand('~/.deepseek_api_key'))
    return files
endfunction

" 给人看的提示：密钥文件该放哪
function! translate#provider#key_file_hint() abort
    if !empty(get(g:, 'translate_key_file', ''))
        return expand(g:translate_key_file)
    endif
    let xdg = empty($XDG_CONFIG_HOME) ? expand('~/.config') : $XDG_CONFIG_HOME
    return xdg . '/vim-translate/deepseek.key'
endfunction

" :TranslateProvider ai key
" 交互输入（不回显），自动建目录、写文件、chmod 600
" 加 --clear 就删掉密钥文件
function! translate#provider#key_command(...) abort
    let arg = a:0 ? trim(a:1) : ''
    let path = translate#provider#key_file_hint()
    let dir = fnamemodify(path, ':h')

    if arg ==# '--clear' || arg ==# 'clear'
        if filereadable(path)
            call delete(path)
            echo 'translate: 已删除 ' . path
        else
            echo 'translate: 没有密钥文件可删（' . path . '）'
        endif
        return
    endif

    let key = ''
    if !empty(arg) && arg !=# '--clear'
        " 直接把 key 当参数传进来的情况
        let key = arg
        echohl WarningMsg
        echomsg 'translate: key 写在命令行里会进 :history / .viminfo，'
                    \ . '下次建议用 :TranslateProvider ai key（交互输入，不回显）'
        echohl None
        " 尽量把这行历史抹掉
        silent! call histdel(':', 'TranslateProvider')
    else
        try
            let key = trim(inputsecret('DeepSeek API key（输入不回显）: '))
        catch /^Vim:Interrupt$/
            echo 'translate: 已取消'
            return
        endtry
    endif
    if empty(key)
        echo 'translate: 没输入内容，保留原配置'
        return
    endif
    if key !~# '^sk-'
        echo 'translate: 提示：DeepSeek 的 key 一般以 sk- 开头，已按原样保存'
    endif

    if !translate#provider#save_key(key)
        return
    endif
    echo 'translate: 已保存到 ' . path . '（权限 600）'
    if translate#provider#available('deepseek')
        echo 'translate: key 生效，现在可以用 :Translate --ai'
    else
        echohl WarningMsg
        echomsg 'translate: 写进去了但没读到，检查 g:translate_key_file 或文件内容'
        echohl None
    endif
endfunction

" 写密钥文件：目录不存在就建（0700），写完 chmod 600
function! translate#provider#save_key(key) abort
    let key = trim(a:key)
    if empty(key)
        return 0
    endif
    let path = translate#provider#key_file_hint()
    let dir = fnamemodify(path, ':h')
    if !isdirectory(dir)
        try
            call mkdir(dir, 'p', 0700)
        catch
            echohl ErrorMsg
            echomsg 'translate: 建不了目录 ' . dir . '：' . v:exception
            echohl None
            return 0
        endtry
    endif
    if writefile([key], path) != 0
        echohl ErrorMsg
        echomsg 'translate: 写入失败 ' . path
        echohl None
        return 0
    endif
    call setfperm(path, 'rw-------')
    return 1
endfunction

function! translate#provider#available(name) abort
    if a:name ==# 'deepseek'
        return !empty(s:api_key())
    endif
    return has_key(s:meta, a:name)
endfunction

function! s:system_prompt(tl) abort
    return '你是翻译引擎。把用户提供的文本逐句翻译成 '
                \ . a:tl . "。\n"
                \ . "要求：\n"
                \ . "- 输入有几行/几句，就输出几行，每行一句\n"
                \ . "- 不合并、不省略、不重排、不补写\n"
                \ . "- 只输出译文，不要解释、不要引号、不要原文\n"
endfunction

function! translate#provider#deepseek(text, ctx) abort
    let key = s:api_key()
    if empty(key)
        call translate#ctx_error(a:ctx, '缺少 DeepSeek API key：写到 '
                    \ . translate#provider#key_file_hint() . '（chmod 600），'
                    \ . '或设 $DEEPSEEK_API_KEY')
        return
    endif

    " 有分句就按句送，方便译文和原文逐行对齐
    let payload = len(a:ctx.sentences) > 1 ? join(a:ctx.sentences, "\n") : a:ctx.text

    let body = json_encode({
                \ 'model': get(g:, 'translate_deepseek_model', 'deepseek-chat'),
                \ 'stream': v:true,
                \ 'temperature': 0,
                \ 'messages': [
                \   {'role': 'system', 'content': s:system_prompt(get(a:ctx, 'tl', translate#lang_target()))},
                \   {'role': 'user', 'content': payload},
                \ ],
                \ })

    let cmd = translate#curl#prefix(get(g:, 'translate_timeout', 15) + 45)
    call extend(cmd, [
                \ '-N',
                \ get(g:, 'translate_deepseek_url', 'https://api.deepseek.com/chat/completions'),
                \ '-H', 'Content-Type: application/json',
                \ '-H', 'Authorization: Bearer ' . key,
                \ '-d', body,
                \ ])

    let a:ctx.errors = []
    call translate#proc#start(cmd, {
                \ 'line': function('s:deepseek_line', [a:ctx]),
                \ 'err': function('s:google_err', [a:ctx]),
                \ 'done': function('s:deepseek_done', [a:ctx]),
                \ })
endfunction

function! s:deepseek_line(ctx, line) abort
    let line = trim(a:line)
    if empty(line) || line =~# '^event:'
        return
    endif

    if line =~# '^data:'
        let payload = trim(strpart(line, 5))
        if payload ==# '[DONE]'
            return
        endif
        try
            let data = json_decode(payload)
        catch
            return
        endtry
        if type(data) != v:t_dict
            return
        endif
        let choice = get(data, 'choices', [])
        let delta = type(choice) == v:t_list && !empty(choice) ? get(choice[0], 'delta', {}) : {}
        let piece = type(delta) == v:t_dict ? get(delta, 'content', '') : ''
        if type(piece) == v:t_string && !empty(piece)
            call translate#ctx_append(a:ctx, piece)
        endif
        return
    endif

    " 非流式错误响应（401 / 402 等）
    if line =~# '^{'
        try
            let data = json_decode(line)
        catch
            return
        endtry
        if type(data) == v:t_dict && has_key(data, 'error')
            let err = data.error
            let msg = type(err) == v:t_dict ? get(err, 'message', string(err)) : string(err)
            call translate#ctx_error(a:ctx, 'DeepSeek: ' . msg)
        endif
    endif
endfunction

function! s:deepseek_done(ctx, status) abort
    if a:ctx.finished
        return
    endif
    if a:status > 0
        call translate#ctx_error(a:ctx, 'curl 退出码 ' . a:status
                    \ . (empty(a:ctx.errors) ? '' : ': ' . join(a:ctx.errors, ' ')))
        return
    endif

    let text = a:ctx.stream
    if empty(trim(text))
        let detail = empty(a:ctx.errors) ? '' : ': ' . join(a:ctx.errors, ' ')
        call translate#ctx_error(a:ctx, 'DeepSeek 返回空内容' . detail)
        return
    endif

    let trans = []
    for line in split(text, "\n")
        let line = trim(line)
        if !empty(line)
            call add(trans, line)
        endif
    endfor
    let src = len(a:ctx.sentences) == len(trans) ? a:ctx.sentences : []
    call translate#ctx_finish(a:ctx, trans, src)
endfunction
