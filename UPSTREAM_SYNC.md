# 上游同步与发布方案

## 来源和分支

- 自有仓库：git@github.com:fashioncj/healthykit.git（origin）。
- 上游： https://github.com/megabyte0x/healthysync（upstream，只拉取，禁用推送）。
- 初始基线：`72cadcda356048296a86b7271d3fd5b9281e9d38`，标签 `upstream-baseline-2026-10-17`。
- 保留完整上游历史和 Apache-2.0 许可证；基线后的自有提交记录 HealthKit 和 CloudBase 定制。
- main：经过验证的自有版本。初始自有版本标签 `healthbridge-cloudbase-v0.1.0`。

## 主干同步和部署核对

保留官方提交历史。只在隔离分支将自有补丁 rebase 到官方 main，核对完整树后保留已发布历史，禁止强推。优先复用官方客户端、模型、协议、仓储和轨迹算法。共享 CloudBase 继续使用数据库网关，禁止将官方 Alembic 的全局权限迁移用于现有共享库。

设置 HEALTHSYNC_UPSTREAM_REF 为本次官方完整 SHA，执行 scripts/check_backend_release.sh。脚本会核对祖先关系及补丁范围。逐项审查差异，新功能要核对生产调用路径及存储行为。为 PostgreSQL 测试提供隔离的 initdb、pg_ctl 和 psycopg，并设置 TEST_CLOUDBASE_POSTGRES=1。分别记录已合并、已测试和已上线的功能。

## 每日检查官方上传兼容性

Codex 在临时克隆中比较官方 main、自有 main 和上次验证成功的生产版本。检查后端实现、依赖、上传路由、鉴权、请求及响应模型和 iOS 序列化代码。仅有界面、文档或网站变化时跳过发布。客户端协议单独变动时也要验证，按需适配后端。

优先保留上游实现，解决与本地扩展的冲突。先审查代码和工作流，再用合成数据运行 `sh scripts/check_backend_release.sh`。该检查同时覆盖旧版固定样本与候选 Swift 代码现场生成的请求。临时克隆用环境变量 BACKEND_PYTHON 和 CLOUD_PYTHON 指向各自解释器。

回归通过后再次确认双方分支未变化，正常快进推送自有 main。只发布已验证提交生成的白名单容器上下文，沿用线上配置。记录上一镜像，确认新版本承接全部流量，再验证健康、数据库就绪、上传鉴权和 MCP 权限。验证失败时恢复上一可用版本并复验。仅在验证成功后推进发布记录。推送成功而发布中断时，下次从待发布记录恢复，避免漏部署或重复部署。

涉及破坏性变更、数据库迁移、凭据或权限调整时停止自动发布并报告。禁止强推、上传本地私有文件或用真实健康记录做测试。自动任务依赖本机 Codex 运行、网络及有效授权。

## 合并前的兼容性要求

1. iOS 源码、工程和 iOS 测试直接采用上游 main，不再保留本地覆盖；历史原始模式与默认值遵循上游。
2. 验证上游实际 Swift v2 上传协议、时间、来源和血氧单位可被 CloudBase 存储适配层接收。
3. 复用上游 backend 的路由与汇总逻辑，保留 CloudBase/MCP 适配层。禁止对共享数据库执行全局权限迁移。数据库迁移仅追加、仅健康对象。
4. private/、环境文件、健康样本和密钥不能提交；测试使用合成数据。


## 人工检查

```sh
git fetch upstream
git log --oneline main..upstream/main
```

旧脚本 `scripts/sync_upstream.sh` 仅供手工生成候选分支，不会部署生产服务。

本地 main 更新前先确认工作区干净，再 `git pull --ff-only origin main`。不要使用 reset --hard 或强制推送覆盖本地改动。

回退应用代码通过 revert 提交；CloudBase 可切回已记录的旧镜像版本。数据库迁移先审查和备份，不能通过 Git 回退直接反向删表。初始部署镜像信息见 CLOUDBASE_DEPLOYMENT.md。

## IPA 命名约定

后续每次编译交付 IPA，文件名必须包含应用版本号和构建号，例如 `HealthBridge-1.0.0-build12-unsigned.ipa`。版本与构建号从编译产物 Info.plist 的 CFBundleShortVersionString、CFBundleVersion 读取，避免文件名与实际版本不一致。

## 2026-12-13 本地合并基线

本地 main 合并了自有仓库 4f5d23b 和 megabyte0x/healthysync 的 2661f05。回退分支为 baseline/pre-healthysync-4f5d23b。合并提交 5bb4f76 已推送到自有 main，对应云端版本 009。

上游负责 iOS、路由、协议和汇总。CloudBase 通过 AppDependencies 选择存储实现，并在个人服务中隔离上传和只读令牌。SQL 后端保留删除墓碑。重复批次的 received 在 SQL 中统计提交总数，在 CloudBase 中只统计新增记录，两端均允许重复确认。

本地回归测试分别运行，两个 Python 环境使用不同版本的 MCP 依赖。

```sh
.venv/bin/python -m pytest -q Tests/backend scripts/test_cloudflare_snapshot.py
private/mcp-venv/bin/python -m pytest -q cloudrun/health-sync-api
sh scripts/verify_swift.sh
python3 scripts/tiger_style_check.py
```

## 2026-12-13 PR #15 同步

自有 main 合入 proposal/cloudbase-mcp 的 f0d62e4，保留已执行的历史迁移和本地 Swift 发布测试。上游合入后继续按 Git 历史同步。若上游 squash 合并，按函数定义和迁移版本核对，禁止重放已登记的迁移。

先按文件名顺序应用 20261212000000 和 20261213000000 两条迁移，再更新容器。两种后端的 received 都统计本批提交的指标与运动总数，duplicates 是其中已有或被墓碑拦截的数量。旧批次重试不会覆盖后续修正。已丢失的历史修正需要客户端以新 export_id 重新上传。

CloudBase 的每日汇总与明细在同一条 SQL 语句的快照中生成。上游修改汇总规则时，同步核对 healthbridge_digest 与 backend/repository.py。数据库集成测试使用临时 PostgreSQL 集群，见 cloudrun/health-sync-api/README.md。
