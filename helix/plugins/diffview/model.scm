;; model.scm: pure logic of diffview: git status parsing, conflict markers, resolution, file
;; history parsing and the rows of the file panel. Nothing here needs Helix, so it is tested
;; headless (tests/run.sh).
;; Part of diffview, see diffview.scm.

(provide parse-status
         status-group-order
         group-title
         panel-rows
         status-letter
         parse-conflicts
         resolve-region
         resolve-text
         region-at
         next-region
         conflict-line-kinds
         count-conflicts
         side-line
         side-name
         side-dir
         parse-log
         lines-of
         join-lines
         conflict-xy?
         parse-branch)

;;; --- text helpers ----------------------------------------------------------------------

(define NUL (string (integer->char 0)))
(define US (string (integer->char 31)))

;; "a\nb\n" -> ("a" "b" ""): joining with "\n" gives the text back exactly.
(define (lines-of text) (split-many text "\n"))

(define (join-lines lines) (string-join lines "\n"))

(define (take-n xs n) (if (or (<= n 0) (null? xs)) '() (cons (car xs) (take-n (cdr xs) (- n 1)))))
(define (drop-n xs n) (if (or (<= n 0) (null? xs)) xs (drop-n (cdr xs) (- n 1))))

(define (starts-with-str? s prefix)
  (and (>= (string-length s) (string-length prefix)) (equal? (substring s 0 (string-length prefix)) prefix)))

;; The text after the first `n` spaces: the path of a porcelain v2 record.
(define (after-spaces s n)
  (let loop ([i 0] [seen 0])
    (cond
      [(= seen n) (substring s i (string-length s))]
      [(>= i (string-length s)) ""]
      [(equal? (string-ref s i) #\space) (loop (+ i 1) (+ seen 1))]
      [else (loop (+ i 1) seen)])))

;;; --- git status ------------------------------------------------------------------------

(define CONFLICT-XY '("DD" "AU" "UD" "UA" "DU" "AA" "UU"))
(define (conflict-xy? xy) (and (member xy CONFLICT-XY) #t))

;; One char of XY to the letter shown in the panel.
(define (status-letter c) (if (equal? c ".") " " c))

(define (entry path orig group letter xy)
  (hash 'path path 'orig orig 'group group 'letter letter 'xy xy))

;; The rows a record gives: a file with both staged and unstaged changes gives two.
(define (record->entries rec orig)
  (cond
    [(starts-with-str? rec "? ") (list (entry (substring rec 2 (string-length rec)) #f 'untracked "?" "??"))]
    [(starts-with-str? rec "u ")
     (let ([xy (substring rec 2 4)])
       (list (entry (after-spaces rec 10) #f 'conflict "U" xy)))]
    [(or (starts-with-str? rec "1 ") (starts-with-str? rec "2 "))
     (let* ([xy (substring rec 2 4)]
            [x (substring xy 0 1)]
            [y (substring xy 1 2)]
            [path (after-spaces rec (if (starts-with-str? rec "1 ") 8 9))])
       (append (if (equal? x ".") '() (list (entry path orig 'staged x xy)))
               (if (equal? y ".") '() (list (entry path orig 'unstaged y xy)))))]
    [else '()]))

;; `git status --porcelain=v2 -z` -> entries (hash 'path 'orig 'group 'letter 'xy). A rename's
;; record is followed by one more NUL-separated field, its original path.
(define (parse-status out)
  (let loop ([recs (filter (lambda (r) (not (equal? r ""))) (split-many out NUL))] [acc '()])
    (cond
      [(null? recs) (reverse acc)]
      [(starts-with-str? (car recs) "2 ")
       (let ([orig (and (pair? (cdr recs)) (cadr recs))])
         (loop (if (pair? (cdr recs)) (cddr recs) '()) (append (reverse (record->entries (car recs) orig)) acc)))]
      [else (loop (cdr recs) (append (reverse (record->entries (car recs) #f)) acc))])))

(define status-group-order '(conflict staged unstaged untracked))

(define (group-title g)
  (cond [(equal? g 'conflict) "Conflicts"]
        [(equal? g 'staged) "Staged Changes"]
        [(equal? g 'unstaged) "Changes"]
        [else "Untracked"]))

;; Panel rows: for each non-empty group a header row and, unless collapsed, its files.
;; (hash 'kind 'header 'group g 'count n) / (hash 'kind 'file 'group g 'entry e)
(define (panel-rows entries collapsed)
  (apply append
         (map (lambda (g)
                (let ([es (filter (lambda (e) (equal? (hash-ref e 'group) g)) entries)])
                  (if (null? es)
                      '()
                      (cons (hash 'kind 'header 'group g 'count (length es))
                            (if (member g collapsed)
                                '()
                                (map (lambda (e) (hash 'kind 'file 'group g 'entry e)) es))))))
              status-group-order)))

;; The branch name from the "# branch.head" header of `git status --branch`, or #f.
(define (parse-branch out)
  (let loop ([recs (split-many out NUL)])
    (cond [(null? recs) #f]
          [(starts-with-str? (car recs) "# branch.head ") (substring (car recs) 14 (string-length (car recs)))]
          [else (loop (cdr recs))])))

;;; --- conflict markers ------------------------------------------------------------------

(define (marker? line c) (and (starts-with-str? line c) (or (= (string-length line) 7) (equal? (string-ref line 7) #\space))))

(define (marker-label line)
  (if (> (string-length line) 8) (substring line 8 (string-length line)) ""))

;; Conflict regions of a text, in order. Lines are 0-based. diff3 style has a ||||||| section.
;; (hash 'start n 'sep n 'end n 'base-at n-or-#f 'ours (lines) 'base (lines or #f) 'theirs (lines)
;;       'ours-label s 'theirs-label s)
;; Unterminated markers are ignored.
(define (parse-conflicts text)
  (let ([lines (lines-of text)])
    (let loop ([ls lines] [i 0] [acc '()])
      (cond
        [(null? ls) (reverse acc)]
        [(marker? (car ls) "<<<<<<<")
         (let ([r (read-region (cdr ls) (+ i 1) i (car ls))])
           (if r
               (loop (drop-n ls (+ 1 (- (hash-ref r 'end) i))) (+ (hash-ref r 'end) 1) (cons r acc))
               (loop (cdr ls) (+ i 1) acc)))]
        [else (loop (cdr ls) (+ i 1) acc)]))))

;; Reads from the line after "<<<<<<<". Returns the region or #f.
(define (read-region ls i start head)
  (let loop ([ls ls] [i i] [part 'ours] [ours '()] [base '()] [theirs '()] [base-at #f] [sep #f])
    (cond
      [(null? ls) #f]
      [(and (equal? part 'ours) (marker? (car ls) "|||||||")) (loop (cdr ls) (+ i 1) 'base ours base theirs i sep)]
      [(and (not (equal? part 'theirs)) (marker? (car ls) "=======")) (loop (cdr ls) (+ i 1) 'theirs ours base theirs base-at i)]
      [(and (equal? part 'theirs) (marker? (car ls) ">>>>>>>"))
       (hash 'start start 'sep sep 'end i 'base-at base-at 'ours (reverse ours) 'base (and base-at (reverse base))
             'theirs (reverse theirs) 'ours-label (marker-label head) 'theirs-label (marker-label (car ls)))]
      [(equal? part 'ours) (loop (cdr ls) (+ i 1) part (cons (car ls) ours) base theirs base-at sep)]
      [(equal? part 'base) (loop (cdr ls) (+ i 1) part ours (cons (car ls) base) theirs base-at sep)]
      [else (loop (cdr ls) (+ i 1) part ours base (cons (car ls) theirs) base-at sep)])))

(define (count-conflicts text) (length (parse-conflicts text)))

;; How a side is named in the merge layout, from its conflict marker label: "HEAD" gets the
;; current branch ("HEAD (main)") unless HEAD is detached. #f when the marker has no label.
(define (side-name label branch)
  (cond
    [(equal? (trim label) "") #f]
    [(and (equal? (trim label) "HEAD") (string? branch) (not (starts-with-str? branch "(")))
     (string-append "HEAD (" branch ")")]
    [else (trim label)]))

;; Snapshot directory for a side: "ours" or "ours-HEAD-main", "theirs-topic", so the path in the
;; statusline names the side. Anything but letters, digits, . _ - becomes "-", at most 40 chars.
(define (side-dir side name)
  (if (not name)
      side
      (let* ([cs (map (lambda (c)
                        (if (or (and (char>=? c #\a) (char<=? c #\z)) (and (char>=? c #\A) (char<=? c #\Z))
                                (and (char>=? c #\0) (char<=? c #\9)) (memv c '(#\. #\_ #\-)))
                            c
                            #\-))
                      (string->list name))]
             [squeezed (let loop ([cs cs] [acc '()])
                         (cond [(null? cs) (reverse acc)]
                               [(and (char=? (car cs) #\-) (pair? acc) (char=? (car acc) #\-)) (loop (cdr cs) acc)]
                               [else (loop (cdr cs) (cons (car cs) acc))]))]
             [s (trim-end-matches (trim-start-matches (list->string squeezed) "-") "-")]
             [s (if (> (string-length s) 40) (substring s 0 40) s)])
        (if (equal? s "") side (string-append side "-" s)))))

;; Where `region`'s `side` ('ours or 'theirs) lines start in that side's whole version of the
;; file (git's stage 2 or 3, `side-text`), 0-based. The result around the conflicts is the merge,
;; not that side, so line numbers drift: look for the side's lines verbatim and take the match
;; nearest to where they would be if only the conflict markers differed. An empty side, or no
;; match, gives that estimate. Always within the file.
(define (side-line regions region side side-text)
  (let* ([start (hash-ref region 'start)]
         [expected (- start
                      (foldl (lambda (r acc)
                               (if (< (hash-ref r 'start) start)
                                   (+ acc (- (+ 1 (- (hash-ref r 'end) (hash-ref r 'start))) (length (hash-ref r side))))
                                   acc))
                             0
                             regions))]
         [block (hash-ref region side)]
         [lines (list->vector (lines-of side-text))]
         [n (vector-length lines)]
         [m (length block)]
         [clamp (lambda (i) (max 0 (min i (- n 1))))])
    (define (match-at? i)
      (let loop ([j 0] [bs block])
        (cond [(null? bs) #t]
              [(equal? (vector-ref lines (+ i j)) (car bs)) (loop (+ j 1) (cdr bs))]
              [else #f])))
    (if (= m 0)
        (clamp expected)
        (let loop ([i 0] [best #f])
          (cond
            [(> (+ i m) n) (clamp (or best expected))]
            [(and (match-at? i) (or (not best) (< (abs (- i expected)) (abs (- best expected))))) (loop (+ i 1) i)]
            [else (loop (+ i 1) best)])))))

;; The text with `region` replaced by the lines of `choice`: 'ours, 'theirs, 'both (ours then
;; theirs), 'none, or 'base (diff3 only; #f when there is no base section).
(define (resolve-region text region choice)
  (let* ([lines (lines-of text)]
         [keep (cond
                 [(equal? choice 'ours) (hash-ref region 'ours)]
                 [(equal? choice 'theirs) (hash-ref region 'theirs)]
                 [(equal? choice 'both) (append (hash-ref region 'ours) (hash-ref region 'theirs))]
                 [(equal? choice 'none) '()]
                 [(equal? choice 'base) (hash-ref region 'base)]
                 [else #f])])
    (and keep
         (join-lines (append (take-n lines (hash-ref region 'start))
                             keep
                             (drop-n lines (+ 1 (hash-ref region 'end))))))))

;; The region containing the 0-based `line`.
(define (region-at regions line)
  (let loop ([rs regions])
    (cond [(null? rs) #f]
          [(and (>= line (hash-ref (car rs) 'start)) (<= line (hash-ref (car rs) 'end))) (car rs)]
          [else (loop (cdr rs))])))

;; Resolve the conflict under (or, failing that, after) `line`. Returns (new-text . region), or #f.
(define (resolve-text text line choice)
  (let* ([regions (parse-conflicts text)]
         [r (or (region-at regions line) (next-region regions line 1))])
    (and r
         (let ([new (resolve-region text r choice)])
           (and new (cons new r))))))

;; The region starting after (dir 1) or before (dir -1) the 0-based `line`, wrapping around.
(define (next-region regions line dir)
  (cond
    [(null? regions) #f]
    [(> dir 0)
     (let ([after (filter (lambda (r) (> (hash-ref r 'start) line)) regions)])
       (if (pair? after) (car after) (car regions)))]
    [else
     (let ([before (filter (lambda (r) (< (hash-ref r 'start) line)) regions)])
       (if (pair? before) (car (reverse before)) (car (reverse regions))))]))

;; 1-based line -> 'marker / 'ours / 'base / 'theirs, for the overlay.
(define (conflict-line-kinds regions)
  (let loop ([rs regions] [h (hash)])
    (if (null? rs)
        h
        (let* ([r (car rs)]
               [start (hash-ref r 'start)]
               [sep (hash-ref r 'sep)]
               [end (hash-ref r 'end)]
               [base-at (hash-ref r 'base-at)]
               [ours-end (or base-at sep)])
          (loop (cdr rs)
                (let fill ([i start] [h h])
                  (if (> i end)
                      h
                      (fill (+ i 1)
                            (hash-insert h
                                         (+ i 1)
                                         (cond [(or (= i start) (= i sep) (= i end) (and base-at (= i base-at))) 'marker]
                                               [(< i ours-end) 'ours]
                                               [(and base-at (< i sep)) 'base]
                                               [else 'theirs]))))))))))

;;; --- file history ----------------------------------------------------------------------

;; Lines "short<US>full<US>author<US>when<US>subject" -> (hash 'short 'hash 'author 'when 'subject)
(define (parse-log out)
  (filter (lambda (x) x)
          (map (lambda (line)
                 (let ([f (split-many line US)])
                   (and (>= (length f) 5)
                        (hash 'short (list-ref f 0) 'hash (list-ref f 1) 'author (list-ref f 2) 'when (list-ref f 3)
                              'subject (list-ref f 4)))))
               (split-many out "\n"))))
