;; session.scm: closing the explorer, asking first when edits are pending.
;; Part of mini-files, see mini-files.scm.

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in helix.static. "helix/static.scm"))
(require-builtin steel/time)
(require "glyph/glyph.scm")
(require (only-in "ui-utils.hx/line-edit.scm"
                  line-insert
                  line-delete-back
                  line-delete-forward
                  line-delete-word-back
                  line-move-char
                  line-boundary))
(require "plugins/mini-files/model.scm")
(require "plugins/mini-files/state.scm")
(require "plugins/mini-files/ui.scm")
(require "plugins/mini-files/views.scm")
(require "plugins/mini-files/sync.scm")

(provide request-close!
         close!)

;;; --- open / close ------------------------------------------------------------------------

(define (request-close!)
  (if (any-modified?)
      (set-box! *mode* 'discard)
      (close!)))

(define (close!)
  (when (unbox *open?*)
    (for-each remember-cursor! (hash-values->list (unbox *views*)))
    (let ([dirs (filter dir-path? (unbox *branch*))])
      (for-each (lambda (p) (set-box! *history* (hash-insert (unbox *history*) p (cons (unbox *branch*) (unbox *depth*))))) dirs))
    (set-box! *open?* #f)
    (set-box! *views* (hash))
    (set-box! *preview-cache* (hash))
    (set-box! *highlight-cache* (hash))
    (set-box! *image-cache* (hash))
    (set-box! *undo* '())
    (set-box! *mode* 'normal)
    (set-box! *pending* #f)
    (pop-last-component-by-name! COMPONENT-NAME)))
