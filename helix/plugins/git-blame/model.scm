;; model.scm: the parts of git-blame that don't need Helix, tested with the `steel` CLI
;; (tests/run.sh): parsing `git blame --porcelain`, formatting dates like os.date, and filling
;; in git-blame.nvim's message template.

(provide parse-porcelain
         parse-tz-offset
         format-date
         relative-time
         render-message
         uncommitted?)

;;; --- git blame --porcelain ------------------------------------------------------------

;; The first entry of porcelain output as
;; (hash 'sha 'author 'author-time 'committer 'committer-time 'summary), or #f.
(define (parse-porcelain text)
  (let ([lines (split-many text "\n")])
    (if (or (null? lines) (< (string-length (car lines)) 40))
        #f
        (let loop ([ls (cdr lines)]
                   [info (hash 'sha (substring (car lines) 0 40) 'author "" 'author-time 0 'committer ""
                               'committer-time 0 'summary "")])
          (cond
            [(null? ls) info]
            ;; The tab-prefixed line is the content itself and ends the header.
            [(starts-with? (car ls) "\t") info]
            [else
             (let* ([l (car ls)]
                    [field (lambda (prefix) (and (starts-with? l prefix) (substring l (string-length prefix) (string-length l))))])
               (loop (cdr ls)
                     (cond
                       [(field "author-time ") => (lambda (v) (hash-insert info 'author-time (or (string->number v) 0)))]
                       [(field "author ") => (lambda (v) (hash-insert info 'author v))]
                       [(field "committer-time ")
                        => (lambda (v) (hash-insert info 'committer-time (or (string->number v) 0)))]
                       [(field "committer ") => (lambda (v) (hash-insert info 'committer v))]
                       [(field "summary ") => (lambda (v) (hash-insert info 'summary v))]
                       [else info])))])))))

(define (uncommitted? info)
  (or (equal? (hash-ref info 'sha) "0000000000000000000000000000000000000000")
      (equal? (hash-ref info 'author) "Not Committed Yet")))

;;; --- dates -------------------------------------------------------------------------------

;; "+0530" -> 19800, "-0100" -> -3600.
(define (parse-tz-offset s)
  (let ([s (trim s)])
    (if (< (string-length s) 5)
        0
        (let ([sign (if (equal? (substring s 0 1) "-") -1 1)]
              [hours (or (string->number (substring s 1 3)) 0)]
              [minutes (or (string->number (substring s 3 5)) 0)])
          (* sign (+ (* hours 3600) (* minutes 60)))))))

;; Days since 1970-01-01 -> (year month day), Howard Hinnant's civil_from_days.
(define (civil-from-days z0)
  (let* ([z (+ z0 719468)]
         [era (quotient (if (>= z 0) z (- z 146096)) 146097)]
         [doe (- z (* era 146097))]
         [yoe (quotient (- doe (quotient doe 1460) (- (quotient doe 36524)) (quotient doe 146096)) 365)]
         [y (+ yoe (* era 400))]
         [doy (- doe (- (+ (* 365 yoe) (quotient yoe 4)) (quotient yoe 100)))]
         [mp (quotient (+ (* 5 doy) 2) 153)]
         [d (+ (- doy (quotient (+ (* 153 mp) 2) 5)) 1)]
         [m (if (< mp 10) (+ mp 3) (- mp 9))])
    (list (if (<= m 2) (+ y 1) y) m d)))

(define MONTHS '("January" "February" "March" "April" "May" "June" "July" "August" "September" "October"
                           "November" "December"))
(define DAYS '("Sunday" "Monday" "Tuesday" "Wednesday" "Thursday" "Friday" "Saturday"))

(define (pad2 n) (if (< n 10) (string-append "0" (number->string n)) (number->string n)))
(define (space2 n) (if (< n 10) (string-append " " (number->string n)) (number->string n)))
(define (abbrev s) (substring s 0 3))

;; strftime-style formatting of `epoch` shifted by `offset` seconds, covering the os.date tokens
;; git-blame.nvim users use: %Y %y %m %d %e %H %I %M %S %p %b %B %a %A %c %x %X %D %F %T %R %%,
;; plus git-blame.nvim's %r (relative time against `now`).
(define (format-date fmt epoch offset now)
  (let* ([t (+ epoch offset)]
         [days (floor-div t 86400)]
         [secs (- t (* days 86400))]
         [ymd (civil-from-days days)]
         [year (list-ref ymd 0)]
         [month (list-ref ymd 1)]
         [day (list-ref ymd 2)]
         [hour (quotient secs 3600)]
         [minute (quotient (remainder secs 3600) 60)]
         [second (remainder secs 60)]
         [weekday (modulo (+ days 4) 7)]
         [hour12 (let ([h (modulo hour 12)]) (if (= h 0) 12 h))]
         [token
          (lambda (c)
            (case c
              [(#\Y) (number->string year)]
              [(#\y) (pad2 (modulo year 100))]
              [(#\m) (pad2 month)]
              [(#\d) (pad2 day)]
              [(#\e) (space2 day)]
              [(#\H) (pad2 hour)]
              [(#\I) (pad2 hour12)]
              [(#\M) (pad2 minute)]
              [(#\S) (pad2 second)]
              [(#\p) (if (< hour 12) "AM" "PM")]
              [(#\b) (abbrev (list-ref MONTHS (- month 1)))]
              [(#\B) (list-ref MONTHS (- month 1))]
              [(#\a) (abbrev (list-ref DAYS weekday))]
              [(#\A) (list-ref DAYS weekday)]
              [(#\c) (format-date "%a %b %e %H:%M:%S %Y" epoch offset now)]
              [(#\x #\D) (format-date "%m/%d/%y" epoch offset now)]
              [(#\X #\T) (format-date "%H:%M:%S" epoch offset now)]
              [(#\F) (format-date "%Y-%m-%d" epoch offset now)]
              [(#\R) (format-date "%H:%M" epoch offset now)]
              [(#\r) (relative-time epoch now)]
              [(#\%) "%"]
              [else (string #\% c)]))])
    (let loop ([cs (string->list fmt)] [acc '()])
      (cond
        [(null? cs) (apply string-append (reverse acc))]
        [(and (equal? (car cs) #\%) (pair? (cdr cs))) (loop (cddr cs) (cons (token (cadr cs)) acc))]
        [else (loop (cdr cs) (cons (string (car cs)) acc))]))))

(define (floor-div a b)
  (let ([q (quotient a b)])
    (if (and (< a 0) (not (= (* q b) a))) (- q 1) q)))

;; "just now", "5 minutes ago", "2 years ago" (lua-timeago's wording).
(define (relative-time epoch now)
  (let* ([d (max 0 (- now epoch))]
         [unit (lambda (n name) (string-append (number->string n) " " name (if (= n 1) "" "s") " ago"))])
    (cond
      [(< d 60) "just now"]
      [(< d 3600) (unit (quotient d 60) "minute")]
      [(< d 86400) (unit (quotient d 3600) "hour")]
      [(< d 604800) (unit (quotient d 86400) "day")]
      [(< d 2592000) (unit (quotient d 604800) "week")]
      [(< d 31536000) (unit (quotient d 2592000) "month")]
      [else (unit (quotient d 31536000) "year")])))

;;; --- message -------------------------------------------------------------------------------

(define (replace-all s from to)
  (string-replace s from to))

;; git-blame.nvim's format_blame_text. `date-of` maps an epoch to its formatted date.
(define (render-message template not-committed info date-of)
  (if (uncommitted? info)
      not-committed
      (let* ([t template]
             [t (replace-all t "<author>" (hash-ref info 'author))]
             [t (replace-all t "<committer-date>" (date-of (hash-ref info 'committer-time)))]
             [t (replace-all t "<committer>" (hash-ref info 'committer))]
             [t (replace-all t "<date>" (date-of (hash-ref info 'author-time)))]
             [t (replace-all t "<summary>" (hash-ref info 'summary))]
             [t (replace-all t "<sha>" (substring (hash-ref info 'sha) 0 7))])
        t)))
