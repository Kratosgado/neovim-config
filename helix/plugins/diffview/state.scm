;; state.scm: session state of the file panel, shared by every file as boxes (Steel copies
;; imported values, so mutable state must live in boxes).
;; Part of diffview, see diffview.scm.

(provide COMPONENT-NAME
         *open?*
         *focused?*
         *width*
         *root*
         *branch*
         *entries*
         *collapsed*
         *cursor*
         *scroll*
         *height*
         *mode*
         *pending*
         *loading?*
         *message*
         *gen*
         *input-text*
         *input-caret*
         *filter*
         *confirm*
         *history*
         *history-path*
         *clip*
         *on-close*)

(define COMPONENT-NAME "diffview-files")

(define *open?* (box #f))
(define *focused?* (box #f))
(define *width* (box 40))
;; The repository's top level, #f until the first status finished.
(define *root* (box #f))
(define *branch* (box #f))
;; From parse-status.
(define *entries* (box '()))
;; Groups the user collapsed.
(define *collapsed* (box '()))
(define *cursor* (box 0))
(define *scroll* (box 0))
(define *height* (box 20))
;; 'files 'history 'filter 'commit 'confirm 'help
(define *mode* (box 'files))
;; First key of a two-key mapping ("g").
(define *pending* (box #f))
(define *loading?* (box #f))
;; (cons level text): a line for the bottom row, level 'info or 'error.
(define *message* (box #f))
;; Bumped by every git request; a result that finishes under an older number is dropped.
(define *gen* (box 0))
;; The text of the bottom-row prompt (filter or commit message), edited with line-edit like
;; mini-files' prompts, and its caret.
(define *input-text* (box ""))
(define *input-caret* (box 0))
;; The accepted filter of the file list: only paths containing it are shown.
(define *filter* (box ""))
;; (hash 'message "..." 'action thunk), asked in 'confirm mode.
(define *confirm* (box #f))
;; Commits of the file whose history is shown.
(define *history* (box '()))
(define *history-path* (box #f))
;; Columns the editor is clipped by.
(define *clip* (box 0))
;; Set by diffview.scm: closes the panel (keys.scm can't require it without a cycle).
(define *on-close* (box (lambda () void)))
