#!r6rs
;;; Prepare handles: a callback run on every turn of the loop, or on every
;;; Nth, just before the loop polls for I/O. The shim counts the turns, so a
;;; turn that calls nothing never enters Scheme. Whether a handle is started
;;; is libuv's to know; a stop does not close it.
(library (libuv prepare)
  (export make-uv-prepare uv-prepare-start! uv-prepare-stop!)
  (import (rnrs)
          (libuv private conditions)
          (libuv private constants)
          (libuv private native)
          (only (libuv private c-types) c-unsigned-int?)
          (libuv private handles))

  ;; make-uv-prepare : uv-loop -> uv-prepare
  (define (make-uv-prepare loop)
    (ensure-native-loaded!)
    (require-open-loop loop 'make-uv-prepare)
    (let ((handle-size (uv-handle-size (uv-prepare-type))))
      (construct-handle 'make-uv-prepare loop (prepare-block-size handle-size)
                        uv-prepare-init
                        (lambda (ptr) (%make-uv-prepare-record ptr loop handle-size))
                        count-prepare-new!)))

  ;; require-open-prepare : object symbol -> uv-prepare
  ;; libuv's prepare calls take any handle's address as a uv_prepare_t's,
  ;; so another kind of handle is refused by name; a non-handle stays
  ;; 'not-a-uv-handle.
  (define (require-open-prepare prepare who)
    (require-handle prepare who)
    (unless (uv-prepare-record? prepare)
      (raise (make-uv-invalid-argument who 'not-a-uv-prepare)))
    (require-open-handle prepare who))

  ;; valid-stride? : object -> boolean
  ;; The shim takes the stride as a C unsigned int, and counts up to it, so
  ;; 0 would never be reached. Chez's own check of a larger argument would
  ;; raise inside the start's step, where nothing may raise.
  (define (valid-stride? every)
    (and (c-unsigned-int? every) (positive? every)))

  ;; uv-prepare-start! : uv-prepare procedure [exact-positive-integer]
  ;;                     -> unspecified
  ;; ON-PREPARE is called with the handle on each EVERY-th turn, counted
  ;; from this start; EVERY is 1 when not given, which is every turn. The
  ;; shim counts the turns, and the others never enter Scheme. A start on a
  ;; started handle changes nothing, as libuv's does: the callback, the
  ;; stride and the count so far stay, and ON-PREPARE and EVERY are
  ;; dropped.
  ;; One interrupt-free step checks again that this thread owns the loop and
  ;; that the handle is open, asks libuv whether it is started, fills the
  ;; stride and starts it, and stores the callback once libuv has started
  ;; it. A prepare callback runs only inside uv-run, so none can run between
  ;; the start and the store, and no engine can split the start from those
  ;; checks or drop it half made (tests/test-handle-steps.sps).
  (define uv-prepare-start!
    (case-lambda
      ((prepare on-prepare) (uv-prepare-start! prepare on-prepare 1))
      ((prepare on-prepare every)
       (require-open-prepare prepare 'uv-prepare-start!)
       (require-callback on-prepare 'uv-prepare-start! 'on-prepare-not-a-procedure)
       (unless (valid-stride? every)
         (raise (make-uv-invalid-argument 'uv-prepare-start! 'every-out-of-range)))
       (let ((rc (one-step
                  (let ((ptr (owned-handle-ptr prepare)))
                    (cond ((refused? ptr) ptr)
                          ((eqv? (uv-is-active-native ptr) 0)
                           (let ((rc (uv-prepare-start-native
                                      ptr (prepare-stride prepare) every)))
                             (when (eqv? rc 0)
                               (set-prepare-on-prepare! prepare on-prepare))
                             rc))
                          (else 0))))))
         (unless (eqv? rc 0)
           (raise (step-refusal rc 'uv-prepare-start! prepare)))))))

  ;; uv-prepare-stop! : uv-prepare -> unspecified
  ;; A stop of a handle that is not started does nothing, as libuv's does.
  ;; One interrupt-free step, as a start is.
  (define (uv-prepare-stop! prepare)
    (require-open-prepare prepare 'uv-prepare-stop!)
    (handle-call! prepare 'uv-prepare-stop! uv-prepare-stop))

  ;; Never call a handle already closing. The callback is called directly
  ;; and last, with the handle: nothing here allocates.
  (define (prepare-dispatch prepare handle-ptr)
    (if (uv-prepare-record? prepare)
        (when (eq? (handle-state prepare) 'open)
          (let ((on-prepare (prepare-on-prepare prepare)))
            (when on-prepare (on-prepare prepare))))
        (record-orphan-callback! 'prepare handle-ptr)))

  (define prepare-dispatch-installed
    (install-dispatch-procedure! 'prepare prepare-dispatch)))
