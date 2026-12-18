(component
  (core module $math
    (func (export "add") (param i32 i32) (result i32)
      local.get 0 local.get 1 i32.add))
  (core instance $m (instantiate $math))
  (func (export "add") (param "x" u32) (param "y" u32) (result u32)
    (canon lift (core func $m "add"))))
