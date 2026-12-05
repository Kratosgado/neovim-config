;; state.scm: session state of the panel, shared by every file as boxes (Steel copies imported
;; values, so mutable state must live in boxes).
;; Part of gh-actions, see gh-actions.scm.

(provide COMPONENT-NAME
         *open?*
         *focused?*
         *width-fraction*
         *refresh-seconds*
         *root*
         *repo*
         *repo-url*
         *default-branch*
         *fatal*
         *workflows*
         *runs*
         *jobs*
         *secrets*
         *variables*
         *envs*
         *errors*
         *loaded*
         *expanded*
         *cursor*
         *jump*
         *scroll*
         *height*
         *mode*
         *pending*
         *loading*
         *message*
         *gen*
         *tick-pending?*
         *input-text*
         *input-caret*
         *input-spec*
         *filter*
         *confirm*
         *view*
         *clip*
         *on-close*)

(define COMPONENT-NAME "gh-actions-panel")

(define *open?* (box #f))
(define *focused?* (box #f))
;; The panel takes this share of the screen width (like the docked right terminals).
(define *width-fraction* (box 0.4))
;; Seconds between refreshes while a run is in progress.
(define *refresh-seconds* (box 5))
;; The directory gh runs in, #f until the first refresh.
(define *root* (box #f))
;; "owner/name", the repository's web URL and its default branch.
(define *repo* (box #f))
(define *repo-url* (box #f))
(define *default-branch* (box "main"))
;; (cons kind message) when gh can't be used here (not logged in, not a repo, no network), else #f.
(define *fatal* (box #f))
;; Parsed gh data, see model.scm.
(define *workflows* (box '()))
(define *runs* (box '()))
;; run id (string) -> jobs, filled when a run is expanded.
(define *jobs* (box (hash)))
(define *secrets* (box '()))
(define *variables* (box '()))
(define *envs* (box '()))
;; section name -> error message; section name -> #t once loaded.
(define *errors* (box (hash)))
(define *loaded* (box (hash)))
;; Keys of the expanded tree nodes (see default-expanded in model.scm).
(define *expanded* (box '()))
(define *cursor* (box 0))
;; Key of a row to put the cursor on once the data is loaded (set by :gh-actions-secrets and the like).
(define *jump* (box #f))
(define *scroll* (box 0))
(define *height* (box 20))
;; 'tree 'filter 'input 'confirm 'help 'view
(define *mode* (box 'tree))
;; First key of a two-key mapping ("g", "z").
(define *pending* (box #f))
;; Requests of the current refresh that haven't finished.
(define *loading* (box 0))
;; (cons level text): a line for the bottom row, level 'info or 'error.
(define *message* (box #f))
;; Bumped by every full refresh; a result that finishes under an older number is dropped.
(define *gen* (box 0))
;; Whether a timer for the next automatic refresh is scheduled.
(define *tick-pending?* (box #f))
;; The text of the bottom-row prompt (filter or input), edited with line-edit like mini-files'
;; prompts, and its caret.
(define *input-text* (box ""))
(define *input-caret* (box 0))
;; (hash 'label "..." 'secret? #f 'submit (lambda (text) ...)), asked in 'input mode.
(define *input-spec* (box #f))
;; The accepted filter of the tree.
(define *filter* (box ""))
;; (hash 'message "..." 'action thunk), asked in 'confirm mode.
(define *confirm* (box #f))
;; (cons title text) shown in 'view mode.
(define *view* (box #f))
;; Columns the editor is clipped by.
(define *clip* (box 0))
;; Set by gh-actions.scm: closes the panel (keys.scm can't require it without a cycle).
(define *on-close* (box (lambda () void)))
