(component $demo
  (import "wasi:io/error@0.2.3" (instance $errors (export "error" (type (sub resource)))))
  (alias export $errors "error" (type $error))
  (import "wasi:io/streams@0.2.3" (instance $io
    (alias outer $demo $error (type $outer-error))
    (export "error" (type $err (eq $outer-error)))
    (type $stream-result (variant (case "last-operation-failed" (own $err)) (case "closed")))
    (export "stream-error" (type $failure (eq $stream-result)))
    (export "output-stream" (type $out (sub resource)))
    (export "[method]output-stream.blocking-write-and-flush"
      (func (param "self" (borrow $out)) (param "contents" (list u8)) (result (result (error $failure)))))))
  (alias export $io "output-stream" (type $stream))
  (import "wasi:cli/stdout@0.2.3" (instance $stdout
    (alias outer $demo $stream (type $outer-stream))
    (export "output-stream" (type $out (eq $outer-stream)))
    (export "get-stdout" (func (result (own $out))))))

  ;; A standalone data module owns the canonical ABI memory. Only JavaScript
  ;; lowering reads the string; the code module need not import shared memory.
  (core module $data
    (memory (export "memory") 1)
    (data (i32.const 32) "hello, WASI 0.2!\0a"))
  (core instance $text (instantiate $data))
  (core func $send (canon lower (func $io "[method]output-stream.blocking-write-and-flush")
                      (memory $text "memory")))
  (core func $get (canon lower (func $stdout "get-stdout")))
  (core func $drop (canon resource.drop $stream))
  (core module $code
    (import "io" "get" (func $get (result i32)))
    (import "io" "send" (func $send (param i32 i32 i32 i32)))
    (import "io" "drop" (func $drop (param i32)))
    (func (export "start") (result i32) (local $h i32)
      call $get local.tee $h
      i32.const 32 i32.const 17 i32.const 64 call $send
      local.get $h call $drop i32.const 0))
  (core instance $main (instantiate $code (with "io" (instance
    (export "get" (func $get)) (export "send" (func $send)) (export "drop" (func $drop))))))
  (func $run (result (result)) (canon lift (core func $main "start")))
  (instance $cli (export "run" (func $run)))
  (export "wasi:cli/run@0.2.3" (instance $cli)))
