# 本地下游维护与二次开发指南

由于上游仓库 `abue-ammar/tinycast` 不接收外部 PR，本文档记录这套自维护版本的 **Git 分支模型、上游同步方式、补丁管理原则、本地构建脚本与渠道隔离规范**，便于长期跟进上游新功能并维持较低的维护成本。

---

## 1. 仓库与分支约定

本仓库采用 **Patch Stack（补丁栈）+ Rebase** 模式：

| 名称 | 作用 | 规则 |
| --- | --- | --- |
| `upstream` | 上游官方仓库（`https://github.com/abue-ammar/tinycast.git`） | **只读**，已禁用 `push`（`DISABLED`） |
| `origin` | 个人 Fork 仓库（`https://github.com/17307/tinycast.git`） | 备份 `main` 与 `custom` 分支 |
| `main` 分支 | 严格镜像 `upstream/main` | **永远不直接提交本地改动**，只做 fast-forward 同步 |
| `custom` 分支 | 长期维护的个人补丁分支（跟踪 `origin/custom`） | 所有自定义修复与功能均按主题拆分为小而独立的 commit 放在这里 |

已在本仓库 `.git/config` 启用的辅助配置：
- `rerere.enabled = true`：记住历史冲突解法，后续同步遇到相同冲突时自动套用。
- `rebase.autoStash = true`：执行 `rebase` 时自动暂存未提交改动，结束后自动恢复。

> 合规提醒：Tinycast 采用 **AGPL-3.0-or-later**（见 [LICENSE](../LICENSE)）。若对外分发修改后的构建产物，须按 AGPL-3.0 公开对应源码。

---

## 2. 当前补丁栈清单

查看你当前与上游的全部差异提交：

```sh
git log --oneline main..custom
```

当前维护的补丁按职责严格分层：

1. **`fix(clipboard): use TextKit 2 preview for large text entries`**
   - 将右侧剪贴板文本预览从无虚拟化的 SwiftUI `Text + .textSelection(.enabled)` 替换为 TextKit 2 视口虚拟化 `ClipboardTextPreview`，解决大文本条目打开剪贴板历史时的主线程卡顿；同步优化 `⌘K` 菜单标题折叠与弹窗首帧刷新顺序，并补充单元测试。
   - **退场条件**：如果上游未来实现了同等性能的剪贴板大文本预览，可在 `rebase` 时直接丢弃此提交。
2. **`chore(build): add Xcode 26.6 and macOS 26.4 compatibility workarounds`**
   - 适配本机 Xcode 26.6（Swift 6.3）与 macOS 26.4 的编译器/工具差异（上游主干面向 Xcode 27）。
   - **退场条件**：本机升级到 Xcode 27 后，可直接 `git rebase -i main` 删除此提交，减少维护面。
3. **`chore(fork): add local build script and downstream maintenance guide`**
   - `Scripts/local-build.sh` 与本文档 `docs/local-fork.md`。

---

## 3. 同步上游新功能（日常工作流）

建议在 GitHub 上对 `abue-ammar/tinycast` 开启 **Watch → Custom → Releases** 接收发版通知。

### 方式 A：一条命令完成同步、测试、编译并升级正式版（日常推荐）

```sh
# 同步上游 + 跑剪贴板测试 + 更新 /Applications/Tinycast.app 并重启
./Scripts/local-build.sh --channel stable --sync --test --install

# 同步完把最新 main 与 rebase 后的 custom 推到个人 Fork
git push origin main
git push --force-with-lease origin custom
```

> 如需让 About 中显示与上游发版一致的版本号，可先看一眼最新 tag（`git tag --sort=-v:refname | head -n 5`），再加 `--version <semver>`（例如 `--version 0.19.1`）。

### 方式 B：手动分步同步（遇到代码冲突时使用）

```sh
git fetch upstream
git checkout main && git merge --ff-only upstream/main
git checkout custom
git rebase main
```

遇到冲突时：
1. 判断上游是否已经用更好的方式解决了同一问题：
   - **上游已解决**：直接 `git rebase --skip` 丢弃对应旧补丁；
   - **仍需保留**：解决冲突文件后 `git add <files> && git rebase --continue`。
2. 同步完成后推送到个人 Fork：
   ```sh
   git push origin main
   git push --force-with-lease origin custom
   ```
3. 跑构建脚本重新安装正式版：
   ```sh
   ./Scripts/local-build.sh --channel stable --test --install
   ```

---

## 4. 一键构建脚本 `Scripts/local-build.sh`

脚本默认以 **Release（`-O`）优化模式**、本机架构（`arm64`）与本地证书 `Tinycast Self-Signed` 进行构建，输出到 `build/`。出于安全考虑，脚本未传 `--channel` 时默认构建隔离的 `dev` 渠道，升级日常主力需显式传 `--channel stable`。

常用组合：

```sh
# 日常升级正式版：同步上游 + 跑剪贴板测试 + 覆盖 /Applications/Tinycast.app 并重启
./Scripts/local-build.sh --channel stable --sync --test --install

# 正式版并归档 DMG（build/Tinycast-<version>.dmg）
./Scripts/local-build.sh --channel stable --version 0.19.1 --dmg --install

# 改较大功能前先用隔离版试跑（不碰正式版数据与 /Applications/Tinycast.app）
./Scripts/local-build.sh --test --dmg

# 跑全量 TinycastTests 测试套件后安装正式版
./Scripts/local-build.sh --channel stable --test-all --install
```

---

## 5. 双渠道隔离与数据迁移

| 维度 | `stable` 渠道（当前日常主力） | `dev` 渠道（实验隔离测试） |
| --- | --- | --- |
| App 名称 | `Tinycast.app` | `Tinycast Dev.app` |
| Bundle ID | `com.abueammar.tinycast` | `com.abueammar.tinycast.dev` |
| URL Scheme | `tinycast://` | `tinycast-dev://` |
| 数据目录 | `~/Library/Application Support/com.abueammar.tinycast/` | `~/Library/Application Support/com.abueammar.tinycast.dev/` |
| 应用内自动更新 | 已通过 `defaults` 关闭（防止被官方版覆盖） | **默认彻底禁用**（见 [updates.md](features/updates.md)） |

注意事项：
- **权限持久性**：本机钥匙串已配置固定签名证书 `Tinycast Self-Signed`（生成方式见 [signing.md](signing.md)）。只要一直使用该证书签名，覆盖安装后 macOS 会保留辅助功能（Accessibility）和输入监控权限，无需每次重新授权。
- **自动更新保持关闭**：本机已关闭 `com.abueammar.tinycast` 的 `automaticallyCheckForUpdates`；若未来恢复过备份，建议在 **Settings → General** 确认 **Automatically check for updates** 仍处于关闭状态。
- **双开注意事项**：如临时拉起 `Tinycast Dev.app` 测试新改动，避免与 `Tinycast.app` 绑定相同全局快捷键，且 Hyper Key 映射同一时间仅在一个实例中启用。
- **数据迁移**：如需把数据在 `Tinycast.app` 与 `Tinycast Dev.app` 之间同步，可通过自带 **Settings → Backup** 导出再导入。

---

## 6. 后续新增自定义改动时的开发规范

为保证未来每次 `git rebase main` 都轻松无痛，新增个人改动时请遵循：

1. **一件事一个独立 Commit**：不要把新功能、Bug 修复和构建脚本混在同一个提交里；提交信息保持清晰的 Conventional 风格（如 `fix(clipboard): ...`、`feat(...): ...`）。
2. **最小化侵入上游高频文件**：优先抽离独立子视图/辅助类型，减少对 `RootPaletteView.swift`、`AppCore.swift` 等中心文件的改动行数。
3. **尽量不手改 `.xcodeproj`**：新增 Swift 文件时，优先放在现有同功能文件内；若确需新建文件，请先 `brew install xcodegen`，修改后执行 `xcodegen generate` 并把 `Tinycast.xcodeproj` 的变更收敛在对应提交内（遇到 `project.pbxproj` 冲突时可直接重新运行 `xcodegen generate` 解决）。
4. **遵守仓库既有质量红线**：
   - `Features/*/Model/` 下文件严禁 `import AppKit` / `SwiftUI`；
   - 改动本地化文案后运行 `node Scripts/check-localizations.js`；
   - 改动设置项后运行 `node Scripts/check-settings-search.js`；
   - 每次修改完成后至少运行对应模块的 `xcodebuild test`（见 [testing.md](testing.md)）。
5. **换新 Mac 或重装系统后**：按 [signing.md](signing.md) 重新生成 `Tinycast Self-Signed` 证书并导入登录钥匙串即可继续构建。
