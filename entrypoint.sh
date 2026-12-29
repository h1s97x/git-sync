#!/bin/sh
# set -x
set -e

# GitHub Docker Action 把 with: 参数注入为 INPUT_*；
# CNB 流水线与直接 docker run 使用 PLUGIN_*。已有值优先，保持向后兼容。
: "${PLUGIN_TARGET_URL:=${INPUT_TARGET_URL:-}}"
: "${PLUGIN_AUTH_TYPE:=${INPUT_AUTH_TYPE:-}}"
: "${PLUGIN_USERNAME:=${INPUT_USERNAME:-}}"
: "${PLUGIN_PASSWORD:=${INPUT_PASSWORD:-}}"
: "${PLUGIN_SSH_KEY:=${INPUT_SSH_KEY:-}}"
: "${PLUGIN_BRANCH:=${INPUT_BRANCH:-}}"
: "${PLUGIN_FORCE:=${INPUT_FORCE:-}}"
: "${PLUGIN_PUSH_TAGS:=${INPUT_PUSH_TAGS:-}}"
: "${PLUGIN_GIT_USER:=${INPUT_GIT_USER:-}}"
: "${PLUGIN_GIT_EMAIL:=${INPUT_GIT_EMAIL:-}}"
: "${PLUGIN_GIT_HOST:=${INPUT_GIT_HOST:-}}"
: "${PLUGIN_SYNC_MODE:=${INPUT_SYNC_MODE:-}}"
: "${PLUGIN_FETCH_OPTIONS:=${INPUT_FETCH_OPTIONS:-}}"

# 检查必要的参数
if [ -z "$PLUGIN_TARGET_URL" ]; then
  echo "Error: TARGET_URL is required" >&2
  exit 1
fi

if [ -z "$PLUGIN_AUTH_TYPE" ]; then
  PLUGIN_AUTH_TYPE="https"
fi

if [ "$PLUGIN_AUTH_TYPE" = "https" ] && { [ -z "$PLUGIN_USERNAME" ] || [ -z "$PLUGIN_PASSWORD" ]; }; then
  echo "Error: USERNAME and PASSWORD are required for HTTPS auth" >&2
  exit 1
fi

SYNC_FAILED=0

urlencode() {
  printf '%s' "$1" | sed \
    -e 's/%/%25/g' \
    -e 's/ /%20/g' \
    -e 's/:/%3A/g' \
    -e 's#/#%2F#g' \
    -e 's/@/%40/g' \
    -e 's/?/%3F/g' \
    -e 's/#/%23/g' \
    -e 's/\[/%5B/g' \
    -e 's/\]/%5D/g' \
    -e 's/&/%26/g' \
    -e 's/+/%2B/g'
}

mark_failed() {
  SYNC_FAILED=1
  echo "Error: $*" >&2
}

# 未知模式直接失败，避免静默退化成 push；布尔值只接受 true/false
case "${PLUGIN_SYNC_MODE:-push}" in
  push|rebase|pull) ;;
  *)
    echo "Error: Invalid sync_mode '$PLUGIN_SYNC_MODE'. Must be 'push', 'rebase' or 'pull'"
    exit 1
    ;;
esac
PLUGIN_SYNC_MODE="${PLUGIN_SYNC_MODE:-push}"

case "${PLUGIN_FORCE:-false}" in
  true|1)     FORCE_FLAG="--force" ;;
  false|0|'') FORCE_FLAG="" ;;
  *)
    echo "Error: Invalid force '$PLUGIN_FORCE'. Must be 'true' or 'false'"
    exit 1
    ;;
esac

case "${PLUGIN_PUSH_TAGS:-false}" in
  true|1)     PLUGIN_PUSH_TAGS="true" ;;
  false|0|'') PLUGIN_PUSH_TAGS="false" ;;
  *)
    echo "Error: Invalid push_tags '$PLUGIN_PUSH_TAGS'. Must be 'true' or 'false'"
    exit 1
    ;;
esac

check_not_shallow() {
  if [ "$(git rev-parse --is-shallow-repository 2>/dev/null || echo false)" = "true" ]; then
    echo "Error: Repository is shallow; full history is required for mirroring. Use fetch-depth: 0 and do not pass --depth in fetch_options" >&2
    exit 1
  fi
}

# 浅仓库无法推送到远端（shallow update not allowed），在改动或联网前直接报错
check_not_shallow

setup_ssh() {
  echo "Creating .ssh directory..."
  # 确保 .ssh 目录存在
  mkdir -p $HOME/.ssh
  chmod 700 $HOME/.ssh

  # 如果提供了 SSH KEY，则配置它
  if [ ! -z "$PLUGIN_SSH_KEY" ]; then
    echo "Installing SSH key..."
    echo "$PLUGIN_SSH_KEY" > $HOME/.ssh/id_rsa
    chmod 600 $HOME/.ssh/id_rsa
  else
    echo "No SSH key provided!"
    exit 1
  fi

  echo "Adding known hosts..."
  if ssh-keyscan -H github.com >> $HOME/.ssh/known_hosts 2>/dev/null; then
    echo "Successfully added github.com to known_hosts"
  else
    echo "Warning: Failed to add github.com to known_hosts using ssh-keyscan"
  fi

  if ssh-keyscan -H gitlab.com >> $HOME/.ssh/known_hosts 2>/dev/null; then
    echo "Successfully added gitlab.com to known_hosts"
  else
    echo "Warning: Failed to add gitlab.com to known_hosts using ssh-keyscan"
  fi

  if ssh-keyscan -H cnb.cool >> $HOME/.ssh/known_hosts 2>/dev/null; then
    echo "Successfully added cnb.cool to known_hosts"
  else
    echo "Warning: Failed to add cnb.cool to known_hosts using ssh-keyscan"
  fi

  # 如果提供了自定义域名，也添加到 known_hosts
  if [ ! -z "$PLUGIN_GIT_HOST" ]; then
    echo "Adding custom git host: $PLUGIN_GIT_HOST"
    ssh-keyscan -H $PLUGIN_GIT_HOST >> $HOME/.ssh/known_hosts 2>/dev/null || echo "Failed to add $PLUGIN_GIT_HOST to known_hosts"
  fi
  chmod 600 $HOME/.ssh/known_hosts 2>/dev/null || true

  echo "SSH setup completed successfully"
}

setup_https() {
  # 从 URL 中提取域名
  DOMAIN=$(echo "$PLUGIN_TARGET_URL" | sed -E 's/https?:\/\///' | cut -d'/' -f1)
  USER_ENC=$(urlencode "$PLUGIN_USERNAME")
  PASS_ENC=$(urlencode "$PLUGIN_PASSWORD")
  git config --global credential.helper store
  echo "https://$USER_ENC:$PASS_ENC@$DOMAIN" > "$HOME/.git-credentials"
  chmod 600 "$HOME/.git-credentials"
}

# 配置 Git
echo "Configuring Git..."
git config --global user.name "${PLUGIN_GIT_USER:-Git Sync}"
git config --global user.email "${PLUGIN_GIT_EMAIL:-git-sync@users.noreply.github.com}"

# 确保 Git LFS 被正确初始化
echo "Initializing Git LFS..."
git lfs install

# 添加工作目录到安全目录列表
git config --global --add safe.directory "$(pwd)"


# 检查是否使用了 Git LFS
HAS_LFS_FILES=$(git lfs ls-files --all 2>/dev/null | wc -l || echo "0")
if [ "$HAS_LFS_FILES" -gt 0 ]; then
  # 输出 LFS 文件列表
  echo "Git LFS files found:" $HAS_LFS_FILES
else
  echo "No Git LFS files found, skipping LFS operations"
fi

# 根据认证类型设置
echo "Setting up authentication type: $PLUGIN_AUTH_TYPE"
case "$PLUGIN_AUTH_TYPE" in
"ssh")
  echo "Setting up SSH authentication..."
  setup_ssh
  echo "SSH setup completed"
  ;;
"https")
  setup_https
  echo "HTTPS setup completed"
  ;;
*)
  echo "Error: Invalid auth type. Must be 'ssh' or 'https'"
  exit 1
  ;;
esac

# 添加远程仓库
echo "Setting up target remote repository..."
git remote add target "$PLUGIN_TARGET_URL" || true
git remote set-url target "$PLUGIN_TARGET_URL" || true
echo "Remote repositories:"
git remote -v

# 全分支推送时补齐 origin 的远程引用，避免只推当前 checkout 的分支。
# 只要存在 origin 就走统一路径，不再区分 GitHub Actions / CNB。
PUSH_REFSPEC=""
if [ "$PLUGIN_SYNC_MODE" = "push" ] && [ -z "${PLUGIN_BRANCH:-}" ]; then
  if git remote get-url origin >/dev/null 2>&1; then
    echo "Fetching all branches from origin..."
    if ! git fetch origin --prune ${PLUGIN_FETCH_OPTIONS:-} '+refs/heads/*:refs/remotes/origin/*'; then
      echo "Error: Failed to fetch all branches from origin"
      exit 1
    fi
    check_not_shallow
    git update-ref -d --no-deref refs/remotes/origin/HEAD 2>/dev/null || true
    PUSH_REFSPEC="refs/remotes/origin/*:refs/heads/*"
  fi
fi

if [ "$PLUGIN_PUSH_TAGS" = "true" ]; then
  if git remote get-url origin >/dev/null 2>&1; then
    echo "Fetching tags from origin to ensure local tags are available..."
    if ! git fetch origin --tags --force ${PLUGIN_FETCH_OPTIONS:-}; then
      echo "Error: Failed to fetch tags from origin" >&2
      exit 1
    fi
    check_not_shallow
  else
    echo "No origin remote found, using local tags"
  fi
  echo "Local tags count: $(git tag -l | wc -l)"
fi

# 同步代码
if [ "$PLUGIN_SYNC_MODE" = "rebase" ]; then
  echo "Performing rebase sync with local staging..."

  # 保存当前目录
  SOURCE_DIR=$(pwd)
  SOURCE_GIT_DIR="$SOURCE_DIR/.git"

  # 添加源目录到安全目录列表
  git config --global --add safe.directory "$SOURCE_DIR"
  git config --global --add safe.directory "$SOURCE_GIT_DIR"

  # 创建临时目录作为工作区
  WORK_DIR=$(mktemp -d)
  echo "Created work directory: $WORK_DIR"

  # 创建临时裸仓库作为中转
  BARE_DIR=$(mktemp -d)
  echo "Created bare repository: $BARE_DIR"
  git init --bare "$BARE_DIR"

  cleanup_rebase() {
    cd "$SOURCE_DIR" 2>/dev/null || true
    rm -rf "$WORK_DIR" "$BARE_DIR"
  }
  trap cleanup_rebase EXIT HUP INT TERM

  # 设置目标仓库认证：凭据不拼进 URL 或命令行参数，只通过子进程环境变量
  # 注入作用域限定在目标仓库 URL 的 extraheader，避免出现在 ps/GIT_TRACE 中
  TARGET_USES_HTTP_AUTH=false
  TARGET_BASIC_AUTH=""
  case "$PLUGIN_TARGET_URL" in
  http://*|https://*)
    if [ "$PLUGIN_AUTH_TYPE" = "https" ] && [ -n "$PLUGIN_USERNAME" ] && [ -n "$PLUGIN_PASSWORD" ]; then
      TARGET_USES_HTTP_AUTH=true
      TARGET_BASIC_AUTH=$(printf '%s:%s' "$PLUGIN_USERNAME" "$PLUGIN_PASSWORD" | base64 | tr -d '\n')
    fi
    ;;
  esac

  target_git() {
    if [ "$TARGET_USES_HTTP_AUTH" = "true" ]; then
      GIT_CONFIG_COUNT=1 \
      GIT_CONFIG_KEY_0="http.${PLUGIN_TARGET_URL}.extraheader" \
      GIT_CONFIG_VALUE_0="AUTHORIZATION: basic ${TARGET_BASIC_AUTH}" \
      git "$@"
    else
      git "$@"
    fi
  }

  # 克隆目标仓库到工作区
  echo "Cloning target repo..."
  cd "$WORK_DIR"
  if ! target_git clone "$PLUGIN_TARGET_URL" .; then
    mark_failed "Failed to clone target repository"
    exit 1
  fi

  # 添加工作目录到安全目录
  git config --global --add safe.directory "$WORK_DIR"

  # 添加源仓库和裸仓库作为远程仓库
  git remote add source "$SOURCE_DIR"
  git remote add staging "$BARE_DIR"

  # 确保 Git 配置在工作目录中也生效
  git config user.name "${PLUGIN_GIT_USER:-Git Sync}"
  git config user.email "${PLUGIN_GIT_EMAIL:-git-sync@users.noreply.github.com}"

  # 获取源仓库的更新（包含 tag）
  if ! git fetch source --tags ${PLUGIN_FETCH_OPTIONS:-}; then
    mark_failed "Failed to fetch from source repository"
    exit 1
  fi

  # 获取源仓库分支（排除 HEAD 伪引用）
  BRANCHES=$(git for-each-ref --format='%(refname:short)' refs/remotes/source | sed 's|^source/||' | grep -v '^HEAD$' || true)

  # 检查是否有指定分支
  if [ ! -z "$PLUGIN_BRANCH" ]; then
    BRANCHES="$PLUGIN_BRANCH"
  fi

  # 在处理分支前添加一个变量跟踪成功的分支
  SUCCESSFUL_BRANCHES=""

  for branch in $BRANCHES; do
    echo "Processing branch: $branch"
    NEEDS_REBASE=true

    if git show-ref --verify --quiet "refs/heads/$branch"; then
      if ! git checkout "$branch"; then
        git rebase --abort 2>/dev/null || true
        mark_failed "Failed to checkout local branch $branch"
        continue
      fi
    else
      echo "Branch $branch not found on target, creating from source/$branch"
      if ! git checkout -b "$branch" "source/$branch"; then
        git rebase --abort 2>/dev/null || true
        mark_failed "Failed to create branch $branch from source/$branch"
        continue
      fi
      NEEDS_REBASE=false
    fi

    if [ "$NEEDS_REBASE" = "true" ]; then
      if ! git rebase "source/$branch"; then
        echo "Warning: Rebase failed for branch $branch, skipping" >&2
        git rebase --abort 2>/dev/null || true
        mark_failed "Rebase failed for branch $branch"
        continue
      fi
    fi

    if ! git push staging "$branch" --force; then
      mark_failed "Failed to push branch $branch to staging"
      continue
    fi
    SUCCESSFUL_BRANCHES="$SUCCESSFUL_BRANCHES $branch"
  done

  # 处理LFS文件
  if [ "$HAS_LFS_FILES" -gt 0 ]; then
    echo "Handling LFS objects..."
    if ! git lfs fetch source; then
      mark_failed "Failed to fetch LFS objects from source"
    fi
    if ! git lfs push staging --all; then
      mark_failed "Failed to push LFS objects to staging"
    fi
  fi

  # 处理标签
  if [ "$PLUGIN_PUSH_TAGS" = "true" ] && ! git push staging --tags --force; then
    mark_failed "Failed to push tags to staging"
  fi

  # 修改推送部分
  echo "Pushing all changes from staging to target repository"
  cd "$BARE_DIR"

  # 添加目标仓库作为远程仓库
  git remote add target "$PLUGIN_TARGET_URL"

  # 只有当有成功rebase的分支时才推送
  if [ -n "$SUCCESSFUL_BRANCHES" ]; then
    if [ -n "$PLUGIN_BRANCH" ]; then
      branch_was_successful=false
      for branch in $SUCCESSFUL_BRANCHES; do
        [ "$branch" = "$PLUGIN_BRANCH" ] && branch_was_successful=true
      done
      if [ "$branch_was_successful" = "true" ]; then
        if ! target_git push target "$PLUGIN_BRANCH" --force; then
          mark_failed "Failed to push branch $PLUGIN_BRANCH to target"
        fi
        if [ "$PLUGIN_PUSH_TAGS" = "true" ] && ! target_git push target --tags --force; then
          mark_failed "Failed to push tags to target"
        fi
      else
        mark_failed "Specified branch $PLUGIN_BRANCH was not successfully rebased, nothing to push"
      fi
    else
      for branch in $SUCCESSFUL_BRANCHES; do
        echo "Pushing successfully rebased branch: $branch"
        if ! target_git push target "$branch" --force; then
          mark_failed "Failed to push branch $branch to target"
        fi
      done

      if [ "$PLUGIN_PUSH_TAGS" = "true" ] && ! target_git push target --tags --force; then
        mark_failed "Failed to push tags to target"
      fi
    fi
  else
    mark_failed "No branches were successfully rebased"
  fi

  # 清理由 trap 完成；这里只恢复目录
  cd "$SOURCE_DIR"
  if [ "$SYNC_FAILED" -eq 0 ]; then
    echo "Rebase sync completed successfully"
  fi
elif [ "$PLUGIN_SYNC_MODE" = "pull" ]; then
  echo "Performing pull sync from remote repository..."
  
  # 获取远程仓库的最新信息
  echo "Fetching from target repository..."
  if ! git fetch target --prune ${PLUGIN_FETCH_OPTIONS:-}; then
    echo "Error: Failed to fetch from target repository"
    exit 1
  fi
  
  export GIT_LFS_SKIP_SMUDGE=1
  # 检查是否指定了特定分支
  if [ ! -z "$PLUGIN_BRANCH" ]; then
    echo "Processing specified branch: $PLUGIN_BRANCH"
    
    # 检查远程分支是否存在
    if ! git ls-remote --exit-code --heads target "refs/heads/$PLUGIN_BRANCH" >/dev/null 2>&1; then
      echo "Error: Branch $PLUGIN_BRANCH does not exist on remote repository"
      exit 1
    fi
    
    # 检查本地分支是否存在
    if git rev-parse --verify "$PLUGIN_BRANCH" >/dev/null 2>&1; then
      echo "Local branch $PLUGIN_BRANCH exists, switching to it..."
      git checkout "$PLUGIN_BRANCH"
    else
      echo "Creating and checking out new local branch $PLUGIN_BRANCH..."
      git checkout -b "$PLUGIN_BRANCH" "target/$PLUGIN_BRANCH"
    fi

    # 拉取并rebase远程分支
    echo "Pulling changes from target/$PLUGIN_BRANCH with rebase..."
    if ! git pull --rebase target "$PLUGIN_BRANCH"; then
      git rebase --abort 2>/dev/null || true
      mark_failed "Failed to pull changes from target/$PLUGIN_BRANCH; rebase aborted"
      exit 1
    fi

    if ! git lfs pull target; then
      mark_failed "Failed to pull LFS objects"
    fi

    # 推送到 origin
    echo "Pushing changes to origin/$PLUGIN_BRANCH..."
    if ! git push origin "$PLUGIN_BRANCH" $FORCE_FLAG; then
      mark_failed "Failed to push changes to origin/$PLUGIN_BRANCH"
    fi
    
  else
    echo "Processing all branches from remote repository..."
    
    # 获取所有远程分支
    REMOTE_BRANCHES=$(git for-each-ref --format='%(refname:lstrip=3)' refs/remotes/target | grep -vx 'HEAD' || true)
    
    if [ -z "$REMOTE_BRANCHES" ]; then
      echo "No remote branches found"
      exit 1
    fi
    
    # 记录当前分支
    CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
    
    # 处理每个远程分支
    for branch in $REMOTE_BRANCHES; do
      echo "Processing branch: $branch"
      
      # 检查本地分支是否存在
      if git rev-parse --verify "$branch" >/dev/null 2>&1; then
        echo "Local branch $branch exists, switching and pulling with rebase..."
        if ! git checkout "$branch"; then
          git rebase --abort 2>/dev/null || true
          mark_failed "Failed to checkout branch $branch"
          continue
        fi

        if ! git pull --rebase target "$branch"; then
          git rebase --abort 2>/dev/null || true
          mark_failed "Rebase failed for branch $branch, aborting rebase"
          continue
        fi

        if ! git lfs pull target; then
          mark_failed "Failed to pull LFS objects for branch $branch"
        fi
        # 推送到 origin
        echo "Pushing changes to origin/$branch..."
        if ! git push origin "$branch" $FORCE_FLAG; then
          mark_failed "Failed to push branch $branch to origin"
        fi
      else
        echo "Creating new local branch $branch from target/$branch..."
        if ! git checkout -b "$branch" "target/$branch"; then
          git rebase --abort 2>/dev/null || true
          mark_failed "Failed to create branch $branch from target/$branch"
          continue
        fi

        if ! git lfs pull target; then
          mark_failed "Failed to pull LFS objects for branch $branch"
        fi
        # 推送新分支到 origin
        echo "Pushing new branch $branch to origin..."
        if ! git push origin "$branch" $FORCE_FLAG; then
          mark_failed "Failed to push new branch $branch to origin"
        fi
      fi
    done
    
    # 回到原来的分支（如果它仍然存在）
    if git rev-parse --verify "$CURRENT_BRANCH" >/dev/null 2>&1; then
      echo "Returning to original branch: $CURRENT_BRANCH"
      git checkout "$CURRENT_BRANCH"
    fi
  fi
  
  # 处理标签（拉取并推送）
  if [ "$PLUGIN_PUSH_TAGS" = "true" ]; then
    echo "Fetching tags from target repository..."
    if ! git fetch target --tags ${PLUGIN_FETCH_OPTIONS:-}; then
      mark_failed "Failed to fetch tags from target"
    fi
    echo "Pushing tags to origin..."
    if ! git push origin --tags $FORCE_FLAG; then
      mark_failed "Failed to push tags to origin"
    fi
  fi

  if [ "$SYNC_FAILED" -eq 0 ]; then
    echo "Pull from target and push to origin completed successfully"
  fi
else
  # 推送前把 LFS 对象取到本地，否则 git lfs push 会因缺对象失败
  if [ "$HAS_LFS_FILES" -gt 0 ] && git remote get-url origin >/dev/null 2>&1; then
    echo "Fetching LFS objects from origin..."
    if ! git lfs fetch --all origin; then
      mark_failed "Failed to fetch LFS objects from origin"
    fi
  fi

  # 检查是否指定了特定分支
  if [ ! -z "$PLUGIN_BRANCH" ]; then
    echo "Checking if branch $PLUGIN_BRANCH exists locally..."
    SOURCE_REF="$PLUGIN_BRANCH"
    if ! git rev-parse --verify "$PLUGIN_BRANCH" >/dev/null 2>&1; then
      if git rev-parse --verify "refs/remotes/origin/$PLUGIN_BRANCH" >/dev/null 2>&1; then
        :
      else
        if git remote get-url origin >/dev/null 2>&1; then
          echo "Fetching branch $PLUGIN_BRANCH from origin..."
          if ! git fetch origin ${PLUGIN_FETCH_OPTIONS:-} "+refs/heads/$PLUGIN_BRANCH:refs/remotes/origin/$PLUGIN_BRANCH"; then
            echo "Error: Failed to fetch branch $PLUGIN_BRANCH from origin" >&2
            exit 1
          fi
          check_not_shallow
        fi
      fi
      if git rev-parse --verify "refs/remotes/origin/$PLUGIN_BRANCH" >/dev/null 2>&1; then
        SOURCE_REF="refs/remotes/origin/$PLUGIN_BRANCH:refs/heads/$PLUGIN_BRANCH"
      else
        echo "Error: Branch $PLUGIN_BRANCH does not exist locally or on origin"
        exit 1
      fi
    fi
    echo "Pushing specified branch: $PLUGIN_BRANCH"

    # 只在有 LFS 文件时推送 LFS 对象
    if [ "$HAS_LFS_FILES" -gt 0 ]; then
      echo "Pushing LFS objects for branch $PLUGIN_BRANCH..."
      if ! git lfs push target "$PLUGIN_BRANCH"; then
        mark_failed "Failed to push LFS objects for branch $PLUGIN_BRANCH"
      fi
    fi

    # 推送指定分支
    if ! git push target "$SOURCE_REF" $FORCE_FLAG; then
      echo "Error: Failed to push branch $PLUGIN_BRANCH"
      exit 1
    fi
  else
    echo "Pushing all branches"

    # 只在有 LFS 文件时推送 LFS 对象
    if [ "$HAS_LFS_FILES" -gt 0 ]; then
      echo "Pushing LFS objects..."
      if ! git lfs push target --all; then
        mark_failed "Failed to push LFS objects"
      fi
    fi

    if [ -n "$PUSH_REFSPEC" ]; then
      PUSH_TARGET="$PUSH_REFSPEC"
    else
      PUSH_TARGET="--all"
    fi
    if ! git push target --prune "$PUSH_TARGET" $FORCE_FLAG; then
      echo "Error: Failed to push all branches"
      exit 1
    fi
  fi

  if [ "$PLUGIN_PUSH_TAGS" = "true" ]; then
    echo "Pushing tags"
    if ! git push target --tags $FORCE_FLAG; then
      echo "Error: Failed to push tags"
      exit 1
    fi
  fi
fi

if [ "$SYNC_FAILED" -ne 0 ]; then
  echo "Error: sync completed with failures" >&2
  exit 1
fi
