# Git Sync

A standalone Git repository mirroring tool. It syncs the current repository to another Git host, runs as a Docker Action or a plain container, and supports HTTPS and SSH authentication.

A typical use case is mirroring a GitHub repository to CNB from GitHub Actions, or pulling an external repository back on a schedule. Any combination of GitHub, GitLab, self-hosted Git servers, and other hosts works.

Maintained independently by `h1s97x` and released under the MIT License.

## Features

- HTTPS (recommended) and SSH authentication
- Push a specific branch or all branches
- Push tags
- Force push
- Configurable Git user information
- Custom Git servers and private repositories
- Git LFS support

## Sync Modes

Three modes are available via `sync_mode`:

| Mode | Behavior | Use case |
| --- | --- | --- |
| `push` (default) | Push branches and tags of the current repository to `target_url` | One-way mirroring |
| `rebase` | Clone the target, rebase source branches onto it, then force push, keeping target-only files | Both sides have host-specific config files |
| `pull` | Fetch from `target_url`, rebase locally, then push back to `origin` | Scheduled sync of an external repository |

See the parameter table below for all options.

## Using as a GitHub Action

The `action.yml` at the repository root defines a Docker Action. Replace the target repository URL in the examples with your own:

```yaml
# .github/workflows/git-sync.yml
name: Mirror Repository
on:
  push:
    branches: ['**']
    tags: ['**']
  workflow_dispatch:

concurrency:
  group: git-sync
  cancel-in-progress: false

jobs:
  sync:
    if: github.actor != 'git-sync-bot'   # avoid a loop with a reverse sync
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - uses: h1s97x/git-sync@v0.0.1
        with:
          target_url: https://git.example.com/<org>/<repo>.git
          auth_type: https
          username: <your-username>
          password: ${{ secrets.GIT_SYNC_TOKEN }}
          push_tags: 'true'
```

GitHub injects every `with:` key as `INPUT_*`; the entrypoint maps those to `PLUGIN_*` automatically, so the inputs below behave exactly like the parameter table. Branches created by `dependabot` additionally need [Dependabot Secrets](https://docs.github.com/en/code-security/dependabot/troubleshooting-dependabot/troubleshooting-dependabot-on-github-actions#accessing-secrets).

When no `branch` is given (`push` mode) and an `origin` remote exists, the entrypoint first fetches all remote branch refs and pushes with `refs/remotes/origin/*:refs/heads/*` plus `--prune`, so stale branches on the target are removed. Without an `origin` remote it falls back to pushing the local branches (`--all`). This behaves the same in GitHub Actions, CNB, and plain Docker. Failures when fetching remote branches or tags exit non-zero. The repository must have full history: shallow checkouts fail with a clear error, so use `fetch-depth: 0` and never pass `--depth` in `fetch_options`.

To publish on the Marketplace, push a version tag such as `v0.0.1` and check "Publish to GitHub Marketplace" when creating the Release. `action.yml` uses `image: Dockerfile`, which builds the image on every run; to speed this up, publish the image first and switch `image` to `docker://<registry>/<image>:<tag>`, keeping the image tag aligned with the action tag.

### Using the image in a CNB pipeline (plugin task)

The prebuilt image is published to Docker Hub, with image tags matching git tags 1:1:

```yaml
# .cnb.yml
main:
  push:
    - name: sync-to-github
      imports:
        - https://cnb.cool/<secret-repo>/-/blob/main/env.yml
      stages:
        - name: sync to github
          image: h1s97x/git-sync:v0.0.1
          settings:
            target_url: https://github.com/<user>/<repo>.git
            auth_type: https
            username: ${GITHUB_USERNAME}
            password: ${GITHUB_TOKEN}
            branch: main
            sync_mode: rebase
            push_tags: true
```

CNB converts each `settings` key to an upper-cased `PLUGIN_` variable before starting the container, so the keys map one to one onto the parameter table below. Variables declared in `env` / `imports` are only visible to the plugin when referenced explicitly here with `${VAR}`. The release chain lives in this repository's `.cnb.yml`: `push` and `tag_push` publish images, and `api_trigger` republishes a specific version on demand. Before publishing, it runs `tests/smoke.sh` plus syntax and CRLF checks, and aborts the release if they fail.

Behavioural differences from the upstream `tencentcom/git-sync`: **this image exits on invalid parameters** (`sync_mode` accepts only `push`/`rebase`/`pull`, `force` and `push_tags` accept only `true`/`false` (also `1`/`0`), and any other value fails) and fails loudly when every rebase fails instead of skipping silently. Upstream tests force pushing with `${PLUGIN_FORCE:+"--force"}`, which is "true when non-empty", so writing `force: false` upstream actually force pushes. This image fixes that semantics, but for portability between the two images it is still best to **omit the `force` key entirely** when a force push is not wanted.

### Scheduled pull

```yaml
name: Pull Mirror
on:
  schedule:
    - cron: "0 1 * * *"

concurrency:
  group: git-sync-pull
  cancel-in-progress: false

jobs:
  pull:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - uses: h1s97x/git-sync@v0.0.1
        with:
          target_url: https://git.example.com/<org>/<repo>.git
          auth_type: https
          username: <your-username>
          password: ${{ secrets.GIT_SYNC_TOKEN }}
          sync_mode: pull
          force: 'true' # rebase rewrites history; pushing back to origin usually needs a force push
```

`pull` mode pushes the fetched branches to `origin`, so the job needs `contents: write`. Configure syncing on one side only to avoid a loop. Since rebase rewrites history, force push is not enabled by default; using this mode usually requires setting `force: 'true'` explicitly to push back to `origin`. `pull` syncs branches that exist or are added on the target and does not delete branches on `origin` that were removed from the target; fetching prunes stale remote-tracking refs left by deleted target branches.

## Using with Docker in other CI systems or locally

```bash
docker build -t git-sync:local .
docker run --rm \
  -e PLUGIN_TARGET_URL="https://git.example.com/<org>/<repo>.git" \
  -e PLUGIN_AUTH_TYPE="https" \
  -e PLUGIN_USERNAME="<your-username>" \
  -e PLUGIN_PASSWORD="<your-access-token>" \
  -e PLUGIN_BRANCH="main" \
  -v $(pwd):$(pwd) \
  -w $(pwd) \
  git-sync:local
```

You can also publish the built image to your own registry and invoke it from any CI via `image:` or `docker run`. All options are passed as `PLUGIN_*` environment variables.

## Parameter Description

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| target_url | Yes | - | Target repository URL, HTTPS or SSH |
| auth_type | No | https | `https` or `ssh` |
| username | No* | - | Username for HTTPS auth (*required for HTTPS) |
| password | No* | - | Password or access token for HTTPS (*required for HTTPS) |
| ssh_key | No* | - | SSH private key content (*required for SSH) |
| branch | No | - | Push only this branch; when unset, mirror all branches and prune stale ones on the target |
| force | No | false | Force push, accepts `true` / `false` (also `1` / `0`; any other value fails; `rebase` always force pushes internally; `pull` rebases history and usually needs `force: 'true'`) |
| push_tags | No | false | Push tags |
| git_user | No | Git Sync | Git committer name |
| git_email | No | git-sync@users.noreply.github.com | Git committer email |
| git_host | No | - | Custom Git server host |
| sync_mode | No | push | `push` / `rebase` / `pull`; unknown values fail immediately |
| fetch_options | No | - | Extra options for `git fetch`; full history is required, do not use `--depth` (shallow repositories fail) |

## Security Recommendations

1. Use access tokens instead of real passwords
2. Keep secrets in your CI secret store (GitHub Secrets / Dependabot Secrets), never in repository config files or command lines. HTTPS credentials are never embedded in command-line URLs: pushes use `~/.git-credentials` (mode 600) inside the container, and `rebase` mode injects a target-URL-scoped `extraheader` through child-process environment variables when cloning the target
3. Keep SSH private keys restricted; `known_hosts` and credential files are created with mode 600 inside the container
4. Use a dedicated account with the minimum write permissions on the target repository
5. When syncing in both directions, use a dedicated account with `if:` filtering to avoid loops

## Common Issues

1. HTTPS authentication failure
   - Check the username/token and its permissions
   - Verify the target URL and that special characters in the token are handled

2. Push failure
   - Check write permissions on the target repository
   - Check the branch name and whether `branch` was set
   - Use `force: 'true'` only for non-fast-forward conflicts
   - If you see `shallow update not allowed` or a shallow-repository error, re-checkout with `fetch-depth: 0` and remove `--depth` from `fetch_options`

3. Custom Git server
   - Make sure `git_host` is set correctly
   - Verify the server's SSH fingerprint was added to `known_hosts`

4. Syncing branches created by dependabot[bot] fails
   - GitHub Actions does not expose regular Secrets to Dependabot-triggered workflows by default; configure [Dependabot Secrets](https://docs.github.com/en/code-security/dependabot/troubleshooting-dependabot/troubleshooting-dependabot-on-github-actions#accessing-secrets)

## License

[MIT License](LICENSE) — the original copyright notice is retained, with `h1s97x`'s copyright added as the maintainer.
