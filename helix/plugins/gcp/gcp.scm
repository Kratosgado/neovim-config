;; gcp: a Google Cloud panel for Helix, driven by the gcloud CLI, in the style of gh-actions.
;;
;; A panel docked on the right (about 40% of the screen) shows the active project's enabled APIs,
;; API keys, service accounts (with their keys and project roles), OAuth clients and secrets, then
;; its resources (Cloud Run, Functions, Compute Engine, GKE, Cloud Storage, collapsed), and a
;; collapsed list of your projects. APIs can be searched, enabled and disabled; API keys created,
;; restricted, copied and deleted; service accounts created, disabled and deleted, given JSON keys
;; (written 0600, never opened) and project roles. Key strings and secret values only go to the
;; clipboard, never to the screen.
;;
;; The panel draws its own prompts and reads its own keys (ui.scm, keys.scm and render.scm
;; follow gh-actions and mini-files), so every key can be changed in keys.scm.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/gcp/gcp.scm")
;;
;; Command: :gcp-toggle. Everything else is a key inside the panel (? lists them).
;;
;; Options (all optional), with the defaults:
;;
;;   (gcp-configure! #:width-fraction 0.4)

(require "helix/editor.scm")
(require "helix/misc.scm")
(require "helix/components.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "model.scm")
(require "state.scm")
(require "actions.scm")
(require "render.scm")
(require "keys.scm")

(provide gcp-toggle
         gcp-configure!)

;;@doc
;; Change gcp options. All keywords are optional.
(define (gcp-configure! #:width-fraction [fraction (unbox *width-fraction*)])
  (set-box! *width-fraction* fraction))

;;; --- open / close ----------------------------------------------------------------------

(define (panel-open!)
  (unless (unbox *open?*)
    (set-box! *open?* #t)
    (set-box! *mode* 'tree)
    (when (null? (unbox *expanded*)) (set-box! *expanded* (default-expanded)))
    (set-clip! (desired-width (editor-width)))
    (push-component! (new-component! COMPONENT-NAME
                                     (box #f)
                                     render
                                     (hash "handle_event" handle-event
                                           "cursor" (lambda (_ _r) #f)
                                           "required_size" (lambda (_ size) size))))
    (refresh-all!))
  (set-box! *focused?* #t))

(define (panel-close!)
  (when (unbox *open?*)
    (set-box! *open?* #f)
    (set-box! *focused?* #f)
    (set-box! *mode* 'tree)
    (set-box! *input-text* "")
    (set-box! *input-spec* #f)
    (pop-last-component-by-name! COMPONENT-NAME)
    (set-clip! 0)))

(set-box! *on-close* panel-close!)

;; The width of the screen, for the first clip: the render keeps it right from then on.
(define (editor-width)
  (let ([a (editor-focused-buffer-area)])
    (if a (+ (area-width a) (unbox *clip*)) 120)))

;;@doc
;; Toggle the Google Cloud panel: open it, focus it, or close it when focused
(define (gcp-toggle)
  (cond
    [(not (unbox *open?*)) (panel-open!)]
    [(not (unbox *focused?*)) (set-box! *focused?* #t)]
    [else (panel-close!)])
  void)
