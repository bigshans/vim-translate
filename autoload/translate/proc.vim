scriptencoding utf-8

" 统一的异步子进程接口，抹平 Vim 的 job_start 和 Neovim 的 jobstart
"
" translate#proc#start(cmd, {
"     'line': Funcref(行内容)   " 每读到一整行调用一次
"     'err':  Funcref(行内容)   " stderr 的一行（可选）
"     'done': Funcref(退出码)   " 输出全部读完后调用，退出码未知时为 -1
"   })
"
" 返回进程句柄；不关心时忽略即可。

function! translate#proc#start(cmd, opts) abort
    if has('nvim')
        return s:nvim_start(a:cmd, a:opts)
    endif
    return s:vim_start(a:cmd, a:opts)
endfunction

function! s:emit(opts, key, arg) abort
    if !has_key(a:opts, a:key)
        return
    endif
    let F = a:opts[a:key]
    try
        call F(a:arg)
    catch
        " 回调里的异常不该把事件循环搞崩，但也不要静默吞掉
        echohl ErrorMsg
        echomsg 'translate: 回调出错: ' . v:exception
        echohl None
    endtry
endfunction

" ===============
" Vim：job_start 默认按行回调，天然适合 SSE
" ===============

function! s:vim_start(cmd, opts) abort
    let ctx = {'opts': a:opts, 'status': -1, 'done': 0}
    return job_start(a:cmd, {
                \ 'mode': 'nl',
                \ 'out_cb': function('s:vim_out', [ctx]),
                \ 'err_cb': function('s:vim_err', [ctx]),
                \ 'exit_cb': function('s:vim_exit', [ctx]),
                \ 'close_cb': function('s:vim_close', [ctx]),
                \ })
endfunction

function! s:vim_out(ctx, channel, line) abort
    call s:emit(a:ctx.opts, 'line', a:line)
endfunction

function! s:vim_err(ctx, channel, line) abort
    call s:emit(a:ctx.opts, 'err', a:line)
endfunction

function! s:vim_exit(ctx, job, status) abort
    let a:ctx.status = a:status
endfunction

" close_cb 时输出已全部读完，这里收尾最稳（exit_cb 可能先于输出回调）
function! s:vim_close(ctx, channel) abort
    if a:ctx.done
        return
    endif
    let a:ctx.done = 1
    call s:emit(a:ctx.opts, 'done', a:ctx.status)
endfunction

" ===============
" Neovim：jobstart 给的是行数组，末项可能是半行，需要自己攒
" ===============

function! s:nvim_start(cmd, opts) abort
    let ctx = {'opts': a:opts, 'status': -1, 'done': 0, 'rest': ''}
    return jobstart(a:cmd, {
                \ 'on_stdout': function('s:nvim_out', [ctx]),
                \ 'on_stderr': function('s:nvim_err', [ctx]),
                \ 'on_exit': function('s:nvim_exit', [ctx]),
                \ })
endfunction

function! s:nvim_out(ctx, id, data, event) abort
    call s:nvim_data(a:ctx, a:data, 'line')
endfunction

function! s:nvim_err(ctx, id, data, event) abort
    call s:nvim_data(a:ctx, a:data, 'err')
endfunction

function! s:nvim_data(ctx, data, key) abort
    if empty(a:data)
        return
    endif
    let lines = a:data
    let lines[0] = a:ctx.rest . lines[0]
    if lines[-1] ==# ''
        let a:ctx.rest = ''
        call remove(lines, -1)
    else
        let a:ctx.rest = remove(lines, -1)
    endif
    for line in lines
        call s:emit(a:ctx.opts, a:key, line)
    endfor
endfunction

function! s:nvim_exit(ctx, id, status, event) abort
    if !empty(a:ctx.rest)
        call s:emit(a:ctx.opts, 'line', a:ctx.rest)
        let a:ctx.rest = ''
    endif
    if a:ctx.done
        return
    endif
    let a:ctx.done = 1
    call s:emit(a:ctx.opts, 'done', a:status)
endfunction
