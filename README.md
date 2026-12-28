# 萃志（Cuizhi）HarmonyOS 客户端 & 局域网同步服务端

萃志是一款 HarmonyOS 咖啡记录 App：管理咖啡豆档案、记录萃取参数与曲线、跟踪养豆/赏味期、连接咖啡机与蓝牙秤实时遥测，并可通过局域网同步服务在手机与 NAS/电脑之间同步数据。

本仓库包含 **HarmonyOS 客户端源码**；**同步服务端可执行文件**以 Release 附件形式提供（Linux amd64）。

- 客户端源码：本仓库 `main` 分支
- 服务端二进制：见 [Releases](https://github.com/eatl104/oliware-cuizhi-harmony/releases) 附件 `ksk-linux-amd64`

---

## 目录结构（客户端）

```
AppScope/                     应用级配置（包名 com.disx.coffeelog、版本号、图标）
entry/                        主模块（ArkTS / ArkUI）
  src/main/ets/
    pages/Index.ets           主页面与各 Tab 装配
    components/               豆仓、萃取、曲线、咖啡机卡片、调参弹窗、标签打印等组件
    data/                     数据仓储、同步、蓝牙秤、咖啡机 HTTP/WS、AI、打印等
    model/                    数据模型与纯逻辑（曲线分析、养豆期、豆卡视觉等）
  src/main/module.json5       权限与模块声明
  src/main/resources/         图标、颜色、网络配置等资源
build-profile.json5           构建与签名配置（签名材料不入库）
tests/core.test.mjs           核心纯逻辑单元测试（Node 直接运行 .ets 源码）
安装到手机.command            macOS 一键编译/安装脚本（可选）
```

---

## 服务端部署

服务端为单文件 Go 程序（`ksk`），内置：

- 萃志局域网同步接口：`GET/PUT /api/coffee/data`、`GET /api/coffee/status`
- 管理页 `/` 与其它 `/api/*` 接口（复用自 `ksk`，含定时抓取任务）
- 数据文件：咖啡数据保存在配置 `store.path` 同目录的 `coffee.json`，SQLite 为 `ksk.db`

### 方式一：直接使用 Release 可执行文件（推荐）

附件 `ksk-linux-amd64` 适用于 Linux amd64（NAS、x86 服务器、Docker 等）。

```bash
# 1. 下载附件（版本号按最新 Release 替换）
curl -L -o ksk-linux-amd64 \
  https://github.com/eatl104/oliware-cuizhi-harmony/releases/download/v2.0.57/ksk-linux-amd64
chmod +x ksk-linux-amd64

# 2. 准备目录与配置
mkdir -p ~/cuizhi-server && cd ~/cuizhi-server
mv ../ksk-linux-amd64 ./ksk
./ksk init                      # 生成默认 config.yaml（按需修改，勿提交到 Git）
```

`config.yaml` 中与同步服务相关的关键项：

```yaml
store:
  path: data/ksk.db             # coffee.json 会生成在同目录 data/coffee.json
```

启动服务：

```bash
# 监听 8080，同时运行默认的每日定时任务
./ksk serve

# 指定端口 / 只提供同步与管理页面（不跑定时抓取）
./ksk serve -addr :8080
./ksk serve -addr :8080 -no-schedule

# 使用自定义配置文件
./ksk -config /path/to/config.yaml serve -addr :8080
```

启动后终端会打印管理页与本机局域网访问地址，例如 `http://<服务端局域网IP>:8080`。

验证同步接口：

```bash
curl http://127.0.0.1:8080/api/coffee/status
# 首次尚无数据时 /api/coffee/data 返回 404，App 首次同步写入后即可读取
```

#### 常驻运行

- **systemd**（Linux 服务器 / 部分 NAS）：

  ```ini
  [Unit]
  Description=Cuizhi sync server (ksk)
  After=network.target

  [Service]
  WorkingDirectory=/opt/cuizhi-server
  ExecStart=/opt/cuizhi-server/ksk serve -addr :8080
  Restart=always

  [Install]
  WantedBy=multi-user.target
  ```

  保存为 `/etc/systemd/system/ksk.service` 后执行：

  ```bash
  sudo systemctl daemon-reload
  sudo systemctl enable --now ksk
  sudo systemctl status ksk
  ```

- **nohup / 群晖等无 systemd 环境**：

  ```bash
  cd /volume1/docker/ksk
  nohup ./ksk serve -addr :8080 >> ksk.log 2>&1 &
  ```

- **Docker**（示例）：将二进制与 `config.yaml`、`data/` 挂载进容器，入口执行 `./ksk serve -addr :8080`，映射 8080 端口即可。

### 方式二：从服务端源码编译

需要 Go 1.25+：

```bash
go test ./internal/coffee/... ./internal/web/...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
  go build -trimpath -ldflags="-s -w" -o ksk-linux-amd64 .
```

Windows / macOS 如需本地运行，去掉 `GOOS/GOARCH` 后直接 `go build -o ksk .` 即可。

### 安全注意事项

- 同步接口与管理页**没有登录鉴权**，仅应在局域网内使用；**不要把 8080 端口映射到公网**。
- `config.yaml`、`data/`（`ksk.db`、`coffee.json`）可能包含个人数据与通知密钥，已被 `.gitignore` 排除，请勿提交。
- App 设置中的同步口令字段仅用于自定义反向代理/网关鉴权；当前服务端本身不校验 Token。

---

## 客户端编译（HarmonyOS）

### 环境要求

- DevEco Studio（含 HarmonyOS SDK API 12 / `5.0.0(12)`，与 `build-profile.json5` 的 `compatibleSdkVersion` 一致）
- 已配置签名；`build-profile.json5` 默认 `signingConfigs: []`，不包含证书与密码
- 命令行编译需可用的 `DEVECO_SDK_HOME`、`JAVA_HOME`、`hvigorw`（DevEco Studio 自带）

### 签名配置（首次）

1. 用 DevEco Studio 打开仓库根目录。
2. 进入 **File > Project Structure > Project > Signing Configs**，勾选 *Automatically generate signature*（或配置自有证书/Profile）。
3. 签名信息会写入本机 `.sign/sign-config.json5` 或 DevEco 本地配置，已被 `.gitignore` 忽略。

### 编译

**方式一：DevEco Studio**

菜单 **Build > Build Hap(s)/APP(s) > Build Hap(s)**，产物位于：

```
entry/build/default/outputs/default/entry-default-signed.hap
```

**方式二：命令行（hvigorw）**

```bash
# 以 DevEco Studio 自带工具链为例（路径按本机安装位置调整）
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
export JAVA_HOME="/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home"
export PATH="/Applications/DevEco-Studio.app/Contents/tools/node/bin:$PATH"
HVIGOR="/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw"

# Debug 包
"$HVIGOR" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

# Release 包
"$HVIGOR" assembleHap --mode module -p product=default -p buildMode=release --no-daemon
```

可选：仓库自带 `安装到手机.command`（macOS），支持双击安装现有签名包、`--build` 先编译再安装、以及指定无线调试地址 `IP:端口`。

### 单元测试（纯逻辑模块）

```bash
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node tests/core.test.mjs
# 或使用任意 Node.js 18+
node tests/core.test.mjs
```

---

## 客户端连接服务端

1. 确保手机与服务端处于同一 Wi-Fi/局域网。
2. 打开 App → 设置 → 同步地址，填写：
   ```
   http://<服务端局域网IP>:8080/api/coffee/data
   ```
3. 保存后触发同步；服务端无鉴权时同步口令留空即可。
4. 首次同步会把 App 本地数据写入服务端 `coffee.json`；之后每次同步使用 ETag 做冲突保护。

---

## 主要功能

- **豆仓**：豆卡/列表视图、库存与用豆统计、保存方式（常温/冷藏/冷冻）、自定义养豆起止天数、赏味日历与自定义养豆规则。
- **最佳赏味提醒**：优先使用系统代理提醒（`reminderAgentManager`）；手机/平板未开通代理提醒开放能力时自动回退到 Calendar Kit，在系统日历本地账户「萃志赏味提醒」创建 09:00 带提醒日程（需授予日历读写权限；用户手动删除日程后状态会自动清理）。
- **在线调参**：交互式压力/流量曲线画布（拖动时长/目标值滑标、预设芯片）、多段步骤编辑、导入/导出 `oliware-profile/1` JSON、写入/另存/删除机内方案。
- **蓝牙标签打印（Brother PT-P300BT）**：
  - 支持 12/9/6mm TZe 标签带、自动裁切/连打模式。
  - 支持「整包」（总重）与「分装 N 包」（2–20 包，按总重均分或逐包填写克重），每张自动带 `分装 i/N · 克重`。
  - 可选内容：养豆天数、赏至截止日、冷冻/分装日期（可编辑）、批次、推荐方案、勿复冻、每杯粉量估算杯数；模板设置会自动记忆。
- **咖啡机实时监控**：WebSocket 遥测、表盘/实时曲线、去皮归零确认、机内记录自动补录（水位线只补录新记录、跳过历史大量记录、机器运行态自动延后；更早记录可在「记录」页手动补录）。
- **看板统计**：近 12 周萃取热力图、近 20 杯趋势图、各方案表现统计（带曲线分析缓存）。
- **同步**：局域网 Go 服务端 `/api/coffee/data`，带 ETag 冲突保护；AI Key 使用系统 Asset Store 保存。

## 版本与发布

- 客户端版本定义在 `AppScope/app.json5`（当前 `versionName: 2.0.57`）。
- 每个 Release（如 [v2.0.57](https://github.com/eatl104/oliware-cuizhi-harmony/releases/tag/v2.0.57)）附带服务端可执行文件 `ksk-linux-amd64`，便于服务端与客户端配套升级。
