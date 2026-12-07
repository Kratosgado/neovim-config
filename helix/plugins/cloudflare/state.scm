;; state.scm: session state of the panel, shared by every file as boxes (Steel copies imported
;; values, so mutable state must live in boxes).
;; Part of cloudflare, see cloudflare.scm.

(provide COMPONENT-NAME
         *open?*
         *focused?*
         *width-fraction*
         *token-file*
         *account-id*
         *account*
         *token*
         *fatal*
         *data*
         *errors*
         *loaded*
         *expanded*
         *cursor*
         *scroll*
         *height*
         *mode*
         *pending*
         *loading*
         *message*
         *gen*
         *input-text*
         *input-caret*
         *input-spec*
         *filter*
         *confirm*
         *clip*
         *on-close*)

(define COMPONENT-NAME "cloudflare-panel")

(define *open?* (box #f))
(define *focused?* (box #f))
;; The panel takes this share of the screen width (like the docked right terminals).
(define *width-fraction* (box 0.4))
;; Where the API token is read from when CLOUDFLARE_API_TOKEN is not set. "~/" is your home.
(define *token-file* (box "~/.config/cloudflare/api-token"))
;; The account to open on (cf-configure! #:account-id, else CLOUDFLARE_ACCOUNT_ID, else the
;; first account the token can see).
(define *account-id* (box #f))
;; The active account: (hash 'id 'name ...) as parsed by model.scm, or #f.
(define *account* (box #f))
;; The token in use, from the verify endpoint: (hash 'id 'status 'expires 'kind), or #f.
(define *token* (box #f))
;; (cons kind message) when the API can't be used (no token, token rejected, no curl), else #f.
(define *fatal* (box #f))
;; section name -> list of parsed items, see model.scm. Also "kv-keys:ID" and "dns:ZONE" (the
;; children of one item), "wsettings:SCRIPT" and "pages-project:NAME" (one parsed config each)
;; and "perm-groups" (for creating tokens).
(define *data* (box (hash)))
;; section name -> error message; section name -> #t once loaded.
(define *errors* (box (hash)))
(define *loaded* (box (hash)))
;; Keys of the expanded tree nodes (see default-expanded in model.scm).
(define *expanded* (box '()))
(define *cursor* (box 0))
(define *scroll* (box 0))
(define *height* (box 20))
;; 'tree 'filter 'input 'confirm 'help
(define *mode* (box 'tree))
;; First key of a two-key mapping ("g").
(define *pending* (box #f))
;; Requests of the current refresh that haven't finished.
(define *loading* (box 0))
;; (cons level text): a line for the bottom row, level 'info or 'error.
(define *message* (box #f))
;; Bumped by every full refresh; a result that finishes under an older number is dropped.
(define *gen* (box 0))
;; The text of the bottom-row prompt (filter or input), and its caret.
(define *input-text* (box ""))
(define *input-caret* (box 0))
;; (hash 'label "..." 'secret? #f 'submit (lambda (text) ...)), asked in 'input mode.
(define *input-spec* (box #f))
;; The accepted filter of the tree.
(define *filter* (box ""))
;; (hash 'message "..." 'action thunk), asked in 'confirm mode.
(define *confirm* (box #f))
;; Columns the editor is clipped by.
(define *clip* (box 0))
;; Set by cloudflare.scm: closes the panel (keys.scm can't require it without a cycle).
(define *on-close* (box (lambda () void)))
