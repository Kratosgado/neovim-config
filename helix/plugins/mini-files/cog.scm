;;; cog.scm - Forge package manifest for mini-files.hx
;;;
;;;   forge pkg install --git https://github.com/Kratosgado/mini-files.hx
;;;
;;; then in init.scm: (require "mini-files/mini-files.scm")

(define package-name 'mini-files)
(define version "0.1.0")
(define dependencies
  '((#:name glyph #:git-url "https://github.com/Ra77a3l3-jar/glyph.hx.git")
    (#:name ui-utils.hx #:git-url "https://github.com/waddie/ui-utils.hx")))
