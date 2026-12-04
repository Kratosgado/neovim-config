;; preview.scm: file previews: syntax-highlighted text through Helix's Markdown widget, images.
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
(require "plugins/mini-files/session.scm")
(require "plugins/mini-files/navigation.scm")
(require "plugins/mini-files/editing.scm")
(require "plugins/mini-files/search.scm")
(require "plugins/mini-files/image.scm")

(provide read-preview
         search-style
         FENCE-BY-EXTENSION
         FENCE-BY-NAME
         fence-language
         non-text?
         fenced
         longest-run
         highlighted-preview
         draw-file-column!)

(define (read-preview path n)
  (or (hash-try-get (unbox *preview-cache*) path)
      (let ([lines (with-handler
                    (lambda (_) (list "-Non-text file-"))
                    (let ([p (open-input-file path)])
                      (let loop ([acc '()] [i 0])
                        (if (>= i n)
                            (begin
                              (close-input-port p)
                              (reverse acc))
                            (let ([l (read-line-from-port p)])
                              (cond
                                [(eof-object? l)
                                 (close-input-port p)
                                 (reverse acc)]
                                [(string-contains? l (string (integer->char 0)))
                                 (close-input-port p)
                                 (list "-Non-text file-")]
                                [else
                                 (loop (cons (string-replace (trim-end-matches (trim-end-matches l "\n") "\r") "\t" "  ") acc)
                                       (+ i 1))]))))))])
        (set-box! *preview-cache* (hash-insert (unbox *preview-cache*) path lines))
        lines)))

;;; --- previews ---------------------------------------------------------------------------

(define (search-style) (scope "ui.selection.primary"))

(define FENCE-BY-EXTENSION
  (hash "h" "c" "hpp" "cpp" "hh" "cpp" "cc" "cpp" "cxx" "cpp" "mjs" "javascript" "cjs" "javascript"
        "mts" "typescript" "cts" "typescript" "yml" "yaml" "sh" "bash" "zsh" "bash" "kt" "kotlin" "kts" "kotlin"
        "rb" "ruby" "exs" "elixir" "scm" "scheme" "rkt" "scheme" "md" "markdown" "hs" "haskell" "ml" "ocaml"
        "cs" "c-sharp" "tf" "hcl" "conf" "ini" "env" "env"))

(define FENCE-BY-NAME
  (hash "Makefile" "make" "makefile" "make" "Dockerfile" "dockerfile" "justfile" "just" "Justfile" "just"
        "CMakeLists.txt" "cmake" ".bashrc" "bash" ".zshrc" "bash" ".gitignore" "git-ignore" "PKGBUILD" "bash"))

(define (fence-language path)
  (let ([name (path-basename path)]
        [ext (extension path)])
    (or (hash-try-get FENCE-BY-NAME name)
        (and ext (or (hash-try-get FENCE-BY-EXTENSION ext) ext))
        (let ([first (let ([ls (read-preview path 1)]) (and (pair? ls) (car ls)))])
          ;; #!/usr/bin/env python3 -> python3; Helix's regexes accept most interpreter names
          (and first
               (starts-with? first "#!")
               (let* ([words (filter (lambda (w) (not (equal? w ""))) (split-many (substring first 2 (string-length first)) " "))]
                      [prog (and (pair? words) (path-basename (if (and (equal? (path-basename (car words)) "env") (pair? (cdr words))) (cadr words) (car words))))])
                 prog)))
        "")))

(define (non-text? lines) (and (pair? lines) (equal? (car lines) "-Non-text file-")))

;; Lines wrapped in a fence longer than any backtick run in them, so they can't close it.
(define (fenced lines language)
  (let* ([longest (apply max (cons 2 (map (lambda (l) (longest-run l #\`)) lines)))]
         [fence (make-string (+ longest 1) #\`)])
    (string-append fence language "\n" (string-join lines "\n") "\n" fence "\n")))

(define (longest-run s ch)
  (let loop ([cs (string->list s)] [run 0] [best 0])
    (cond
      [(null? cs) (max run best)]
      [(equal? (car cs) ch) (loop (cdr cs) (+ run 1) best)]
      [else (loop (cdr cs) 0 (max run best))])))

;; Helix's own Markdown widget highlights fenced code with the theme and the language's
;; tree-sitter grammar. Lines are cut to the column width first so nothing wraps.
(define (highlighted-preview path lines w)
  (let ([key (cons path w)])
    (or (hash-try-get (unbox *highlight-cache*) key)
        (let ([md (markdown-component (fenced (map (lambda (l) (fit-right l w)) lines) (fence-language path)))])
          (set-box! *highlight-cache* (hash-insert (unbox *highlight-cache*) key md))
          md))))

(define (draw-file-column! buffer x y w path title)
  (if (image? path)
      (draw-image-column! buffer x y w path title)
      (let* ([lines (if (path-exists? path) (read-preview path (max-lines)) '())]
             [height (clamp (length lines) 1 (max-lines))]
             [text-st (scope "ui.text")])
        (draw-box! buffer x y (+ w 2) (+ height 2) title (scope "ui.text.inactive") (popup-style))
        (if (or (null? lines) (non-text? lines))
            (let loop ([ls lines] [i 0])
              (when (and (pair? ls) (< i height))
                (frame-set-string! buffer (+ x 1) (+ y 1 i) (fit-right (car ls) w) text-st)
                (loop (cdr ls) (+ i 1))))
            ;; The widget insets its text by one cell, which lands it inside the border.
            (render-native-component (highlighted-preview path lines w) (area x y (+ w 2) (+ height 2)) buffer)))))
