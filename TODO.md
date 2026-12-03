# TODO

> 记录 `v0.0.1` 之后的待办事项。`v0.0.1` 已作为 Pre-release 发布，仍需真机端到端验证。

## 上线前必做

- [ ] **Marketplace 上架**：在 GitHub 的 Release 编辑页勾选 "Publish to GitHub Marketplace"（Release API 不支持该选项）。等功能验证完成再发正式版。
- [ ] **配置 GitHub Secret**：在仓库 Settings → Secrets 添加 `GIT_SYNC_TOKEN`（对目标仓库有写权限），供真实 workflow 使用。
- [ ] **真机端到端验证**：跑一次实际 GitHub Actions workflow，逐项确认
  - `image: Dockerfile` 在 runner 上能正常构建并启动；
  - HTTPS 认证与 `target_url` 推送成功（含令牌含特殊字符的情况）；
  - Git LFS 对象的同步行为；
  - 全分支 refspec（`refs/remotes/origin/*:refs/heads/*`）在真实 `actions/checkout` 下生效；
  - `rebase` / `pull` 模式（已有离线冒烟测试，仍需真机验证）。

## 工程化

- [x] 增加不依赖 Secret 的自检 workflow：已有 `sh -n`、CRLF 检查和 `tests/smoke.sh` 离线冒烟测试。
      YAML 结构校验与容器构建冒烟测试仍待补。
- [ ] 引入 `shellcheck` 到 CI，清理现有告警。
- [ ] 补一次 `action.yml` 的完整 YAML 解析验证（本地环境没有 YAML 解析器，此前只做过文本结构检查）。
- [x] 基础镜像升级到 Alpine 3.22 并固定多架构 manifest digest。
- [ ] 评估非 root 运行与多架构镜像发布（当前仍以 root 运行、只发布 amd64）。

## 版本演进

- [ ] 0.x 阶段保持精确版本引用（`@v0.0.1`），不建浮动 `v0` / `v1` tag；稳定到 `1.0.0` 后再考虑浮动的 `v1`。
- [ ] 每次发版同步更新 4 处 `uses:` 示例与 2 处发布说明中的版本号（中英文 README）。
- [x] 若发布预构建镜像以替代 `image: Dockerfile`，需保持镜像 tag 与 action tag 一致。
      发布链在本仓 `.cnb.yml`；历史 tag / Release / 镜像已全部清空，待稳定后统一发布 `v0.0.1`。
- [ ] **CNB 侧端到端验证**：在测试仓用 `image: h1s97x/git-sync:v0.0.1` 分别跑
      `push` / `rebase` / `pull` 三种模式，确认 `settings` → `PLUGIN_*` 通道与参数校验行为一致。
- [x] **GitHub 侧已对齐**：`main` 已 force push 并推进到 `84e4778`，旧 `v0.0.1` tag/Release 已删除，
      README 的 `uses:` 示例继续指向 `v0.0.1`，等正式发布时直接打该 tag。

## 平台约束（排查记录）

- 本仓在 CNB 上是 `cnb/plugins/tencentcom/git-sync` 的 fork。按官方「触发规则」，
  **fork 后的仓库默认不执行 Git 操作事件流水线**（`push` / `tag_push` / 定时任务 / Issue），
  需在「设置 → 云原生构建 → 允许自动触发」勾选后才生效；该开关 API 读不到。
  绕过方式：`api_trigger` 不属于 Git 操作事件，已在 `.cnb.yml` 挂同一发布任务，
  `cnb build start-build --event api_trigger --env IMAGE_VERSION=vX.Y.Z` 可随时补发。
  同一现象也解释了 `h1s97x/peg`（fork 自 `Anyexyz/Tools/peg`）为何从未产生 push 构建。

## 运维

- [ ] 确认 GitHub PAT 与 CNB 临时令牌已全部撤销。
- [ ] 全局 `credential.helper` 仍指向已删除的凭据文件，本地后续推送需重新配置 PAT / SSH。
