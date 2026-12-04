;; image.scm: image previews. With a sixel terminal (foot, or tmux with sixel enabled for the
;; client) images are drawn at full resolution; elsewhere with half-block characters.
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

(provide IMAGE-EXTENSIONS
         image?
         hex-byte
         parse-pixel
         parse-pixels
         image-job
         image-rows
         rgb
         *magick*
         magick?
         which
         *graphics*
         *image-backend*
         *cell-size*
         *sixel-request*
         *sixel-shown*
         *sixel-counter*
         capture-output
         getenv*
         numbers
         detect-graphics!
         graphics
         sixel-dir
         sixel-job
         ceil-div
         sixel-entry
         draw-sixel-image!
         draw-image-column!
         sixel-before-render!
         sixel-after-render!
         emit-sixel!
         draw-block-image!)

(define IMAGE-EXTENSIONS '("png" "jpg" "jpeg" "gif" "webp" "bmp" "tif" "tiff" "ico" "avif" "heic" "svg" "jxl" "qoi"))
(define (image? path) (and (member (extension path) IMAGE-EXTENSIONS) #t))

;;; --- image previews ---------------------------------------------------------------------

;; Images are drawn with half blocks: each cell shows two pixels, the top one as the "▀"
;; foreground and the bottom one as the background. ImageMagick scales the image to fit and
;; prints its pixels as text; that runs on a worker thread and the preview redraws when done.

;; "#RRGGBBAA" at the end of a `txt:` pixel line -> (r g b) or #f when mostly transparent.
(define (hex-byte s i) (string->number (substring s i (+ i 2)) 16))

(define (parse-pixel line)
  (let ([at (let loop ([i (- (string-length line) 1)])
              (cond
                [(< i 0) #f]
                [(equal? (string-ref line i) #\#) i]
                [else (loop (- i 1))]))])
    (and at
         (>= (string-length line) (+ at 9))
         (let ([a (hex-byte line (+ at 7))])
           (and a (>= a 128) (list (hex-byte line (+ at 1)) (hex-byte line (+ at 3)) (hex-byte line (+ at 5))))))))

;; `txt:` output -> list of pixel rows (each a list of (r g b) or #f).
(define (parse-pixels text)
  (let* ([lines (filter (lambda (l) (and (not (equal? l "")) (not (starts-with? l "#")))) (split-many text "\n"))]
         [rows (hash)])
    (for-each (lambda (l)
                (let* ([colon (let loop ([i 0]) (if (equal? (string-ref l i) #\:) i (loop (+ i 1))))]
                       [xy (split-many (substring l 0 colon) ",")]
                       [y (string->number (cadr xy))])
                  (set! rows (hash-insert rows y (cons (parse-pixel l) (or (hash-try-get rows y) '()))))))
              lines)
    (let loop ([y 0] [acc '()])
      (if (hash-contains? rows y)
          (loop (+ y 1) (cons (reverse (hash-ref rows y)) acc))
          (reverse acc)))))

(define (image-job path w h)
  (with-handler
   (lambda (_) 'failed)
   (let* ([c (command "sh"
                      (list "-c"
                            "exec magick \"$1[0]\" -auto-orient -resize \"$2\" -alpha on -depth 8 txt:- 2>/dev/null </dev/null"
                            "sh"
                            path
                            (string-append (number->string w) "x" (number->string (* 2 h)))))]
          [child (Ok->value (spawn-process (with-stdout-piped c)))]
          [out (read-port-to-string (child-stdout child))]
          [_ (wait child)]
          [rows (parse-pixels out)])
     (if (null? rows) 'failed rows))))

(define (image-rows path w h)
  (let* ([key (list path w h)]
         [cached (hash-try-get (unbox *image-cache*) key)])
    (or cached
        (begin
          (set-box! *image-cache* (hash-insert (unbox *image-cache*) key 'loading))
          (spawn-native-thread
           (lambda ()
             (let ([rows (image-job path w h)])
               (hx.with-context
                (lambda ()
                  (when (eq? (hash-try-get (unbox *image-cache*) key) 'loading)
                    (set-box! *image-cache* (hash-insert (unbox *image-cache*) key rows))
                    (helix.redraw)))))))
          'loading))))

(define (rgb c) (Color/rgb (list-ref c 0) (list-ref c 1) (list-ref c 2)))

(define (draw-block-image! buffer x y w path title)
  (let* ([max-h (max-lines)]
         [rows (if (magick?) (image-rows path w max-h) 'failed)]
         [message (cond
                    [(eq? rows 'loading) "loading…"]
                    [(eq? rows 'failed) (if (magick?) "-Can't read image-" "-Install ImageMagick for image previews-")]
                    [else #f])]
         [cells (if message 1 (quotient (+ (length rows) 1) 2))]
         [height (clamp cells 1 max-h)])
    (draw-box! buffer x y (+ w 2) (+ height 2) title (scope "ui.text.inactive") (popup-style))
    (if message
        (frame-set-string! buffer (+ x 1) (+ y 1) (fit-right message w) (scope "ui.text.inactive"))
        (let loop ([rs rows] [row 0])
          (when (and (pair? rs) (< row height))
            (let ([top (car rs)]
                  [bottom (if (pair? (cdr rs)) (cadr rs) '())])
              (let cell ([ts top] [bs bottom] [col 0])
                (when (and (pair? ts) (< col w))
                  (let ([t (car ts)]
                        [b (and (pair? bs) (car bs))])
                    (cond
                      [(and t b) (frame-set-string! buffer (+ x 1 col) (+ y 1 row) "▀" (style-bg (style-fg (style) (rgb t)) (rgb b)))]
                      [t (frame-set-string! buffer (+ x 1 col) (+ y 1 row) "▀" (style-fg (style) (rgb t)))]
                      [b (frame-set-string! buffer (+ x 1 col) (+ y 1 row) "▄" (style-fg (style) (rgb b)))]
                      [else void])
                    (cell (cdr ts) (if (pair? bs) (cdr bs) '()) (+ col 1)))))
              (loop (if (pair? (cdr rs)) (cddr rs) '()) (+ row 1))))))))

(define *magick* (box 'unknown))
(define (magick?)
  (when (eq? (unbox *magick*) 'unknown) (set-box! *magick* (which "magick")))
  (unbox *magick*))

(define (which program)
  (with-handler (lambda (_) #f)
                (let ([r (wait (Ok->value (spawn-process (command "sh" (list "-c" "command -v \"$1\" >/dev/null" "sh" program)))))])
                  (and (Ok? r) (equal? (Ok->value r) 0)))))

;;; --- sixel ------------------------------------------------------------------------------

;; Sixel images are written to the terminal after Helix has drawn the frame, over cells the
;; preview leaves blank. Helix only rewrites cells that change, so the image stays until the
;; preview changes; then the blank cells are drawn with the hidden attribute flipped, which
;; makes Helix rewrite them and the terminal drops the old image.

(define *graphics* (box 'unknown)) ; 'sixel | 'blocks, detected on first use
(define *image-backend* (box 'auto)) ; 'auto | 'sixel | 'blocks, set by mini-files-configure!
(define *cell-size* (box (cons 10 20))) ; terminal cell size in pixels
(define *sixel-request* (box #f)) ; what this frame wants shown: (list file col row key)
(define *sixel-shown* (box #f)) ; (list file col row key signature flip) on screen now
(define *sixel-counter* (box 0))

;; stdout of a command, or #f.
(define (capture-output program args)
  (with-handler
   (lambda (_) #f)
   (let* ([child (Ok->value (spawn-process (with-stdout-piped (command "sh" (append (list "-c" "exec \"$@\" 2>/dev/null </dev/null" "sh" program) args)))))]
          [out (read-port-to-string (child-stdout child))]
          [r (wait child)])
     (and (Ok? r) (equal? (Ok->value r) 0) out))))

(define (getenv* name)
  (let ([v (with-handler (lambda (_) #f) (env-var name))])
    (and (string? v) (not (equal? v "")) v)))

(define (numbers s)
  (filter (lambda (n) n) (map string->number (filter (lambda (w) (not (equal? w ""))) (split-many (trim s) " ")))))

;; tmux: the client's features say whether it passes sixel on, and it knows the cell size.
;; Outside tmux: foot does sixel; the cell size comes from the tty's pixel size.
(define (detect-graphics!)
  (let ([choice (unbox *image-backend*)])
    (cond
      [(eq? choice 'blocks) (set-box! *graphics* 'blocks)]
      [(getenv* "TMUX")
       (let* ([out (or (capture-output "tmux" (list "display" "-p" "#{client_termfeatures} #{client_cell_width} #{client_cell_height}")) "")]
              [parts (split-many (trim out) " ")]
              [ns (numbers (string-join (if (pair? parts) (cdr parts) '()) " "))])
         (when (= (length ns) 2) (set-box! *cell-size* (cons (car ns) (cadr ns))))
         (set-box! *graphics*
                   (if (or (eq? choice 'sixel) (and (pair? parts) (string-contains? (car parts) "sixel"))) 'sixel 'blocks)))]
      [(or (eq? choice 'sixel) (let ([t (getenv* "TERM")]) (and t (starts-with? t "foot"))))
       (let* ([out (capture-output "python3"
                                   (list "-c"
                                         "import fcntl,termios,struct;f=open('/dev/tty');r,c,x,y=struct.unpack('HHHH',fcntl.ioctl(f,termios.TIOCGWINSZ,b'\\0'*8));print(x//c if c else 0,y//r if r else 0)"))]
              [ns (if out (numbers out) '())])
         (when (and (= (length ns) 2) (> (car ns) 0) (> (cadr ns) 0)) (set-box! *cell-size* (cons (car ns) (cadr ns))))
         (set-box! *graphics* 'sixel))]
      [else (set-box! *graphics* 'blocks)])))

(define (graphics)
  (when (eq? (unbox *graphics*) 'unknown) (detect-graphics!))
  (unbox *graphics*))

(define (sixel-dir)
  (let* ([base (or (getenv* "XDG_RUNTIME_DIR") "/tmp")]
         [dir (string-append base "/hx-mini-files")])
    (unless (path-exists? dir) (create-directory! dir))
    dir))

;; Worker thread: scale the image to fit `wpx` x `hpx` (never enlarged) and write it as sixel.
(define (sixel-job path wpx hpx file)
  (let ([out (capture-output "magick"
                             (list (string-append path "[0]")
                                   "-auto-orient"
                                   "-resize"
                                   (string-append (number->string wpx) "x" (number->string hpx) ">")
                                   "-format"
                                   "%w %h"
                                   "-write"
                                   "info:-"
                                   (string-append "sixel:" file)))])
    (let ([ns (if out (numbers out) '())])
      (if (= (length ns) 2) ns 'failed))))

(define (ceil-div a b) (quotient (+ a b -1) b))

(define (sixel-entry path w h)
  (let* ([key (list 'sixel path w h)]
         [cached (hash-try-get (unbox *image-cache*) key)])
    (or cached
        (let* ([cw (car (unbox *cell-size*))]
               [ch (cdr (unbox *cell-size*))]
               [_ (set-box! *sixel-counter* (+ 1 (unbox *sixel-counter*)))]
               [file (string-append (sixel-dir) "/" (number->string (unbox *sixel-counter*)) ".six")])
          (set-box! *image-cache* (hash-insert (unbox *image-cache*) key 'loading))
          (spawn-native-thread
           (lambda ()
             (let* ([dims (sixel-job path (* w cw) (* h ch) file)]
                    [entry (if (eq? dims 'failed)
                               'failed
                               (hash 'file file 'cols (clamp (ceil-div (car dims) cw) 1 w) 'rows (clamp (ceil-div (cadr dims) ch) 1 h) 'key key))])
               (hx.with-context
                (lambda ()
                  (when (eq? (hash-try-get (unbox *image-cache*) key) 'loading)
                    (set-box! *image-cache* (hash-insert (unbox *image-cache*) key entry))
                    (helix.redraw)))))))
          'loading))))

(define (draw-sixel-image! buffer x y w path title)
  (let* ([max-h (max-lines)]
         [entry (sixel-entry path w max-h)]
         [message (cond
                    [(eq? entry 'loading) "loading…"]
                    [(eq? entry 'failed) "-Can't read image-"]
                    [else #f])]
         [height (if message 1 (hash-ref entry 'rows))])
    (draw-box! buffer x y (+ w 2) (+ height 2) title (scope "ui.text.inactive") (popup-style))
    (if message
        (frame-set-string! buffer (+ x 1) (+ y 1) (fit-right message w) (scope "ui.text.inactive"))
        (let* ([shown (unbox *sixel-shown*)]
               [same? (and shown (equal? (list-ref shown 3) (hash-ref entry 'key)) (= (list-ref shown 1) (+ x 1)) (= (list-ref shown 2) (+ y 1)))]
               ;; a different image flips the blank cells' style so Helix rewrites them
               [flip (if shown (if same? (list-ref shown 5) (not (list-ref shown 5))) #f)]
               [st (if flip (style-with-hidden (popup-style)) (popup-style))]
               [blank (make-string w #\space)])
          (let loop ([r 0])
            (when (< r height)
              (frame-set-string! buffer (+ x 1) (+ y 1 r) blank st)
              (loop (+ r 1))))
          (set-box! *sixel-request* (list (hash-ref entry 'file) (+ x 1) (+ y 1) (hash-ref entry 'key) flip))))))

(define (draw-image-column! buffer x y w path title)
  (cond
    [(not (magick?)) (draw-block-image! buffer x y w path title)]
    [(eq? (graphics) 'sixel) (draw-sixel-image! buffer x y w path title)]
    [else (draw-block-image! buffer x y w path title)]))

(define (sixel-before-render!) (set-box! *sixel-request* #f))

;; Called at the end of render. `overlay?` is #t while a box (help, confirm) may cover the
;; preview: the image would be drawn over it, so it waits until the box is gone.
(define (sixel-after-render! signature overlay?)
  (let ([req (unbox *sixel-request*)]
        [shown (unbox *sixel-shown*)])
    (cond
      [(or (not req) overlay?) (set-box! *sixel-shown* #f)]
      [(and shown
            (equal? (take shown 4) (take req 4))
            (equal? (list-ref shown 4) signature))
       void]
      [else
       (set-box! *sixel-shown* (list (list-ref req 0) (list-ref req 1) (list-ref req 2) (list-ref req 3) signature (list-ref req 4)))
       ;; after Helix has flushed this frame
       (enqueue-thread-local-callback-with-delay
        15
        (lambda ()
          (when (and (unbox *open?*) (equal? (unbox *sixel-shown*) (list (list-ref req 0) (list-ref req 1) (list-ref req 2) (list-ref req 3) signature (list-ref req 4))))
            (emit-sixel! (list-ref req 0) (list-ref req 1) (list-ref req 2)))))])))

;; Save the cursor, move to the cell (0-based col/row), write the image, restore the cursor.
(define (emit-sixel! file col row)
  (with-handler
   (lambda (_) void)
   (wait (Ok->value (spawn-process (command "sh"
                                            (list "-c"
                                                  "exec >/dev/tty; printf '\\0337\\033[%s;%sH' \"$2\" \"$3\"; cat \"$1\"; printf '\\0338'"
                                                  "sh"
                                                  file
                                                  (number->string (+ row 1))
                                                  (number->string (+ col 1)))))))))
