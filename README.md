# vim-translate

在 Vim / Neovim 里翻译光标句子、选区或整段文本，结果放 popup（Neovim 用浮动窗口）。

两个后端：

| provider | 说明 |
| --- | --- |
| `google` | 免费 gtx 接口，不需要 key，结果天然按句对齐 |
| `deepseek` | 需要 `$DEEPSEEK_API_KEY`，SSE 流式，逐句翻译 |

## 用法

```vim
:Translate                       " 自动：词→词典+机翻(+AI)，句→机翻
:Translate!                      " 换个免费源
:Translate --to=en 我明天到        " 指定目标语言（也就是反向翻）
:Translate --from=zh-CN --to=ja
:Translate --provider=google hello
:'<,'>Translate --replace         " 选中几行，翻译并原地替换（可 u 撤销）
:Translate --speak hello          " 只读发音
:Translate --ai 你好              " 强制走 AI（要 key、要钱）
:TranslateProvider               " 看/改 dict、translate、ai 各用什么源
:TranslateCache                  " 看缓存条数；--clear 或 ! 清空
```

`<Tab>` 补全：`--to=` / `--from=` 补语言，`--provider=` 补源名，
`:TranslateProvider` 分位置补完（类别 → 该类下的源）。

所有行为都是 `:Translate` 的参数：`--to=` / `--from=` / `--replace` /
`--speak` / `--provider=` / `--ai`，带 `!` 轮换免费源。

自动判断：单个英文词/短词组（`give up` 这种也算）查有道词典 —— 音标 +
按词性分组的中文释义，下面再附 Google 机器翻译；如果配了 AI 的 key，还会
再附一份 AI 译文（两份都带源名分段，`g:translate_dict_with_ai` 可关）。
句子走 Google 翻译。

默认不设快捷键，用 `<Plug>` 自己 map：

```vim
nmap <Leader>tt <Plug>(translate-sentence)
xmap <Leader>tt <Plug>(translate-selection)
nmap <Leader>tr <Plug>(translate-replace)
xmap <Leader>tr <Plug>(translate-replace)
nmap <Leader>ts <Plug>(translate-speak)
```

## 配置

见 `:help translate-config`，或直接看仓库外的 `core/conf.d/translate.vim`：

```vim
let g:translate_provider = 'google'
let g:translate_target_lang = 'zh-CN'
let g:translate_show_source = 1
```

DeepSeek 的 key 不要写进被 git 跟踪的配置。查找顺序：

1. `g:translate_deepseek_key`（不推荐）
2. `$DEEPSEEK_API_KEY`
3. 密钥文件，默认 `~/.config/vim-translate/deepseek.key`

直接让插件写（输入不回显，目录不存在会自动建，权限 600）：

```vim
:TranslateProvider ai key          " 交互输入并保存（推荐，不回显）
:TranslateProvider ai key --clear  " 删除
:TranslateProvider ai sk-xxxx      " 直接把 key 当参数（会进命令行历史，插件会警告）
```

或者手动放文件：

```sh
mkdir -p ~/.config/vim-translate
printf '%s\n' 'sk-xxxx' > ~/.config/vim-translate/deepseek.key
chmod 600 ~/.config/vim-translate/deepseek.key
```

## 高亮

原文行会带 `   │ ` 前缀并上色，词头、音标、词性分开着色（Vim 用 text
properties，Neovim 用 extmark）。全是 `default link`，直接覆盖：

```vim
highlight TranslateSource guifg=#6c7086 ctermfg=242 gui=italic
```

可用组：`TranslateWord` `TranslatePhone` `TranslatePos` `TranslateDef`
`TranslateTrans` `TranslateSource` `TranslateIndex` `TranslateNote`。
前缀标记可用 `g:translate_source_mark` 改（设空则只靠颜色区分）。

## 代理 / 镜像

所有请求都经过 `translate#curl#prefix()`，所以代理设一处就全局生效：

```vim
let g:translate_proxy = 'socks5h://127.0.0.1:1080'   " 不设则用 https_proxy / all_proxy
```

Google 可以换域名或换成别的接口形态：

```vim
let g:translate_google_url = 'https://translate.googleapis.com/translate_a/single'
" 也认整段返回的形态：https://clients5.google.com/translate_a/t
```

有道 / DeepSeek 的地址也能指向自建反代（`g:translate_youdao_url`、
`g:translate_deepseek_url`）。

## 安装

```vim
Plug 'bigshans/vim-translate'
```

依赖 `curl`；Vim 需要 `+job`/`+popupwin`（8.1+），Neovim 用 `jobstart` + 浮窗。

## 依赖

- Vim 8.1+（`job_start`、`popupwin`）或 Neovim 0.8+
- `curl`

## 实现要点

- `autoload/translate/proc.vim` 抹平 `job_start` 和 `jobstart()`，上层只关心
  「一行输出 / 一行错误 / 结束」三种事件。
- 收尾等 `close_cb`（Vim）而不是 `exit_cb`，因为退出码回调可能早于最后一批输出。
- 超长文本按句子边界切块并发请求，返回后按原顺序合并。
- 结果按 provider + 目标语言 + 原文 做进程内缓存（`:TranslateCache --clear` 清）。
- 弹窗只吃 `<Esc>`，其余按键原样放行；光标移动 / 进入插入模式 / 敲命令行 /
  切窗口时自动关（`CursorMoved,InsertEnter,CmdlineEnter,WinLeave,BufLeave`）。
