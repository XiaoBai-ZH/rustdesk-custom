# RustDesk 自建客户端打包手册

用途：把本文件交给 AI，在本机只准备源码与 GitHub 配置，使用 GitHub Actions 编译 Windows、macOS、Android、Linux 客户端，内置用户指定的服务器。不需要保留上次的本地源码、临时文件或安装包。

本手册不包含用户账号、真实服务器地址、公钥或构建记录。代码中的官方公钥属于上游源码，不是用户公钥；服务器示例统一使用保留域名 `example.com`。

## 0. 执行边界与顺序

1. 确认服务器参数、目标仓库及可见性、版本策略、签名需求和 GitHub 写操作授权。
2. 检查工具，查询 Release，固定所选 tag、主仓库 commit 和 submodule commit。
3. 在新临时目录拉取源码，先阅读原始调用链，再导出完整已跟踪文件并内联 hbb_common。
4. 按第 4 节修改源码与工作流；上游变化时重新分析，不直接套旧行号或强行匹配旧字符串。
5. 准备新仓库或现有仓库的独立克隆，核对完整索引、未改文件及补丁差异。
6. 经授权提交、推送、配置 Secrets、触发工作流；核对本次 run 的 commit 和状态。
7. 按风险选择验证范围，交付对应架构安装包及验收步骤。

不要本地编译完整客户端，不改服务器部署，不放宽仓库默认 Token 权限，不改全局 Git 配置，不改写历史，不自动删除 Release、Artifacts 或用户旧配置。没有明确提交、推送和触发授权时，完成本地准备后停止。

本手册命令分阶段执行，不是可以整篇一次粘贴执行的脚本。所有 bash 代码块使用同一个 Bash 会话；在 macOS/Linux 或具备等价工具的环境执行。路径变量必须是本次创建的目录，不复用旧 `/tmp/rd`。

## 1. 哪些仓库需要处理

| 仓库 | 作用 | 本任务是否修改 |
|---|---|---|
| https://github.com/rustdesk/rustdesk | 官方 Rust + Flutter 客户端及 Actions | 拉取选定版本，在用户的独立产物仓库中修改副本；不向官方仓库写入 |
| https://github.com/rustdesk/hbb_common | 主仓库固定的公共库 submodule | 使用主仓库 gitlink 指定的 commit，内联到 `libs/hbb_common` 后修改两个源码文件；不另建公共库仓库 |
| https://github.com/lejianwen/rustdesk-server | hbbs/hbbr 与集成镜像部署参考 | 只核对服务端参数、端口和反代；已有服务正常时不需要重新部署或修改 |
| https://github.com/lejianwen/rustdesk-api | 登录、设备管理等 API 及集成部署参考 | 只核对对外 API 地址与兼容性；不因打客户端包自动升级后端 |

集成镜像 `lejianwen/rustdesk-server-s6:latest` 的常规 ID 端口为 21116，中继为 21117，API 为 21114。以用户实际部署为准；latest 是可变标签，不代表已验证未来所有客户端与后端组合。

普通独立仓库加内联 hbb_common，可以避免维护第二仓库和 gitlink 补丁。本流程不依赖 fork；不要把此前某次 fork 的 403 推断为永久账号限制。

## 2. 输入、隐私与本机环境

### 2.1 用户确认的内容

| 项目 | 要求 |
|---|---|
| ID/信令服务器 | 主机:端口，如 `rd.example.com:21116`；不是 HTTP URL |
| 服务端公钥 | 实际 hbbs 使用的 `id_ed25519.pub`；不需要私钥 `id_ed25519` |
| 对外 API 地址 | 完整 HTTP(S) URL，如 `https://rd.example.com`；反代场景填对外地址，不擅自加 21114 |
| 中继服务器 | 确认 hbbs 下发的是客户端可达地址；同主机 21117 只是常见部署，不是通用保证 |
| WebSocket | 是否需要；需要时反代必须支持 `/ws/id` 和 `/ws/relay` 升级连接，TLS 与端口也要正确 |
| 目标仓库与可见性 | 用户自己的专用产物仓库；公开或私有由隐私和额度决定 |
| 版本策略 | 默认最新正式 Release；接受预发布或开发分支时必须明确说明 |
| 签名与更新 | 是否要求 Windows 可信签名、macOS Developer ID/公证、Android 稳定签名覆盖升级 |

用户可在服务器执行以下命令取公钥，先替换实际运行 hbbs 的容器名。该路径适用于本集成镜像的常见部署，其他布局先查实际挂载目录：

```bash
docker exec '实际容器名' cat /data/id_ed25519.pub
```

公钥常见为 44 字符标准 Base64，解码后 32 字节。格式正确不证明与服务器私钥匹配，应与实际服务器文件核对。非空错误公钥不会因格式错误自动回落到官方公钥。

已有仓库且用户确认参数未变时，可以保留已有 Secrets，不必每次重设。但 gh secret list 只能验证名称和更新时间，不能证明原值正确；重建仓库、改参数或怀疑配置错误时重新取得并设置。

### 2.2 工具与权限

必需：Git、已登录的 GitHub CLI、Python 3、Bash。校验工作流还需 PyYAML；缺少时按下一节在临时虚拟环境安装，不改系统 Python。Git 需要支持 `--pathspec-from-file` 和 `--pathspec-file-nul`。

不需要本机 Rust、Flutter、Android SDK 或 Visual Studio；由选定版本的 Actions 安装。只有下载验证时才需要解包工具；macOS 签名检查需要 Mac 上的 codesign、hdiutil、plutil。

```bash
set -euo pipefail
git --version
gh --version
python3 --version
gh auth status
```

GitHub OAuth/classic token 的常见需求是 repo 和 workflow；明确报 workflow scope 不足时可执行：

```bash
gh auth refresh -h github.com -s repo,workflow
```

细粒度 Token、组织策略及 SSO 按实际权限检查，不能用上述 scope 列表代替。不要打印、落盘或手动拼接 gh auth token。

公开仓库的源码、日志、Release、Artifacts、部分缓存可能暴露信息；内置地址和公钥可以从安装包提取。Secrets 不支持通过管理 API 读回，但获授权的工作流可以使用它们，日志掩码不是绝对防泄漏措施。不得将私钥或凭据内置进客户端。

私有仓库也能构建，但需检查当前 Actions 分钟数、存储、预算和组织政策。公开仓库标准托管 runner 通常免计算费用，不代表存储、时长、并发或所有 runner 无限制。不固化价格，也不把删除产物当作撤回已泄漏信息的方式。

### 2.3 初始化本次变量

AI 将示例值替换为用户确认的值。MANUAL 指向用户保留的本手册，不得写成上次临时路径。不要开启 set -x，不在文档或提交里记录真实服务器值。

```bash
REPO='rustdesk-selfhost'
MANUAL='/absolute/path/to/retained-manual.md'
GH_OWNER=$(gh api user --jq .login)
GH_ID=$(gh api user --jq .id)
R="$GH_OWNER/$REPO"
GIT_EMAIL="$GH_ID+$GH_OWNER@users.noreply.github.com"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/rustdesk-build.XXXXXX")
UP="$ROOT/upstream"
TREE="$ROOT/tree"
WT="$ROOT/work"
export ROOT UP TREE WT MANUAL R
if ! python3 -c 'import yaml'; then
  python3 -m venv "$ROOT/verify-venv"
  "$ROOT/verify-venv/bin/python" -m pip install PyYAML
  source "$ROOT/verify-venv/bin/activate"
fi
```

提交时使用 noreply 身份和内联 credential helper，不改全局配置。组织仓库 owner 可以不同于登录账号；这种情况单独设置 R，提交身份仍使用确认的登录账号。

只有需要新设/更新 Secrets 时才读取参数并校验，不把公钥写进命令参数或历史记录：

```bash
read -r -p 'ID server (host:port): ' RENDEZVOUS_SERVER
read -r -p 'API URL: ' API_SERVER
read -r -s -p 'Server public key: ' RS_PUB_KEY
export RENDEZVOUS_SERVER API_SERVER RS_PUB_KEY
python3 - <<'PY'
import base64, os
from urllib.parse import urlsplit
key = os.environ['RS_PUB_KEY']
assert key == key.strip() and len(key) == 44, '公钥必须为无首尾空白的 44 字符 Base64'
raw = base64.b64decode(key, validate=True)
assert len(raw) == 32 and base64.b64encode(raw).decode() == key, '公钥必须编码 32 字节'
id_server = os.environ['RENDEZVOUS_SERVER']
p = urlsplit('//'+id_server)
assert p.hostname and p.port and not p.username and not p.password, 'ID 地址必须含有效端口'
assert not p.path and not p.query and not p.fragment, 'ID 地址不是 URL'
api = os.environ['API_SERVER']
p = urlsplit(api)
assert p.scheme in ('http', 'https') and p.hostname, 'API 需要完整 HTTP(S) URL'
assert not p.username and not p.password, 'API 地址不得包含凭据'
assert p.path in ('', '/') and not p.query and not p.fragment, '本基线使用 API 根地址'
if p.port is not None:
    assert 0 < p.port < 65536
assert all(not any(c.isspace() or c in '\"\'' for c in v)
           for v in (id_server, api)), '地址含不适合直接嵌入此基线 YAML 的字符'
print('输入格式通过；仍需核对实际服务器公钥、端点与反代')
PY
```

非根路径 API、特殊部署或不同 WebSocket 域名不直接套本基线，先核对上游解析与服务器路由。

## 3. 固定版本并导出源码

### 3.1 查询而不是猜测“最新”

```bash
gh release list --repo rustdesk/rustdesk --limit 10 \
  --json tagName,isLatest,isPrerelease,publishedAt
UPSTREAM_TAG=$(gh release view --repo rustdesk/rustdesk --json tagName --jq .tagName)
gh release view "$UPSTREAM_TAG" --repo rustdesk/rustdesk \
  --json tagName,isPrerelease,publishedAt,targetCommitish
```

gh release view 不带 tag 取 GitHub 标记的最新正式 Release，不等于开发分支 HEAD，也不保证按版本号排序。选择预发布时显式设置 UPSTREAM_TAG 并标注。2026-11-10 核对时，1.5.3 是预发布，最新正式 Release 为 1.5.1；下述补丁参考 1.5.3，不能称为正式稳定版，也不能保证逐字适用于 1.5.1 或未来版本。

```bash
git clone --depth 1 --branch "$UPSTREAM_TAG" \
  https://github.com/rustdesk/rustdesk.git "$UP"
git -C "$UP" submodule update --init --recursive --depth 1
UPSTREAM_SHA=$(git -C "$UP" rev-parse HEAD)
git -C "$UP" ls-tree HEAD libs/hbb_common
git -C "$UP/libs/hbb_common" rev-parse HEAD
git -C "$UP" status --short
```

核对 gitlink commit 与实际 hbb_common HEAD 一致，不改用公共库最新分支。记录本次 tag、两个 commit，作为交付依据。

升级任务还要对比当前已安装版本：最新正式版低于已用预发布时，不自动降级，先确认版本策略。

参考基线：主仓库 `95cca3f661f635b3cc85c04935fe8d96d8f432ef`，hbb_common `fae47e024dd83cef6aaecde0aa7d11731df11649`。这些是上游公开标识；其他版本的路径、action、签名脚本和矩阵需重新核对。

### 3.2 先阅读的完整链路

在 UP 内完整阅读第 4 节函数及整个相关 workflow job，确认：

- ID：Config::get_rendezvous_servers/get_rendezvous_server → mediator → socket 连接。
- Key：get_key → get_rs_pk → 握手验签；空配置和非法公钥不同。
- API：调用处传入的选项 → get_api_server → get_api_server_，含 Windows 文件名覆盖及外层 URL 处理。
- WebSocket：allow-websocket → socket_client::connect → check_ws → 协议、路径与端口选择。
- 构建：caller → reusable workflow → 实际 cargo/Flutter 编译进程或容器 → 打包 → 发布。
- macOS：Xcode build → build.py 拷入 service → 重签 → DMG；查看签名脚本与 entitlements。

锚点仅辅助定位，不能证明上下文不变。打过补丁的文件不要再要求原始字符串出现，应按后置行为检查。上游已实现等价功能时不重复注入。

### 3.3 导出完整已跟踪文件，不带 Git 元数据

下列脚本支持本基线的一个 hbb_common submodule；结构变化会中止，先调整方案。它从完整索引取文件表，保留符号链接和执行权限，不依赖 .gitignore，清单放在仓库外。

```bash
python3 - <<'PY'
import json, os, pathlib, shutil, subprocess
up, tree, root = (pathlib.Path(os.environ[k]) for k in ('UP', 'TREE', 'ROOT'))
def entries(repo):
    data = subprocess.check_output(['git', '-C', str(repo), 'ls-files', '--stage', '-z'])
    result = {}
    for record in data.split(b'\0'):
        if not record:
            continue
        meta, path = record.split(b'\t', 1)
        mode, oid, stage = meta.split()
        assert stage == b'0', '源码存在未解决冲突'
        result[os.fsdecode(path)] = (mode.decode(), oid.decode())
    return result
main = entries(up)
links = {p: oid for p, (mode, oid) in main.items() if mode == '160000'}
assert set(links) == {'libs/hbb_common'}, 'submodule 结构改变，先重新分析'
sub = up / 'libs/hbb_common'
assert subprocess.check_output(['git', '-C', str(sub), 'rev-parse', 'HEAD']).decode().strip() == links['libs/hbb_common']
assert not subprocess.check_output(['git', '-C', str(up), 'status', '--porcelain']), '上游工作树必须干净'
assert not subprocess.check_output(['git', '-C', str(sub), 'status', '--porcelain']), '公共库工作树必须干净'
source = {}
for name, (mode, oid) in main.items():
    if name in ('.gitmodules', '.github/workflows/flutter-ci.yml',
                '.github/workflows/update-webpki-roots.yml') or mode == '160000':
        continue
    source[name] = (up / name, mode)
for name, (mode, oid) in entries(sub).items():
    assert mode != '160000' and '.git' not in pathlib.PurePosixPath(name).parts, '公共库结构改变'
    source['libs/hbb_common/' + name] = (sub / name, mode)
assert not tree.exists(), 'TREE 必须是本次全新的导出目录'
tree.mkdir()
for name, (src, mode) in source.items():
    assert mode in ('100644', '100755', '120000')
    assert '.git' not in pathlib.PurePosixPath(name).parts
    dst = tree / name
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst, follow_symlinks=False)
(root / 'source-files.json').write_text(json.dumps(sorted(source), ensure_ascii=True))
print('已导出文件数:', len(source))
PY
```

有意省略 .gitmodules、.github/workflows/flutter-ci.yml、.github/workflows/update-webpki-roots.yml；hbb_common 的 .git gitfile 不在跟踪清单中，不会复制。flutter-ci 是无安装包输出的自动全平台构建；update-webpki-roots 会每周更新 lockfile、强推维护分支并尝试创建 PR，不能未经单独授权带入产物仓库。省略维护流程不代表不再需要更新 TLS 根证书，应在每次升级/安全维护时审查依赖。

新版本出现其他 submodule、自动构建/写操作或必要 CI 时逐个重新分类，不随意删除，也不只删 nightly 的 schedule 就认为再无自动写入。

## 4. 修改清单：先核对上游，再应用

以下 Rust/YAML 块是替换或插入片段，不是完整文件。不要把原/新一起粘贴，不新增重复 YAML 键。在 TREE 中修改，总计六个现有文件：三个源码文件、三个工作流文件；复用上游 macOS 签名脚本及 entitlements。

### 4.1 libs/hbb_common/src/config.rs：编译期 ID 默认值与公钥

将 lazy_static! 中空的 PROD 初始化替换为：

```rust
    pub static ref PROD_RENDEZVOUS_SERVER: RwLock<String> = RwLock::new(
        match option_env!("RENDEZVOUS_SERVER") {
            Some(server) if !server.is_empty() => server,
            _ => "",
        }
        .to_owned()
    );
```

将 RS_PUB_KEY 常量改为下列定义，保留当前上游官方公钥作为空编译变量时的默认值。下面官方常量对应参考 commit，不是用户需要提供的公钥：

```rust
pub const PUBLIC_RS_PUB_KEY: &str = "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=";
pub const RS_PUB_KEY: &str = match option_env!("RS_PUB_KEY") {
    Some(key) if !key.is_empty() => key,
    _ => PUBLIC_RS_PUB_KEY,
};
```

不修改 RENDEZVOUS_SERVERS 官方列表。非空内置 ID 默认值优先于该列表，但域名不可达不会让配置解析自动切换官方服务器；显式 public-server 路径仍可能使用官方常量。包里存在官方域名不是单独的失败判据。

### 4.2 src/common.rs：编译期 API 默认值

在 get_api_server_() 中保留 Windows 文件名 API 覆盖和显式 api 参数优先级。在 if !api.is_empty() 返回之后、let s0 = get_custom_rendezvous_server(custom); 之前插入：

```rust
    if let Some(baked) = option_env!("API_SERVER") {
        if !baked.is_empty() {
            return baked.to_owned();
        }
    }
```

不改外层 get_api_server() 的禁用注册、斜杠和 HTTPS 21114 处理。没有本补丁时，自有 ID 的默认 API 可能按端口减 2 推导成 HTTP 21114，而非用户 HTTPS 反代地址。

### 4.3 libs/hbb_common/src/websocket.rs：空 API 选项时使用编译期协议

在 check_ws() 域名协议分支中，紧接已有 let api_server = Config::get_option("api-server"); 插入：

```rust
        let api_server = if api_server.is_empty() {
            option_env!("API_SERVER").unwrap_or("").to_owned()
        } else {
            api_server
        };
```

保留其后 starts_with("https") 选择 wss/ws 的逻辑。本补丁覆盖域名端点、启用 WebSocket、API 选项为空且内置 API 是 HTTPS 的情况；不覆盖 IP 端点或所有 Windows 文件名 API 覆盖情况，不是全程序统一 API 解析器。

check_ws() 在 WebSocket 关闭时直接返回原地址。本补丁不自动开启开关，也不自动配置反代；开启后分别验证 /ws/id 和 /ws/relay，不只测试 TCP 或登录。

### 4.4 .github/workflows/flutter-build.yml：三个编译环境变量

向现有顶层 env 增加三项，保留其余配置：

```yaml
  RS_PUB_KEY: "${{ secrets.RS_PUB_KEY }}"
  RENDEZVOUS_SERVER: "${{ secrets.RENDEZVOUS_SERVER }}"
  API_SERVER: "${{ secrets.API_SERVER }}"
```

检查所有实际编译边界。参考版本四个 rustdesk-org/run-on-arch-action 位于 build-rustdesk-linux、build-rustdesk-linux-drm、build-rustdesk-linux-sciter、build-flatpak。在每个 action 的 with 中增加：

```yaml
          env: |
            RS_PUB_KEY: ${{ secrets.RS_PUB_KEY }}
            RENDEZVOUS_SERVER: ${{ secrets.RENDEZVOUS_SERVER }}
            API_SERVER: ${{ secrets.API_SERVER }}
```

这是 action 的 YAML 输入，不是 step 级 env。固定 action d3fcfbb632b84cf7f6bc772bfaaa2c2f4f8789a8 的定义支持容器变量传播；runner 环境不自动跨容器。上游 action 或构建方式变化时重新核对输入及 cargo 所在进程。

本基线三个值都是第 2 节校验过的简单地址和 Base64，可作为上面的 YAML 标量。扩展为特殊字符输入时，先正确编码并校验 action 内层 YAML，不直接拼接未经校验的值。

### 4.5 同一工作流：macOS ad-hoc 包保持完整 seal

在现有 create unsigned dmg 步骤 run: | 开头插入，保留其后完整打包命令：

```bash
bash ./.github/scripts/sign-macos-app.sh \
  ./flutter/build/macos/Build/Products/Release/RustDesk.app \
  - \
  ./flutter/macos/Runner/Release.entitlements
```

参考版本 build.py 在 Xcode 签名后拷入 Contents/MacOS/service，会使原 bundle seal 失效。上游脚本按嵌套代码顺序重签，带 runtime 与 Release entitlements，并严格校验。缺少此脚本的旧版先分析签名链，不把不存在的路径写进工作流。

保留后续正式签名/公证分支和条件；有正式身份时此步骤也可能先执行，再正式重签。- 是 ad-hoc，不是 Developer ID 或公证；修好 seal 不保证 Gatekeeper 放行或所有 Mac 可双击运行。

### 4.6 .github/workflows/flutter-nightly.yml：手动触发与 caller 权限

参考版本可替换为以下完整内容：

```yaml
name: Flutter Nightly Build

on:
  workflow_dispatch:

jobs:
  run-flutter-nightly-build:
    uses: ./.github/workflows/flutter-build.yml
    permissions:
      contents: write
    secrets: inherit
    with:
      upload-artifact: true
      upload-tag: "nightly"
```

删去 schedule，避免每天无意构建并覆盖 nightly Release。nightly 是产物渠道名，不说明一定取开发分支。

### 4.7 .github/workflows/flutter-tag.yml：保留触发器，增加 caller 权限

在调用 flutter-build.yml 的 run-flutter-tag-build job 中，与 uses、secrets 同级增加：

```yaml
    permissions:
      contents: write
```

保留 secrets: inherit、with、触发器和官方更新元数据条件，不开启只为官方仓库设计的签名更新发布。

callee Token 权限不能超过 caller 授予范围。仓库默认保持 read，由这两个 caller 局部授予 contents write。缺少该授权是参考构建零 job 启动失败的已复现原因之一，不是所有 startup_failure 的唯一原因。

优先用 nightly 手动触发，不额外推 tag。Actions 的 push.tags 是 glob 过滤规则，不是任意正则；tag 发布先核对当前规则与目标 tag。

### 4.8 签名设置不要盲填

- 不使用自有 Windows 签名服务时不设置 SIGN_BASE_URL；参考工作流用 -2 哨兵跳过相应步骤，不控制 Android/Mac 签名。非空值不等于必定连接 localhost。
- Windows 可信签名、macOS Developer ID/公证是独立任务，不是填任意三个 Secret 就完成。参考 Mac 分支还使用 MACOS_NOTARIZE_JSON，先阅读其格式、用途和条件。
- Android 不设正式签名时，本基线是 release APK 使用 debug 签名，不是 debug 构建。不同 runner/未来构建可能用不同调试证书；稳定覆盖升级需安全保存同一 keystore、alias、密码并配置正式签名。
- 不调用旧 playground.yml 代替本流程，不因 runner 过期擅自换整个工具链。

## 5. 组装目标仓库并验证

### 5.1 新仓库与已有仓库分开

先执行 gh repo view "$R" --json nameWithOwner,isFork,visibility,defaultBranchRef。失败可能是不存在、权限不足或网络错误，不能一律当不存在。核清目标后选一条路线。

**首次建仓：**

```bash
mkdir "$WT"
git -C "$WT" init -b master
BUILD_BRANCH=master
```

**远端已预建、但尚无任何提交/引用：**先确认认证成功且 refs 确实为空，不把网络失败当空仓库；走首次索引路线但跳过远端创建：

```bash
REFS=$(git -c credential.helper='!gh auth git-credential' ls-remote "https://github.com/$R.git")
test -z "$REFS"
BUILD_BRANCH=$(gh api "repos/$R" --jq .default_branch)
mkdir "$WT"
git -C "$WT" init -b "$BUILD_BRANCH"
```

**更新已有提交的专用产物仓库：**

```bash
git -c credential.helper='!gh auth git-credential' clone "https://github.com/$R.git" "$WT"
BUILD_BRANCH=$(gh repo view "$R" --json defaultBranchRef --jq .defaultBranchRef.name)
test "$(git -C "$WT" branch --show-current)" = "$BUILD_BRANCH"
git -C "$WT" status --short
```

只操作新克隆，不清空原工作区。先审查已有仓库相对上次上游的定制；除本手册六文件补丁外的品牌、功能、配置、工作流不能被新版源码静默覆盖。未知定制先确定保留方式。

### 5.2 保留手册，生成删除候选

```bash
python3 - <<'PY'
import json, os, pathlib, shutil, subprocess
root, tree, wt = (pathlib.Path(os.environ[k]) for k in ('ROOT', 'TREE', 'WT'))
manual = pathlib.Path(os.environ['MANUAL'])
assert manual.is_file(), '找不到用户保留的手册'
name = 'docs/SELF-BUILD-CN.md'
expected = set(json.loads((root / 'source-files.json').read_text()))
assert name not in expected, '上游存在同名手册，先处理冲突'
expected.add(name)
dst = tree / name
dst.parent.mkdir(parents=True, exist_ok=True)
shutil.copy2(manual, dst)
assert not subprocess.check_output(['git', '-C', str(wt), 'status', '--porcelain']), '目标克隆不干净'
staged = subprocess.check_output(['git', '-C', str(wt), 'ls-files', '--stage', '-z'])
assert not any(r.split(b' ', 1)[0] == b'160000' for r in staged.split(b'\0') if r), '现有仓库仍有 submodule，需另行迁移'
old = {os.fsdecode(p) for p in subprocess.check_output(
    ['git', '-C', str(wt), 'ls-files', '--cached', '-z']).split(b'\0') if p}
removed = sorted(old - expected)
(root / 'expected-files.json').write_text(json.dumps(sorted(expected), ensure_ascii=True))
(root / 'removed-paths.json').write_text(json.dumps(removed, ensure_ascii=True, indent=2))
(root / 'approved-removals.json').write_text('[]')
print('待审查删除候选:', json.dumps(removed, ensure_ascii=True))
PY
```

审查 removed-paths.json：区分上游删除的文件、本方案省略的流程、用户新增文件。只将确认可移除的路径写进仓库外 approved-removals.json。未确定定制不删除；需保留时加入 TREE 与 expected-files.json 清单。首次候选为空，无需改批准清单。

### 5.3 应用已审查的新树，暂存完整文件表

仅修改本次新克隆，先保留其 HEAD 快照；没有历史的新仓库跳过快照。布局变化会中止，另行迁移，不用递归删除强行解决。

```bash
python3 - <<'PY'
import json, os, pathlib, shutil, subprocess
root, tree, wt = (pathlib.Path(os.environ[k]) for k in ('ROOT', 'TREE', 'WT'))
assert not subprocess.check_output(['git', '-C', str(wt), 'status', '--porcelain']), '目标克隆必须干净'
expected = set(json.loads((root / 'expected-files.json').read_text()))
old = {os.fsdecode(p) for p in subprocess.check_output(
    ['git', '-C', str(wt), 'ls-files', '--cached', '-z']).split(b'\0') if p}
approved = set(json.loads((root / 'approved-removals.json').read_text()))
assert approved == old - expected, '删除计划未完成审查，停止覆盖'
for name in sorted(approved | expected):
    path = pathlib.PurePosixPath(name)
    assert not path.is_absolute() and '..' not in path.parts and '.git' not in path.parts
    dst = wt / name
    for parent in dst.parents:
        if parent == wt:
            break
        assert not parent.is_symlink(), '父目录为符号链接，先处理布局变化'
    assert not dst.exists() or dst.is_file() or dst.is_symlink(), '文件/目录布局改变: ' + name
    if name in expected:
        src = tree / name
        assert src.is_file() or src.is_symlink(), '新树缺少文件: ' + name
head = subprocess.run(['git', '-C', str(wt), 'rev-parse', '--verify', 'HEAD'], capture_output=True)
if head.returncode == 0:
    with (root / 'previous-head.tar').open('wb') as f:
        subprocess.run(['git', '-C', str(wt), 'archive', 'HEAD'], stdout=f, check=True)
for name in sorted(approved | expected):
    dst = wt / name
    if dst.is_symlink() or dst.is_file():
        dst.unlink()
    if name in expected:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(tree / name, dst, follow_symlinks=False)
subprocess.run(['git', '-C', str(wt), 'add', '-u'], check=True)
paths = root / 'expected-paths.nul'
paths.write_bytes(b''.join(os.fsencode(p) + b'\0' for p in sorted(expected)))
subprocess.run(['git', '--literal-pathspecs', '-C', str(wt), 'add', '--force',
                '--pathspec-from-file=' + str(paths), '--pathspec-file-nul'], check=True)
actual = {os.fsdecode(p) for p in subprocess.check_output(
    ['git', '-C', str(wt), 'ls-files', '--cached', '-z']).split(b'\0') if p}
assert actual == expected, ('完整索引不匹配', sorted(expected-actual), sorted(actual-expected))
assert not subprocess.check_output(['git', '-C', str(wt), 'ls-files', '--others', '--exclude-standard', '-z']), '有意外未跟踪文件'
print('完整索引核对通过，文件数:', len(actual))
PY
```

用 git ls-files --cached -z 检查完整索引，不用 git diff --cached --name-only 当全量表；后者在更新模式只列变化，还包含删除路径。强制暂存只作用于上游已跟踪文件和明确保留手册，避免漏掉被 .gitignore 忽略的图标。

数量依所选版本变化，不写死历史数量。JSON/NUL 清单、快照、校验输出都在 ROOT，不在提交树里。

### 5.4 两个不同角度检查后提交

**A：源码与树完整性。** 比较 UP 原始文件表、TREE 补丁树、WT 完整索引；未改文件的内容、链接目标、执行权限应一致。只允许第 4 节六文件差异、内联库、有意省略文件和手册；额外定制逐项说明。检查 staged diff、模式、未跟踪文件，防止漏文件或加入凭据。

```bash
git -C "$WT" diff --cached --check
git -C "$WT" diff --cached --stat
git -C "$WT" diff --cached -- .github/workflows \
  libs/hbb_common/src/config.rs libs/hbb_common/src/websocket.rs src/common.rs
git -C "$WT" ls-files --stage libs/hbb_common
git -C "$WT" status --short
```

**B：YAML 与执行边界。** 解析拒绝重复键，避免 YAML 1.1 把 on 当布尔值。解析成功不证明 Actions 表达式、权限、容器和构建一定正确：

```bash
python3 - <<'PY'
import os, pathlib, yaml
class UniqueLoader(yaml.SafeLoader):
    pass
UniqueLoader.yaml_implicit_resolvers = {
    key: [(tag, rx) for tag, rx in rules if tag != 'tag:yaml.org,2002:bool']
    for key, rules in yaml.SafeLoader.yaml_implicit_resolvers.items()
}
def mapping(loader, node):
    result = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node)
        assert key not in result, '重复 YAML 键: ' + str(key)
        result[key] = loader.construct_object(value_node)
    return result
UniqueLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, mapping)
base = pathlib.Path(os.environ['WT']) / '.github/workflows'
for path in sorted(base.glob('*.yml')) + sorted(base.glob('*.yaml')):
    with path.open() as f:
        doc = yaml.load(f, Loader=UniqueLoader)
    assert isinstance(doc, dict) and 'on' in doc and 'jobs' in doc, str(path)
print('工作流 YAML 结构与重复键检查通过')
PY
```

逐项确认：三个顶层 env；各实际编译容器三变量；两 caller 的 contents write/secrets inherit；nightly 无定时触发；macOS 重签在最后修改 bundle 之后、DMG 之前；entitlements 保留；无新增隐藏错误的 continue-on-error。可额外运行 actionlint，但不替代调用链审查。

## 6. GitHub 配置、推送与启动

以下需明确授权，不重复创建已有仓库，不无故覆盖已有 Secrets。

### 6.1 提交与推送

只有远端不存在且已获创建授权时执行建仓；预建空仓和已有提交的仓库都跳过。先确认公开/私有，示例为公开；需私有时改用 --private：

```bash
gh repo create "$R" --public --description 'Self-hosted RustDesk client builds'
```

本地新初始化的仓库（含预建空远端）添加 origin；已有 clone 自带 origin，不重复执行：

```bash
git -C "$WT" remote add origin "https://github.com/$R.git"
```

审查全部已暂存内容，用新提交保留历史；无变化不创建空提交。提交信息按本次事实填写并用 HEREDOC：

```bash
git -C "$WT" -c user.name="$GH_OWNER" -c user.email="$GIT_EMAIL" \
  commit -m "$(cat <<'EOF'
Prepare the selected RustDesk release for self-hosted client builds.
EOF
)"
git -C "$WT" -c credential.helper='!gh auth git-credential' \
  push -u origin "$BUILD_BRANCH"
BUILD_SHA=$(git -C "$WT" rev-parse HEAD)
REMOTE_SHA=$(git -C "$WT" -c credential.helper='!gh auth git-credential' \
  ls-remote origin "refs/heads/$BUILD_BRANCH")
test "${REMOTE_SHA%%[[:space:]]*}" = "$BUILD_SHA"
gh repo view "$R" --json defaultBranchRef --jq .defaultBranchRef.name
```

核对默认分支与已推送流程一致；workflow_dispatch 要求默认分支存在该工作流。若不一致先查实际状态，改变默认分支需明确授权。fast-forward 被拒先查远端新提交，不 reset/amend/force push。保留上游许可证和版权声明。

### 6.2 Secrets 与权限

仅新设/更新时执行，标准输入设置，不打印值；必须是 Actions Secrets，不是 Variables：

```bash
python3 - <<'PY'
import os, subprocess
for name in ('RENDEZVOUS_SERVER', 'RS_PUB_KEY', 'API_SERVER'):
    subprocess.run(['gh', 'secret', 'set', name, '--repo', os.environ['R'], '--app', 'actions'],
                   input=os.environ[name].encode(), check=True)
PY
gh secret list --repo "$R" --app actions
gh api "repos/$R/actions/permissions"
gh api "repos/$R/actions/permissions/workflow"
```

确认 Actions 启用、组织策略允许 action、默认 workflow 权限保持 read。需启用 Actions/改其他设置时说明具体变更并获授权，不改仓库默认 Token 为 write。

### 6.3 触发并准确关联本次 run

先看同渠道是否有构建在跑；并发向同一 nightly Release 发布可能混入不同版本资产。不无故并发触发或自动取消他人任务：

```bash
gh run list --repo "$R" --workflow flutter-nightly.yml --limit 10 \
  --json databaseId,headSha,status,conclusion,url
DISPATCH_AT=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
gh workflow run flutter-nightly.yml --repo "$R" --ref "$BUILD_BRANCH"
```

若 gh 返回本次 run URL，使用其中 ID；否则按工作流、事件、分支、SHA、触发时间查询，不随便取最近一个：

```bash
gh run list --repo "$R" --workflow flutter-nightly.yml \
  --event workflow_dispatch --branch "$BUILD_BRANCH" --commit "$BUILD_SHA" \
  --created ">=$DISPATCH_AT" --limit 20 \
  --json databaseId,headSha,createdAt,status,conclusion,url
```

空结果可能是 run 尚未生成，不等于要再次触发。稍后查实际状态；候选不唯一时核对 URL/时间。确定后将真实数字 ID 赋给 RID：

```bash
RID='本次确认的数字run_id'
gh run view "$RID" --repo "$R" --json headSha,status,conclusion,url
gh api --paginate "repos/$R/actions/runs/$RID/jobs?per_page=100" \
  --jq '.jobs[] | {name,status,conclusion}'
```

queued 时零 job 可能正常，要结合 run 状态。startup_failure 且零 job 时查 caller 权限、语法、政策和错误，不一概归因。

用户只要求确认开始时，交付正确 run URL、SHA、queued/in_progress 证据并注明尚未完成；要求等到结束时执行：

```bash
gh run watch "$RID" --repo "$R" --exit-status
```

failure 就是本次 workflow 失败，不能以部分包存在改称全绿。查失败 job、发布依赖，说明未更新/仍为旧包的平台。历史 job 数、耗时、skipped 数不是未来固定标准，应按当前矩阵核对。

## 7. 验证：不必每次下载所有安装包

### 7.1 范围与证据边界

| 情况 | 最低检查 | 下载策略 |
|---|---|---|
| 相同 commit、Secrets、工具链、工作流重跑，已有验收基线 | 本次 SHA/run、预期 jobs、发布资产与时间 | 可不下载，不是新的运行时验收 |
| 升级上游或改配置 | 重读源码/编译/打包路径，核本次构建和发布 | 按受影响平台抽查，不默认一份 Linux 包证明四平台 |
| 首次流程、编译环境变化、跨平台补丁 | 检查各受影响编译边界及对应产物 | 建议覆盖各平台，Windows 可取未打包 artifact |
| macOS 签名/打包变化 | 最终 seal、嵌套代码、entitlements、安装测试 | 可在 Mac CI 检查，不必本机下 DMG |
| WebSocket/API/服务端兼容性变化 | 默认值、WebSocket 两条路径、端到端连接 | 需实际运行，不只搜字符串 |

上游升级不是补丁没变就完全不用验。托管镜像、未固定依赖、cache、调试签名也会变化；同源码 SHA 不代表整个构建环境相同。

CI 自检可减少本机下载，但属于额外实现任务，参考仓库没有全面内置值/端到端自检。正确策略应覆盖有效默认值、三变量跨编译边界、API/ws/wss、各平台打包/签名，不只找公钥。

strings/原始字节包含某值仅为静态旁证，不证明运行路径使用；次数受优化影响，缺失可能是字符串拆分。公钥命中、官方域名为零、邻域相邻都不是全包正确充分条件。movabs 是 x86 指令，不能泛称 arm64 也这样实现。

若写 CI 字符串检查，避免 strings | grep -q 在 pipefail 下提前退出造成 SIGPIPE；Windows 明确 shell。不输出服务器值，不宣称日志掩码绝对防泄漏。

### 7.2 查本次产物，不拿旧 Release 当证据

```bash
gh api "repos/$R/releases/tags/nightly" \
  --jq '.assets[] | {name,size,digest,updated_at,browser_download_url}'
gh api --paginate "repos/$R/actions/runs/$RID/artifacts?per_page=100" \
  --jq '.artifacts[] | {id,name,size_in_bytes,expired,created_at}'
```

nightly 可被覆盖；交叉核对 run 日志、对应 artifact、时间、预期资产。digest 可能缺失；有 SHA256 时用于核下载一致性，不证明发布者身份/行为。

选择下载时从实际列表取文件名，用新目录，不必全平台都下载：

```bash
ASSET='从列表选择的完整文件名'
DOWNLOAD_DIR="$ROOT/download"
mkdir -p "$DOWNLOAD_DIR"
gh release download nightly --repo "$R" --pattern "$ASSET" --dir "$DOWNLOAD_DIR"
```

解包失败/断流先比 size/digest，不只凭 Mac 损坏提示断言下载不全。公开资产可用查询返回的 browser_download_url 单线程 curl --fail --location --continue-at - 续传；不猜 URL、不把 Token 交给 curl、不并发写同一文件。私有资源优先 gh 认证通道。

### 7.3 静态检查选对核心文件

参考位置如下，新版本先查实际布局：

| 平台 | 解包与核心文件 |
|---|---|
| Linux deb | ar 提取、解开 data.tar.*；常见 usr/share/rustdesk/lib/librustdesk.so，不是小启动器 |
| Android APK | ZIP 内 lib/arm64-v8a/librustdesk.so；其他 ABI 路径不同 |
| Windows | 安装后/未打包 artifact 内 librustdesk.dll；对压缩 exe/MSI strings 不足以核验 |
| macOS DMG | app 的 Contents/Frameworks/liblibrustdesk.dylib，不是小主程序 |

参考 Windows artifact 名为 rustdesk-unsigned-windows-x86_64，先核本次列表，不套历史 ID：

```bash
gh run download "$RID" --repo "$R" \
  --name rustdesk-unsigned-windows-x86_64 --dir "$ROOT/windows-artifact"
```

### 7.4 macOS 最终签名检查

在 Mac/Mac CI 执行，APP 指向最终 DMG 内或安装后的 app，不是重签前中间目录。逐条执行并记录退出码；spctl 可能非零，不把它和 seal 校验混为一谈：

```bash
APP='/absolute/path/to/RustDesk.app'
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv --verbose=4 "$APP"
codesign -dv --verbose=4 "$APP/Contents/MacOS/service"
codesign -d --entitlements :- "$APP"
spctl --assess --type execute --verbose=4 "$APP"
```

严格 seal 应通过；参考 ad-hoc 分支保留 runtime 与 Release entitlements：app-sandbox=false、allow-jit=true、device.audio-input=true、network.client=true。新版本按自己的 entitlements 核，不盲删项。

spctl 是另一层策略检查，未公证 ad-hoc app 可能被拒；seal 通过不代表 Gatekeeper 接受，被拒也不等于下载损坏。运行、音频、屏幕录制、辅助功能授权需另验。

## 8. 安装与运行验收

### 8.1 选对架构

用实际 Release 名称，下面只是参考规则：

| 设备 | 常见选择 |
|---|---|
| Windows x64 | rustdesk-版本-x86_64.exe 或 .msi |
| Windows ARM64 | rustdesk-版本-aarch64.exe |
| Mac Apple 芯片 | rustdesk-版本-aarch64.dmg，uname -m 常为 arm64 |
| Mac Intel | rustdesk-版本-x86_64.dmg |
| Android arm64 | rustdesk-版本-aarch64.apk，常见新款手机用此 ABI |
| Linux x64 | 对应发行版 .deb/.rpm/.AppImage |

sciter 是旧 UI，unsigned.tar.gz 等通常为中间产物，不作安装包。universal APK 可用但较大；armv7/x86_64 APK 并非所有设备适用。

### 8.2 安装安全注意

- Windows 未可信签名可能遇 SmartScreen；先核来源/哈希，企业策略可能禁止运行，不要求关闭系统防护。exe/MSI 行为以当前版本为准。
- Android 覆盖安装要求签名兼容。证书不匹配等具体问题才考虑备份后卸载，不一律卸载而丢配置。未来稳定升级保管同一正式 keystore。
- macOS 正常替换安装，不把 cp -R 当作必定去 quarantine，也不合并复制进旧 app 留陈旧资源。先验 seal；坏 seal 优先重打包，不随手 codesign --deep。
- 来源已核实、seal 正确但被 Gatekeeper 拦截时，按系统允许的隐私与安全性/仍要打开等用户授权方式处理；企业设备可能不允许例外。不全局禁用 Gatekeeper，不自动清全部扩展属性。quarantine、provenance、签名、公证不同。
- 确需本地重签时保留 entitlements、runtime、嵌套顺序再验；单行重签丢权限不能称无害。

### 8.3 实际优先级与旧配置

参考版本：

- ID：Windows 文件名 → custom-rendezvous-server 选项 → 内置 PROD → 保存的 rendezvous_server → 列表默认。按空值解析，不是连不上自动换列表。
- API 内层：Windows 文件名 API → 调用者 API → 编译期 API → 自有 ID 推导 → 官方 API；外层另有禁注册/URL 处理。
- Key：Windows 文件名 → 本地/服务进程选项 → 编译期 RS_PUB_KEY。非法 Base64 的 get_rs_pk 返回 None，不自动官方公钥重试。
- Relay：显式选项 → hbbs 下发 → ID 端口加 1；异主机靠正确下发/配置，不靠推导。
- Config::get_option：overwrite settings → Config2 options → default settings，不只是用户 TOML。

网络选项由 Config2 保存到 **RustDesk2.toml**；RustDesk.toml 是另一配置，包含身份等重要状态。不要为清网络而删除它。

普通桌面用户目录参考：Windows `%APPDATA%\RustDesk\config\RustDesk2.toml`，Linux `~/.config/RustDesk/RustDesk2.toml`，macOS `~/Library/Preferences/RustDesk/RustDesk2.toml`。服务可能用不同账号/路径，Windows 有 LocalService 转换；APP_NAME/ORG 变化也改变路径。以实际进程、权限、日志为准。

### 8.4 验收步骤

优先用没有旧服务/配置的 VM 或设备；换普通用户不保证系统后台服务也隔离。

1. 安装对应平台/架构新包，不填服务器字段，观察是否接入用户服务器。
2. 从日志/服务端记录核实际 ID/API 端点；字段空/非空不单独证明内置值生效。
3. 服务端支持 WebSocket 时分别关闭/开启后接入，API 字段为空，覆盖编译期协议补丁。
4. 登录 API、设备注册/管理、实际远程控制；需中继时测 relay，不能只看就绪。
5. 核平台权限/功能，尤其 macOS 屏幕录制、辅助功能、音频需求，记录未测项。
6. 旧设备先备份，只处理相关网络选项，不删身份、私钥、永久密码、全部配置；GUI/服务不同步先查 IPC/服务配置。

流水线成功、静态值存在、seal 有效不等于端到端验收完成。

## 9. 故障定位：先证据后结论

| 现象 | 先检查什么 |
|---|---|
| startup_failure/零 job | caller/callee 权限、语法、政策、实际错误，不仅凭零 job 定性 |
| Linux 默认值错，其他平台正常 | 编译容器变量传播，参考 action 需 with.env |
| API 空且开 WebSocket 不接入，填同 HTTPS API 恢复 | check_ws 编译期 API、实际 ws/wss URL、升级路由/端口 |
| Mac 提示损坏 | size/digest、严格 seal、service、quarantine、Gatekeeper，不只靠提示 |
| 个别旧设备连旧服务器 | 本地/服务/overwrite/Windows 文件名覆盖，不只清 UI |
| Android 缺图标 | 上游完整文件表/目标索引、gitignore 误吞 |
| Flatpak apt 404 | 失败 URL、索引刷新、源状态，不武断缓存原因/保证重跑成功 |
| run 失败但部分包存在 | 分页 jobs、发布依赖、更新时间，保留 failure 状态 |
| 解包失败 | 大小、SHA256、格式，有截断证据才续传 |
| push 拒绝/认证失败 | gh 权限、helper、远端新提交，不改全局/强推 |

不为全绿隐藏失败，不自动批量重跑；重试依据日志与授权。

## 10. 每次交付必须说明

- 上游 tag、是否预发布、主仓库/公共库 commit。
- 产物仓库、构建 commit、本次 run URL/真实状态；仅确认启动时注明未完成。
- 设备实际包名/来源，失败或未刷新平台。
- 已执行检查、静态旁证、待用户运行验收，不写全部保证正确。
- 手册保留位置，不追加个人参数，不擅自清其他内容。

历史证据边界：1.5.3 曾分别完成多平台内置值静态检查、WebSocket 源码/分支核对、修复后 Mac seal/entitlements 检查；最后一次全量运行仍有 Flatpak 失败，未完成所有设备最终端到端验收。历史只说明已验证部分，不能保证未来四平台全部通过。
