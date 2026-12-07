# gcp

A Google Cloud panel for Helix, built like `gh-actions`. It runs on the `gcloud` CLI and docks
on the right of the screen (about 40% of the width).

The panel puts the console's "APIs & Services" and "Credentials" pages first, then the
project's resources:

```
 Google Cloud  my-proj
 dev@example.com  38 APIs · 3 keys (1 unrestricted) · 2 service accounts
▸ Projects
▾ Enabled APIs & services 38
    ✓ Cloud Run Admin API                     run.googleapis.com
    Search: trans 2
      + Cloud Translation API           translate.googleapis.com
▾ API keys 3
    ⚿ Maps (web)                     2 APIs · websites · 3d ago
    ! server key                         unrestricted · 1h ago
▾ Service accounts 2
  ▾ ◎ deployer@my-proj.iam.gserviceaccount.com       Deploy bot
      Keys 2
        ! 1a2b3c4d5e6f   created 4mo ago · older than 90d · never expires
        ⚿ 9f8e7d6c5b4a   created 1d ago · never expires
      Project roles 2
        ◇ roles/iam.serviceAccountUser
        ◇ roles/run.admin
  ▸ ○ old-bot@my-proj.iam.gserviceaccount.com          disabled
▾ OAuth clients
    gcloud can't list OAuth clients: w opens the Credentials page
▾ Secret Manager 1
    ◆ DB_PASSWORD                                        1d ago
▸ Cloud Run
▸ Cloud Functions
▸ Compute Engine
▸ Kubernetes Engine
▸ Cloud Storage
```

Warnings are yellow: an API key with no restriction (`!`), a service account key older than 90
days. Expired keys are red, disabled accounts and keys gray. A section loads the first time you
expand it, so the collapsed resource sections cost nothing until you open them. An account's
keys load each time you expand it; its roles come from the project's IAM policy.

When an API a section needs is off, the section says so and `ret` on that line enables it
(after asking).

## Requirements

- [`gcloud`](https://cloud.google.com/sdk/docs/install), logged in with `gcloud auth login`, and
  a project set with `gcloud config set project ID` (or pick one in the panel).
- Each section uses its own API: `serviceusage` (APIs), `apikeys` (API keys), `iam` (service
  accounts), `cloudresourcemanager` (roles, projects), `secretmanager`, `run`, `cloudfunctions`,
  `compute`, `container`, `storage`, and `logging` for logs. When one is off, only its section
  fails, and `ret` there enables it.
- The permissions to see or change each thing, for example `roles/serviceusage.serviceUsageAdmin`
  to enable APIs, `roles/serviceusage.apiKeysAdmin` for API keys, `roles/iam.serviceAccountAdmin`
  and `roles/iam.serviceAccountKeyAdmin` for accounts and keys, `roles/resourcemanager.projectIamAdmin`
  to grant roles. Without them the section or the action shows "Permission denied".
- Helix with Steel, and the `ui-utils.hx` cog (for the filter input, like gh-actions).

Without `gcloud` or without a login the panel says so and shows what to do, instead of failing.

## Opening it

`<space>og` (`:gcp-toggle`, bound in `init.scm`) opens the panel, focuses it, or closes it when
it is focused. Everything else is a key inside the panel.

## Keys in the panel

The panel reads every key itself, like gh-actions, so each key can be changed in `keys.scm`.
Press `?` in the panel for the list.

| Key | Where | Action |
| --- | --- | --- |
| `j` `k` `C-d` `C-u` `gg` `G` | anywhere | move |
| `{` `}` | anywhere | previous / next section |
| `tab` `o` `ret` `l` | section, service account | expand or collapse |
| `h` | anywhere | collapse, or go to the parent |
| `r` | anywhere | refresh everything |
| `/` | anywhere | filter by name (`esc` clears it) |
| `p` | anywhere | jump to the project list |
| `esc` | anywhere | back to the editor (the panel stays open) |
| `q` | anywhere | close the panel |
| `d` | any resource | describe it: `gcloud ... describe` as YAML in a buffer |
| `L` | API, service account | audit logs: calls to the API, calls made by the account |
| `L` | Cloud Run, Function, VM, GKE | application logs |
| `w` | anything | open the Cloud Console page |
| `y` | anything | copy the name (an account's email, a key id, a role) |
| `Y` | anything | copy the URL, IP or `gs://` address; for an account its IAM member `serviceAccount:…` |
| **APIs** | | |
| `a` | APIs | search the APIs you can enable (`name.googleapis.com` enables it directly) |
| `ret` | search result | enable it (asks) |
| `x` | enabled API | disable it (asks) |
| `x` | search line | dismiss the results |
| **API keys** | | |
| `a` | API keys | create a key (asks the name); new keys are unrestricted |
| `v` | key | copy the key string to the clipboard |
| `R` | key | set the APIs it may call (comma separated, `translate` means `translate.googleapis.com`) |
| `x` | key | delete it (asks; restorable for 30 days) |
| **Service accounts** | | |
| `a` | service accounts | create one: `ci-robot CI robot` is the id, then the display name |
| `e` | account | disable (asks) or enable it |
| `K` | account, its keys | create a JSON key file (asks the path) |
| `+` | account, its roles | grant a project role (`run.invoker` means `roles/run.invoker`) |
| `x` | account, key, role | delete the account or key, remove the role (asks) |
| **Other** | | |
| `v` | secret | copy its latest value to the clipboard (asks first) |
| `s` | VM | start, stop or resume it (asks first) |
| `ret` `u` | project | make it the active project (`gcloud config set project`) |

Describe output and logs are written under `$XDG_RUNTIME_DIR/hx-gcp/` and fetched again each
time.

### Project switching

`ret` on a project runs `gcloud config set project`. This changes the active project for every
terminal that uses the same gcloud configuration, the same as running the command yourself.

### Keys and secrets

- **Service account keys.** `K` writes the key with `gcloud iam service-accounts keys create`,
  by default to `~/.config/gcloud/keys/<account>-<project>.json`. The file is created with
  `umask 077` (mode 0600, new directories 0700), an existing file is never overwritten, and the
  panel never opens or shows the key. Keep it out of git, and prefer no key at all where
  workload identity or impersonation works.
- **API key strings.** `v` runs `gcloud services api-keys get-key-string` and puts the string
  in the `+` (system clipboard) register. It is not shown or written to a file.
- **Secret values.** `v` asks first, then runs `gcloud secrets versions access latest` and puts
  the value in the clipboard the same way.
- **Restrictions.** `gcloud services api-keys update` replaces a key's restrictions, so `R`
  passes the key's website, IP or app restriction and the methods of each API that stays back
  to gcloud with the new API list. gcloud refuses the change when the key had traffic in the
  last 7 days that the new restriction would block.
- **Roles.** `+` and `x` change bindings without a condition (`--condition=None`). Conditional
  bindings are shown but can only be changed in the console.

OAuth clients have no gcloud command, so that section only links to the Credentials page.

## Options

```scheme
(gcp-configure! #:width-fraction 0.4)   ; share of the screen
```

## Files

| File | Content |
| --- | --- |
| `gcp.scm` | commands, opening and closing the panel |
| `model.scm` | pure logic: JSON parsing, gcloud arguments, key age and restrictions, console URLs, the tree, error classification |
| `actions.scm` | loading with gcloud, the actions on rows |
| `gcloud.scm` | running gcloud on worker threads, writing key files safely |
| `render.scm`, `ui.scm` | drawing, the same conventions as gh-actions |
| `keys.scm`, `state.scm` | key handling, session state |
| `json.scm` | JSON reader (the same as gh-actions') |
| `tests/` | `tests/run.sh` runs the model tests against JSON fixtures |
