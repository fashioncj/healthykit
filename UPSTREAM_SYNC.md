# 上游同步与发布方案

## 来源和分支

- 自有仓库：git@github.com:fashioncj/healthykit.git（origin）。
- 上游： https://github.com/megabyte0x/healthysync（upstream，只拉取，禁用推送）。
- 初始基线：`72cadcda356048296a86b7271d3fd5b9281e9d38`，标签 `upstream-baseline-2026-10-17`。
- 保留完整上游历史和 Apache-2.0 许可证；基线后的自有提交记录 HealthKit 和 CloudBase 定制。
- main：经过验证的自有版本。初始自有版本标签 `healthbridge-cloudbase-v0.1.0`。
- sync/official-backend-<完整上游SHA>：每日任务在临时克隆中将最新 upstream/main 合并到 origin/main 后建立的候选分支；不强制推送，不覆盖 main。

## 每天北京时间 09:00

Apple Health 每日上游同步任务执行 `scripts/sync_upstream.sh`，检查上游。已有候选分支时不重复创建。没有变化时保持安静；有新变化、冲突、测试失败或访问失败时报告。
脚本只同步 Git 代码；不会访问健康数据或部署 CloudBase。运行需要本机 Codex 可运行、网络及 GitHub SSH 可用。

候选分支创建后，由 Codex 检查上游差异，并运行 CloudBase API 测试、原 Python 后端测试、Swift 序列化验证及 Xcode 无签名构建。合并冲突或任何验证失败都停止，保留 main 和线上版本。

## 合并前的兼容性要求

1. iOS 源码、工程和 iOS 测试直接采用上游 main，不再保留本地覆盖；历史原始模式与默认值遵循上游。
2. 验证上游实际 Swift v2 上传协议、时间、来源和血氧单位可被CloudBase 存储适配层接收。
3. 复用上游 backend 的路由与汇总逻辑，保留 CloudBase/MCP 适配层。禁止对共享数据库执行全局权限迁移。数据库迁移仅追加、仅健康对象。
4. private/、环境文件、健康样本和密钥不能提交；测试使用合成数据。


有可用更新时报告候选分支、上游提交、功能/修复、兼容性及测试结果；确认采用后才合并 main 和发布。代码同步不等于 iOS 更新，iOS 仍需重新编译安装。

## 人工操作

```sh
git fetch upstream
git log --oneline main..upstream/main
SYNC_BASE_REF=origin/main SYNC_BRANCH_PREFIX=sync/official-backend sh scripts/sync_upstream.sh
```

本地 main 更新前先确认工作区干净，再 `git pull --ff-only origin main`。不要使用 reset --hard 或强制推送覆盖本地改动。

回退应用代码通过 revert 提交；CloudBase 可切回已记录的旧镜像版本。数据库迁移先审查和备份，不能通过 Git 回退直接反向删表。初始部署镜像信息见 CLOUDBASE_DEPLOYMENT.md。

## IPA 命名约定

后续每次编译交付 IPA，文件名必须包含应用版本号和构建号，例如 `HealthBridge-1.0.0-build12-unsigned.ipa`。版本与构建号从编译产物 Info.plist 的 CFBundleShortVersionString、CFBundleVersion 读取，避免文件名与实际版本不一致。

## 2026-12-13 本地合并基线

本地 main 合并了自有仓库 4f5d23b 和 megabyte0x/healthysync 的 2661f05。回退分支为 baseline/pre-healthysync-4f5d23b。远端 main 和生产服务独立更新。在本地合并提交进入 origin/main 之前，定时任务仍会基于旧代码检查上游。

上游负责 iOS、路由、协议和汇总。CloudBase 通过 AppDependencies 选择存储实现，并在个人服务中隔离上传和只读令牌。SQL 后端保留删除墓碑。重复批次的 received 在 SQL 中统计提交总数，在 CloudBase 中只统计新增记录，两端均允许重复确认。

本地回归测试分别运行，两个 Python 环境使用不同版本的 MCP 依赖。

```sh
.venv/bin/python -m pytest -q Tests/backend scripts/test_cloudflare_snapshot.py
private/mcp-venv/bin/python -m pytest -q cloudrun/health-sync-api
sh scripts/verify_swift.sh
python3 scripts/tiger_style_check.py
```
