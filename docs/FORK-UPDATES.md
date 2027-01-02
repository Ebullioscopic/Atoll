# Fork 更新渠道（iuin8/Atoll）

本 fork 不向官方上游更新源检查更新，也不复用上游 release workflow 的 secrets。

- **更新源（Sparkle）**：`https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml`
  - 专用分支 `update-channel`（仅放 `Updates/appcast.xml`，不参与代码构建/上游同步）。
  - 只有 `Fork (iuin8/Atoll)` 一个可选频道；旧版保存的 stable/beta/alpha/nightly/dev 值也全部解析到该 fork 源，避免误拉上游包。
- **私钥不是安装 app 自动生成的**：`sparkle_ed_private.key` 是配置 fork 更新渠道时由发布者用 Node/Ed25519 生成并写入本机 `~/.config/atoll-fork/` 的；安装包/`/Applications/Atoll.app` 只嵌入公钥 `SUPublicEDKey`，不包含也不创建私钥。普通安装/更新不需要它；只有发布新版本的人需要备份它。丢失本地私钥后无法为已装旧客户端签新包，需生成新密钥对、更新 `Info.plist` 公钥并手动分发一次过渡版。
- **签名公钥**：`DynamicIsland/Info.plist` 的 `SUPublicEDKey` 已是 fork 自己的 EdDSA 公钥；`SUFeedURL` 与 `UpdateChannel.feedURL` 指向上述 update-channel 分支。
  - 私钥不入库：本机在 `~/.config/atoll-fork/sparkle_ed_private.key`（0600；同目录 `sparkle_ed_public.key` 可核对）。妥善备份，丢失后旧客户端无法验证新包，需要重新分发新公钥的 app。
- **发布方式**：本地脚本（需要本机 Apple Development 签名身份、Sparkle 私钥、已登录且对 `iuin8/Atoll` 有写权限的 `gh`）：

  ```bash
  scripts/publish-fork-update.sh v3.2.0-fork.2 [numeric-build]
  ```

  脚本会：Release 构建（注入 `MARKETING_VERSION`=`$VERSION`、`CURRENT_PROJECT_VERSION`=`$BUILD`）→ Apple Development 签名 → zip → Sparkle `generate_appcast --ed-key-file` 生成强签名 appcast → 在 `iuin8/Atoll` 创建/更新 prerelease（zip + appcast）→ 更新 `update-channel` 分支的 `Updates/appcast.xml`。
- **当前首个 fork release**：`v3.2.0-fork.1`（build `20261228001`，zip 资产 `Atoll-3.2.0-fork.1.zip`，提交 `e030087`），appcast 位于 `iuin8/Atoll` 的 `update-channel` 分支（当前提交 `1dd7573`）。
  - Feed：<https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml>
  - Release：<https://github.com/iuin8/Atoll/releases/tag/v3.2.0-fork.1>
  - 已核对：远端 zip 长度 27,806,000 字节、EdDSA 签名用 fork 公钥验证通过、Release 下载 URL HTTP 200；构建产物 Info.plist 的 `SUFeedURL`/`SUPublicEDKey` 与 feed 一致。
  - 本机已安装 `3.2.0-fork.1`（PID 42172，Apple Development 签名）；旧的 3.1.0 fork 备份在 `host/backups/Atoll-3.1.0-fork-build1637.app`。旧 3.1.0 构建仍编译为上游源，已被替换。
  - 未做 GUI 内“检查更新”实点验证（按工作区规约需用户在场/授权）；已验证 feed/asset/签名/公钥与安装版一致性。
- **注意**：
  - 本 fork 用 Apple Development 证书签名，不是官方 Developer ID/公证分发；本机自用更新可验证 EdDSA，其他机器若下载会受 Gatekeeper 影响。
  - 未来 iOS/其他桥接不需要；仅当前 macOS fork 使用。官方上游 GitHub Actions（`release.yml`）使用上游 secrets（APP_ID、Developer ID 证书、公证 API key、上游 Sparkle 私钥），在本 fork 不可直接运行；请用本脚本或另建 fork 专用 workflow。
  - 更新前验证：`curl -fsSL <feed-url>` 应返回 appcast；公钥、`edSignature`、zip 长度一致；Sparkle 客户端会拒绝签名不匹配的包。

## 无鼠标验收（推荐每次发版/改渠道后运行）

- `scripts/verify-fork-update.sh` 会用 `scripts/check-fork-update.m` 编一个命令行进程，直接调用 Sparkle 的 `SPUUpdater`，注入无窗口的 `SPUUserDriver`；不创建窗口、不激活 app、不发送鼠标键盘事件。它读取已安装 app 的真实 `Info.plist`/feed 并执行一次真实更新检查。

```bash
cd host/Atoll && scripts/verify-fork-update.sh /Applications/Atoll.app
```

  已实测（2026-12-28，安装版 3.2.0-fork.1 / build 20261228001）：
  ```text
  INFO=host=/Applications/Atoll.app version=3.2.0-fork.1 build=20261228001 feed=https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml
  EVENT=check_started
  RESULT=UPTODATE hostVersion=3.2.0-fork.1 error=You’re up to date!
  ```
- 第二组测试用本地合成 feed（把 appcast 的 build 改为 `20261228999`、shortVersion 改为 `3.2.0-fork.99-test`，仅用于报告更新可得；不会下载/安装）：
  ```bash
  # 先准备 /tmp/fork-test-feed/appcast.xml（基于已下载的 fork appcast 修改版本）
  python3 -m http.server 8791 --bind 127.0.0.1 --directory /tmp/fork-test-feed &
  scripts/verify-fork-update.sh /Applications/Atoll.app http://127.0.0.1:8791/appcast.xml
  # RESULT=UPDATE_FOUND version=3.2.0-fork.99-test build=20261228999 title=3.2.0-fork.1
  ```
  这验证了 Sparkle 能解析/信任 fork appcast、判断 up-to-date，也能识别更新并报告版本；无需 UI 点击。**未测**的是实际下载→解压→安装→重启这条 Sparkle 安装链路（避免自动替换当前 app；如需测试可在隔离环境做）。
- 注意：harness 需要带 headers 的 `Sparkle.framework`（Xcode build products 或 DerivedData；安装后的 app 内只有运行时 framework，无 headers）。脚本会自动在 `/tmp/Atoll-Prod-V5/Build/Products` 或 Xcode DerivedData 查找；`/tmp` 清掉后先构建一次或设 `FORK_DERIVED_DATA`。
