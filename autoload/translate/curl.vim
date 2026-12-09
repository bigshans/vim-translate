scriptencoding utf-8

" curl 的公共参数：超时 + 代理
" 代理优先用 g:translate_proxy；没设就交给 curl 自己读 https_proxy / all_proxy
" 支持 http:// socks4:// socks5:// socks5h:// 这些 scheme
function! translate#curl#prefix(...) abort
    let timeout = a:0 && type(a:1) == v:t_number && a:1 > 0
                \ ? a:1 : get(g:, 'translate_timeout', 15)
    let cmd = ['curl', '-sS', '--max-time', string(timeout)]
    let proxy = trim(get(g:, 'translate_proxy', ''))
    if !empty(proxy)
        call extend(cmd, ['--proxy', proxy])
    endif
    return cmd
endfunction

" 当前有没有配置代理（给播放器之类的用）
function! translate#curl#proxy() abort
    return trim(get(g:, 'translate_proxy', ''))
endfunction
