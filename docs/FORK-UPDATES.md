# Fork 更新渠道（iuin8/Atoll）

本 fork 不向官方上游更新源检查更新，也不复用上游 release workflow 的 secrets。

- **更新源（Sparkle）**：`https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml`
  - 专用分支 `update-channel`（仅放 `Updates/appcast.xml`，不参与代码构建/上游同步）。
  - 只有 `Fork (iuin8/Atoll)` 一个可选频道；旧版保存的 stable/beta/alpha/nightly/dev 值也全部解析到该 fork 源，避免误拉上游包。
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
