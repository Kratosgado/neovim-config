# cloudflare

A Cloudflare panel for Helix, built like `gcp` and `gh-actions`. It calls the Cloudflare API
with `curl` and an API token (no wrangler), and docks on the right of the screen (about 40% of
the width).

```
 Cloudflare  Kratos Labs
 token active · expires in 30d  4 tokens · 2 workers · 2 zones
▾ API tokens 4
  ▾ ⚿ helix panel          this panel's token · expires in 30d · used 1h ago
      allow · account Kratos Labs
        ◇ Workers Scripts Read
      allow · account Kratos Labs › all zones
        ◇ DNS Read
  ▸ ! ci deploy                               expires in 2d · never used
  ▸ ○ old                                       disabled · used 16mo ago
▾ Workers 3
  ▾ λ api-gateway                                         2 environments
    ▸ λ top-level                      api-gateway · deployed 1d ago
    ▾ λ staging                api-gateway-staging · deployed 2h ago
        Settings
          compatibility date                              2024-05-01
          compatibility flags                          nodejs_compat
          observability                                           on
        Variables 1
          ≡ API_URL                        https://staging.example.com
        Secrets 1
          ⚿ DB_URL
        Bindings 1
          ⇄ CACHE                                           KV → ns1
  ▸ λ cron-job                                           deployed 2mo ago
▸ KV namespaces
▸ R2 buckets
▸ D1 databases
▾ Pages 1
  ▾ ✓ site                                         success · 3h ago
      Build settings
        production branch                                     main
        build command                                npm run build
    ▾ ◆ Production                           1 variable · 1 secret
        compatibility date                              2024-04-01
        Variables 1
          ≡ API_URL                            https://api.example.com
        Secrets 1
          ⚿ STRIPE_KEY
    ▸ ◆ Preview                             1 variable · 0 secrets
▸ Zones & DNS
▸ Tunnels
▸ Accounts
```

API tokens and Workers start expanded. The other sections load the first time you expand them.
A Worker's or Pages project's config, a namespace's keys and a zone's DNS records load each
time you expand the item.

## Environments

Every variable and secret belongs to one environment, and each prompt and confirmation names it
(for example `new variable on api-gateway · staging:`).

- **Workers:** a wrangler environment (`[env.staging]`) deploys as its own Worker, named
  `api-gateway-staging`. The panel groups those Workers under their service and labels each
  row with its environment. The Worker without a suffix is `top-level`. The service comes from
  wrangler's `cf:service=` / `cf:environment=` tags when the Worker has them. Otherwise
  `NAME-ENV` is grouped under `NAME` when a Worker called `NAME` exists.
- **Pages:** each project has a Production and a Preview environment, each with its own
  compatibility settings, variables, secrets and bindings.
- **Workers with Git builds and Previews:** an expanded Worker shows its environments, each
  with its own variables, secrets, bindings and **Build** (build/deploy commands and build
  variables and secrets):

  ```
  ▾ λ evite
    ▾ ◆ Production                 runtime settings, variables, secrets, bindings
        Build  owner/repo
          ▸ ⚙ branch prod          its Git trigger: branches, commands, build variables
    ▸ ◆ Previews base              what new Previews start from
    ▸ ◆ Preview · dev              branch dev · dev-evite.….workers.dev
  ```

  A **Preview** is what Workers Builds makes for a branch that isn't the production branch
  (`npx wrangler preview`). Each Preview has its own runtime variables and secrets, set on its
  latest deployment, and its own build settings. Changes to **Previews base** apply to Previews
  created afterwards. Build changes apply from the next build.
  - Builds data needs a user-owned token with Account › Workers Builds Configuration (Read to
    see, Edit to change). Without it, only the Build rows show the error.
  - Older Workers that use branch builds without Previews (`wrangler versions upload`) have a
    second trigger under Production. Their branches use the production runtime config.
  - The Preview endpoints (`/workers/workers/NAME/previews/...`) are the ones wrangler uses. They
    are not in Cloudflare's API reference yet.

## Changing config

- Worker variables, settings and secrets: changes go to the Worker's settings (variables,
  compatibility date and flags, observability, Logpush) or to its secrets. When a variable
  changes, every other binding is sent as `inherit`, so nothing else changes. Cloudflare saves
  each change as a new version of the Worker.
- Pages: variables and secrets per environment, the compatibility date and flags per
  environment, and the production branch, build command, output and root directories. Pages
  uses them from the next deployment, so the panel doesn't redeploy anything.
- Bindings, placement and usage model are read-only here (`w` opens the dashboard). Tokens that expire within 7 days are yellow, expired ones red, disabled ones gray.

When the token lacks a permission, only that section fails, and it names the permission to add
(for example "It needs Account › D1 › Read").

## The token

The panel reads `CLOUDFLARE_API_TOKEN`. When that is unset it reads the file
`~/.config/cloudflare/api-token`, which is useful when Helix starts from a launcher and not from
a shell. Keep that file private:

```sh
mkdir -p ~/.config/cloudflare
printf '%s' 'YOUR_TOKEN' > ~/.config/cloudflare/api-token
chmod 600 ~/.config/cloudflare/api-token
```

Create the token at <https://dash.cloudflare.com/profile/api-tokens> with the read permissions
of the sections you want: Account Settings, Workers Scripts, Workers KV Storage, Workers R2
Storage, D1, Cloudflare Pages, Cloudflare Tunnel, and Zone / DNS. Add Edit permissions for what
you want to change from the panel:

- User › API Tokens › Edit to list, create, roll, disable and delete tokens. This permission is
  powerful, because a token that can create tokens can give itself any permission.
- Account › Workers Scripts › Edit to change Worker variables, secrets and settings.
- Account › Cloudflare Pages › Edit to change Pages settings, variables and secrets.
- Account › Workers Builds Configuration › Edit to change build triggers and build variables
  (user-owned tokens only).
- Account › Workers KV Storage › Edit to delete KV keys.

Account-owned tokens work too. The panel uses the account's token endpoints for them.

The token reaches curl on its stdin, so it never shows up in a command line or in `ps`. Request
bodies, which can hold a secret value, are written to a file only you can read in
`$XDG_RUNTIME_DIR` and removed after the request.

The account is the one set with `cf-configure! #:account-id`, else `CLOUDFLARE_ACCOUNT_ID`, else
the first account the token can see. Switch accounts under Accounts; the choice lasts until
Helix quits.

## Opening it

`<space>oc` (`:cf-toggle`, bound in `init.scm`) opens the panel, focuses it, or closes it when
it is focused. Everything else is a key inside the panel.

## Keys in the panel

The panel reads every key itself, so each key can be changed in `keys.scm`. Press `?` in the
panel for the list.

| Key | Where | Action |
| --- | --- | --- |
| `j` `k` `C-d` `C-u` `gg` `G` | anywhere | move |
| `{` `}` | anywhere | previous / next section |
| `tab` `o` `ret` `l` | section, token, Worker, namespace, zone | expand or collapse |
| `h` | anywhere | collapse, or go to the parent |
| `r` | anywhere | refresh everything |
| `/` | anywhere | filter the rows (`esc` clears) |
| `d` | an item | open the JSON the API returned for it |
| `w` | anywhere | open the dashboard page |
| `y` / `Y` | an item | copy the name / the URL, record content or id |
| `a` | API tokens | create a token: a name, then permission names separated by commas |
| `R` | a token | roll it: the new value goes to the clipboard (asks) |
| `e` | a token | disable (asks) or enable it |
| `x` | a token | delete it (asks) |
| `a` | Variables / Secrets of a Worker or Pages environment | add a variable / a secret (secret values are masked) |
| `e` `ret` | a variable | change its value (a JSON variable stays JSON) |
| `e` `ret` | a secret | set a new value (masked) |
| `e` `ret` | a setting | change it; observability and Logpush switch on / off (asks) |
| `x` | a variable or secret | remove it (asks) |
| `v` `ret` | a KV key | copy its value |
| `x` | a KV key | delete it (asks) |
| `p` | anywhere | go to Accounts |
| `ret` `u` | an account | make it the active account |
| `esc` | anywhere | back to the editor (the panel stays) |
| `q` | anywhere | close |

Creating a token: permission names match the dashboard's names, in any case, such as
`Workers Scripts Write, DNS Read`. A partial name works when only one permission contains it.
Account permissions apply to the active account and zone permissions to all of its zones. Use
the dashboard (`w`) for user-level permissions, single zones, IP filters or an expiry date.

New token values and rolled values go only to the `+` register (the clipboard). Cloudflare shows
them once, so paste them somewhere safe. Worker secrets can't be read back through the API.

R2, D1, zones, DNS records and tunnels are read-only here.

## Options

```scheme
(cf-configure! #:width-fraction 0.4
               #:token-file "~/.config/cloudflare/api-token"
               #:account-id #f)
```

## Files

- `cloudflare.scm`: commands, open and close
- `model.scm`: requests, parsing, errors, request bodies, the tree (no Helix, tested headless)
- `actions.scm`: loading and the actions
- `api.scm`: curl on worker threads
- `render.scm`, `keys.scm`, `ui.scm`, `state.scm`, `json.scm`: drawing, keys, state, JSON

## Tests

```sh
plugins/cloudflare/tests/run.sh
```
