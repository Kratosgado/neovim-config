;; state.scm: session state of the panel, shared by every file as boxes (Steel copies imported
;; values, so mutable state must live in boxes).
;; Part of gcp, see gcp.scm.

(provide COMPONENT-NAME
         *open?*
         *focused?*
         *width-fraction*
         *project*
         *account*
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

(define COMPONENT-NAME "gcp-panel")

(define *open?* (box #f))
(define *focused?* (box #f))
;; The panel takes this share of the screen width (like the docked right terminals).
(define *width-fraction* (box 0.4))
;; The active gcloud project id and account, #f / "" until the first refresh.
(define *project* (box #f))
(define *account* (box ""))
;; (cons kind message) when gcloud can't be used (not installed, not logged in), else #f.
(define *fatal* (box #f))
;; section name -> list of parsed items, see model.scm. Also "iam" (the project policy),
;; "sa-keys:EMAIL" (keys of one account), "api-search" and "api-search-term".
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
;; (hash 'label "..." 'submit (lambda (text) ...)), asked in 'input mode.
(define *input-spec* (box #f))
;; The accepted filter of the tree.
(define *filter* (box ""))
;; (hash 'message "..." 'action thunk), asked in 'confirm mode.
(define *confirm* (box #f))
;; Columns the editor is clipped by.
(define *clip* (box 0))
;; Set by gcp.scm: closes the panel (keys.scm can't require it without a cycle).
(define *on-close* (box (lambda () void)))
