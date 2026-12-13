# codex-isolate

[English](./README.md) | 简体中文

在 macOS 上把 `ChatGPT.app`、终端 Codex 订阅模式、终端 Codex API 模式拆进三个独立目录，互不串号。

## 为什么会串号

新版 macOS `ChatGPT.app` 的底层 Bundle ID 就是 `com.openai.codex`，安装包里自带了一套 Codex 运行时。登录桌面端后，凭证、会话数据库、后台 `app-server` 守护进程，还有 `node_repl`、`computer-use` 这些桌面端私有插件，全部写进 `~/.codex`。

你在终端用 `npm install -g @openai/codex` 装完独立 CLI，默认也读写同一个 `~/.codex`：

- 在终端跑 `codex logout` 或 `codex login --with-api-key`，会直接覆盖 `~/.codex/auth.json`，把 `ChatGPT.app` 顶下线。
- 在终端跑 `codex`，会读到桌面端写进 `config.toml` 的私有 MCP 服务，启动就报缺环境变量警告。
- 只要 `auth.json` 里存着 ChatGPT 订阅凭证，单靠 `OPENAI_API_KEY=sk-... codex` 根本切不到 API 计费；旧教程常写的 `preferred_auth_method = "apikey"` 在 `codex-cli 0.175.0` 里也已经作废被忽略。

### 为什么在 `~/.zshrc` 里写 `export CODEX_HOME` 会翻车

很多人想到在 `~/.zshrc` 里加一行 `export CODEX_HOME="$HOME/.codex-cli"` 把终端拆出去。刚配完看似正常，只要 `ChatGPT.app` 一更新或重启，两边又混在一起了。

直接拆开 `/Applications/ChatGPT.app/Contents/Resources/app.asar` 看源码就能找到原因：

```js
// ChatGPT.app 启动时会拉起交互式 Shell 读取用户环境变量：
({ interactive: !0, ... }).then(e => ({ status: "loaded", userEnv: e }))
"loaded" === n.status && Object.assign(process.env, n.userEnv)
```

`ChatGPT.app` 启动时会故意跑一次交互式 Shell（`interactive: true`），把 `~/.zshrc` 里所有 `export` 出来的变量合并进它自己的 `process.env`。一旦你在 `~/.zshrc` 里全局导出了 `CODEX_HOME`，桌面端重启时就会顺着这个变量搬进你的新目录，把它的订阅 `auth.json` 和桌面插件重新写进去。

## 解决做法

思路很直接：**不让 `CODEX_HOME` 出现在全局 `env` 里**，同时把终端的订阅和 API 也彻底拆成两个目录，避免聊天记录和后台进程混用。

1. **清空全局 `CODEX_HOME`**：在 `~/.zshrc` 里执行 `unset CODEX_HOME`。`ChatGPT.app` 启动抓取 `env` 时拿不到这个变量，永远留在默认的 `~/.codex`。
2. **用 Shell 函数按次注入**：把 `codex` 和 `codex-api` 写成 zsh/bash 函数，只在敲下命令那一刻给独立安装的 `codex` 进程传入局部 `CODEX_HOME`。Shell 函数不会被导出到 `env`，桌面端探测不到。
3. **三目录物理分家**：桌面端、终端订阅、终端 API 各自有独立的 `auth.json`、`config.toml`、`state_5.sqlite` 会话库和 `app-server-daemon` 守护进程。
4. **锁死本地文件存凭证**：两边 `config.toml` 都固定写入 `cli_auth_credentials_store = "file"`，防止退回 macOS 系统钥匙串（Keychain）共用同一条记录。
5. **先清同名 `alias` 再声明函数**：加载函数前先执行 `unalias codex codex-api`，避开 zsh 在已有同名别名时 `source ~/.zshrc` 报 `parse error near '()'` 的坑。

```text
~
├── .codex/             # 1. ChatGPT.app 桌面端独占（原封不动）
└── .codex-cli/
    ├── sub/            # 2. `codex`     终端 ChatGPT 订阅模式
    ├── api/            # 3. `codex-api` 终端 OpenAI 官方 API / 第三方中转站
    └── raft/           # 4. 后台 Agent 服务（如 Raft Computer，按需自动启用）
```

## 快速开始（直接跑脚本）

前提：终端已安装独立版 Codex CLI（`npm install -g @openai/codex`）。

```bash
git clone https://github.com/enaZ2023/codex-isolate.git
cd codex-isolate

# 1. 创建 ~/.codex-cli/{sub,api} 并写入 ~/.zshrc 隔离函数
./scripts/codex-isolate.sh init

# 2. 重新加载当前终端配置
source ~/.zshrc

# 3. 登录终端订阅号（凭证只写进 ~/.codex-cli/sub/auth.json）
codex login

# 4. 配置终端 API Key（隐藏输入，只写进 ~/.codex-cli/api/auth.json）
./scripts/codex-isolate.sh set-api
```

### 接入第三方中转站 API

`codex-cli 0.175.0+` 已移除 `wire_api = "chat"`，中转接口需支持 `responses` 协议。传入 `--base-url` 和 `--model` 即可自动生成配置：

```bash
./scripts/codex-isolate.sh set-api \
  --base-url "https://your-proxy.example.com/v1" \
  --model "gpt-5-codex"
```

### 隔离后台常驻 Agent 服务（如 Raft Computer）

像 `raft-computer` 这类后台守护进程是直接拉起 `codex` 二进制文件的，不走人工终端的 Shell 函数。全局清空 `CODEX_HOME` 后，后台定时唤醒的 Agent 会默认回退到 `~/.codex`，把自动跑出来的临时会话全刷进 `ChatGPT.app` 左侧的 `Recents` 列表里。

如果本机装了 `raft-computer`，跑 `./scripts/codex-isolate.sh init` 时会自动在 `~/.zshrc` 末尾加上一段只对 Raft 启动探针生效的判断：

```zsh
if [[ ${ZSH_EXECUTION_STRING:-} == *"/raft-computer' __print-env --nonce "* ]]; then
  export CODEX_HOME="$HOME/.codex-cli/raft"
  export CODEX_BIN="/opt/homebrew/bin/codex"
fi
```

`ChatGPT.app` 启动不会命中这个条件，依然拿不到 `CODEX_HOME`；而 `raft-computer` 会单独读写 `~/.codex-cli/raft`。终端执行完 `codex login` 后，把订阅凭证同步给 Raft 并重启后台服务即可：

```bash
./scripts/codex-isolate.sh sync-raft-auth
raft-computer restart
```

## 用其他 AI Agent 自动执行（Skill 模式）

如果你电脑上之前已经配乱过环境（比如 `ChatGPT.app` 正占着别的目录，或者要把旧的 `auth.json` 无损搬过去），建议让 **非 Codex 的 AI 工具**（Claude Code、Antigravity、Cursor）来做——避免 Codex 在迁移自己家目录时把当前会话掐断。

安装 Skill：

```bash
npx skills add enaZ2023/codex-isolate
```

然后直接对 AI 说：

> 用 `codex-isolate` 帮我把终端 Codex CLI 和 ChatGPT 桌面端隔离开，`codex` 走订阅，`codex-api` 走 API Key。

## 日常用法

| 用途 | 命令 | 数据目录 |
| :--- | :--- | :--- |
| **桌面端使用** | 直接打开 `ChatGPT.app` | `~/.codex` |
| **终端交互（走订阅）** | `codex` | `~/.codex-cli/sub` |
| **终端交互（走 API）** | `codex-api` | `~/.codex-cli/api` |
| **恢复上次终端订阅会话** | `codex resume` | `~/.codex-cli/sub` |
| **恢复上次终端 API 会话** | `codex-api resume` | `~/.codex-cli/api` |
| **单次非交互执行** | `codex exec "..."` / `codex-api exec "..."` | 各自目录 |
| **一键查看三方隔离状态** | `./scripts/codex-isolate.sh status` | 只读检查 |

随时确认两边当前身份：

```bash
codex login status
# 输出：Logged in using ChatGPT

codex-api login status
# 输出：API key configured - sk-proj-***...
```

## 卸载回滚

```bash
./scripts/codex-isolate.sh uninstall
source ~/.zshrc
```

只会移除 `~/.zshrc` 里的 `# >>> codex-isolate >>>` 函数块，`~/.codex` 与 `~/.codex-cli` 下的历史文件和凭证都会保留在磁盘上。

## License

[MIT](./LICENSE)
