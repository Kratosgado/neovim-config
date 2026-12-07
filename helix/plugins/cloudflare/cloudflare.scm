;; cloudflare: a Cloudflare panel for Helix, driven by the Cloudflare API with an API token, in
;; the style of gh-actions and gcp.
;;
;; A panel docked on the right (about 40% of the screen) shows your API tokens (with their
;; policies), Workers (grouped with their wrangler environments, each with its settings,
;; variables, secrets and bindings), KV namespaces (with their keys), R2 buckets, D1 databases,
;; Pages projects (build settings, then Production and Preview, each with its own variables and
;; secrets), zones (with their DNS records), tunnels and accounts. Tokens can be created, rolled,
;; disabled and deleted; Worker and Pages variables, secrets and settings changed; KV values
;; copied and deleted. Token and secret values never go to the screen.
;;
;; The token is read from CLOUDFLARE_API_TOKEN, else from ~/.config/cloudflare/api-token. Calls
;; go through curl (api.scm); wrangler is not used.
;;
;; Load it from init.scm:
;;
;;   (require "plugins/cloudflare/cloudflare.scm")
;;
;; Command: :cf-toggle. Everything else is a key inside the panel (? lists them).
;;
;; Options (all optional), with the defaults:
;;
;;   (cf-configure! #:width-fraction 0.4
;;                  #:token-file "~/.config/cloudflare/api-token"
;;                  #:account-id #f)   ; else CLOUDFLARE_ACCOUNT_ID, else the first account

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

(provide cf-toggle
         cf-configure!)

;;@doc
;; Change cloudflare options. All keywords are optional.
(define (cf-configure! #:width-fraction [fraction (unbox *width-fraction*)]
                       #:token-file [token-file (unbox *token-file*)]
                       #:account-id [account-id (unbox *account-id*)])
  (set-box! *width-fraction* fraction)
  (set-box! *token-file* token-file)
  (set-box! *account-id* account-id))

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
;; Toggle the Cloudflare panel: open it, focus it, or close it when focused
(define (cf-toggle)
  (cond
    [(not (unbox *open?*)) (panel-open!)]
    [(not (unbox *focused?*)) (set-box! *focused?* #t)]
    [else (panel-close!)])
  void)
