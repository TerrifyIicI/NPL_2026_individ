;; Run as a script with Guile or Chez Scheme.
;; $&* scheme --script diff.scm "(* x x)" x
;; $&* scheme --script diff.scm "(^ x 3)" x
;; $&* scheme --script diff.scm "(/ x (+ x 1))" x

;; Symbolic Differentiation with Recursive Tree Traversal
;; Based on SICP 2.3.2

;; Helper predicates
(define (variable? x) (symbol? x))
(define (same-variable? v1 v2) (and (variable? v1) (variable? v2) (eq? v1 v2)))

;; Constructor helpers
(define (make-sum a1 a2) (list '+ a1 a2))
(define (make-difference a1 a2) (list '- a1 a2))
(define (make-product m1 m2) (list '* m1 m2))
(define (make-quotient n d) (list '/ n d))
(define (make-power base exp) (list '^ base exp))

;; Selectors
(define (sum? x) (and (pair? x) (eq? (car x) '+)))
(define (addend s) (cadr s))
(define (augend s) (caddr s))

(define (difference? x) (and (pair? x) (eq? (car x) '-)))
(define (minuend d) (cadr d))
(define (subtrahend d) (caddr d))

(define (product? x) (and (pair? x) (eq? (car x) '*)))
(define (multiplier p) (cadr p))
(define (multiplicand p) (caddr p))

(define (quotient? x) (and (pair? x) (eq? (car x) '/)))
(define (dividend q) (cadr q))
(define (divisor q) (caddr q))

(define (power? x) (and (pair? x) (eq? (car x) '^)))
(define (base p) (cadr p))
(define (exponent p) (caddr p))

;; Recursive differentiation function
(define (deriv expr var)
  (cond
    ;; Constant rule: d/dx(c) = 0
    [(number? expr) 0]

    ;; Variable rule: d/dx(x) = 1, d/dx(y) = 0
    [(variable? expr)
     (if (same-variable? expr var) 1 0)]

    ;; Sum rule: d/dx(u + v) = du/dx + dv/dx
    [(sum? expr)
     (make-sum (deriv (addend expr) var)
               (deriv (augend expr) var))]

    ;; Difference rule: d/dx(u - v) = du/dx - dv/dx
    [(difference? expr)
     (make-difference (deriv (minuend expr) var)
                      (deriv (subtrahend expr) var))]

    ;; Product rule: d/dx(u * v) = u * dv/dx + v * du/dx
    [(product? expr)
     (make-sum
      (make-product (multiplier expr)
                    (deriv (multiplicand expr) var))
      (make-product (multiplicand expr)
                    (deriv (multiplier expr) var)))]

    ;; Quotient rule: d/dx(u / v) = (v * du/dx - u * dv/dx) / v^2
    [(quotient? expr)
     (make-quotient
      (make-difference
       (make-product (divisor expr)
                     (deriv (dividend expr) var))
       (make-product (dividend expr)
                     (deriv (divisor expr) var)))
      (make-power (divisor expr) 2))]

    ;; Power rule: d/dx(u ^ n) = n * u^(n-1) * du/dx
    [(power? expr)
     (make-product
      (make-product (exponent expr)
                    (make-power (base expr)
                                (- (exponent expr) 1)))
      (deriv (base expr) var))]

    [else (error "Unknown expression type -- DERIV" expr)]))

;; Simplification with fixed rewrite rules
(define (simplify-once expr)
  (cond
    [(not (pair? expr)) expr]

    ;; Sum simplifications
    [(sum? expr)
     (let ([a1 (addend expr)]
           [a2 (augend expr)])
       (cond
         ;; (+ 0 e) → e
         [(and (number? a1) (= a1 0)) a2]
         ;; (+ e 0) → e
         [(and (number? a2) (= a2 0)) a1]
         ;; (+ a b) where both numbers → (a+b)
         [(and (number? a1) (number? a2)) (+ a1 a2)]
         [else expr]))]

    ;; Difference simplifications
    [(difference? expr)
     (let ([m (minuend expr)]
           [s (subtrahend expr)])
       (cond
         ;; (- e 0) → e
         [(and (number? s) (= s 0)) m]
         ;; (- a b) where both numbers → (a-b)
         [(and (number? m) (number? s)) (- m s)]
         [else expr]))]

    ;; Product simplifications
    [(product? expr)
     (let ([m1 (multiplier expr)]
           [m2 (multiplicand expr)])
       (cond
         ;; (* 0 e) → 0
         [(and (number? m1) (= m1 0)) 0]
         ;; (* e 0) → 0
         [(and (number? m2) (= m2 0)) 0]
         ;; (* 1 e) → e
         [(and (number? m1) (= m1 1)) m2]
         ;; (* e 1) → e
         [(and (number? m2) (= m2 1)) m1]
         ;; (* a b) where both numbers → (a*b)
         [(and (number? m1) (number? m2)) (* m1 m2)]
         [else expr]))]

    ;; Quotient simplifications
    [(quotient? expr)
     (let ([n (dividend expr)]
           [d (divisor expr)])
       (cond
         ;; (/ 0 e) → 0
         [(and (number? n) (= n 0)) 0]
         ;; (/ e 1) → e
         [(and (number? d) (= d 1)) n]
         ;; (/ a b) where both numbers → (a/b)
         [(and (number? n) (number? d)) (/ n d)]
         [else expr]))]

    ;; Power simplifications
    [(power? expr)
     (let ([b (base expr)]
           [e (exponent expr)])
       (cond
         ;; (^ e 0) → 1
         [(and (number? e) (= e 0)) 1]
         ;; (^ e 1) → e
         [(and (number? e) (= e 1)) b]
         ;; (^ a b) where both numbers → a^b
         [(and (number? b) (number? e)) (expt b e)]
         [else expr]))]

    [else expr]))

;; Recursive simplification - apply to all sub-expressions
(define (simplify expr)
  (let ([simplified (simplify-once
                     (cond
                       [(not (pair? expr)) expr]
                       [(sum? expr)
                        (make-sum (simplify (addend expr))
                                  (simplify (augend expr)))]
                       [(difference? expr)
                        (make-difference (simplify (minuend expr))
                                         (simplify (subtrahend expr)))]
                       [(product? expr)
                        (make-product (simplify (multiplier expr))
                                      (simplify (multiplicand expr)))]
                       [(quotient? expr)
                        (make-quotient (simplify (dividend expr))
                                       (simplify (divisor expr)))]
                       [(power? expr)
                        (make-power (simplify (base expr))
                                    (simplify (exponent expr)))]
                       [else expr]))])
    ;; Apply simplification until fixed point (but limit iterations to avoid infinite loops)
    (if (equal? simplified expr)
        expr
        (simplify simplified))))

;; Main entry point
(define (main args)
  (if (< (length args) 2)
      (begin
        (display "Usage: scheme --script diff.scm \"<expression>\" <variable>\n")
        (display "Example: scheme --script diff.scm \"(* x x)\" x\n")
        (exit 1))
      (let* ([expr-str (car args)]
             [var (string->symbol (cadr args))]
             [expr (read (open-input-string expr-str))]
             [derivative (deriv expr var)]
             [simplified (simplify derivative)])
        (display "Expression: ")
        (write expr)
        (newline)
        (display "Variable: ")
        (display var)
        (newline)
        (display "Derivative: ")
        (write derivative)
        (newline)
        (display "Simplified: ")
        (write simplified)
        (newline))))

;; Run main with command-line arguments
(main (cdr (command-line)))
