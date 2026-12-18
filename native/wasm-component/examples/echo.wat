(component
  (core module $m
    (memory (export "memory") 1)
    ;; Single short string only. A real component would use a proper allocator.
    (func (export "cabi_realloc") (param i32 i32 i32 i32) (result i32)
      i32.const 1024)
    (func (export "echo") (param i32 i32) (result i32)
      i32.const 0 local.get 0 i32.store
      i32.const 4 local.get 1 i32.store
      i32.const 0))
  (core instance $i (instantiate $m))
  (func (export "echo") (param "str" string) (result string)
    (canon lift (core func $i "echo") (memory $i "memory") (realloc (func $i "cabi_realloc")))))
