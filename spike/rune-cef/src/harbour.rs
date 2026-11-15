// Compatibility for the historical Swift-host spike; product source lives in crab-app.
#[path = "../../../rust/crab-app/src/harbour.rs"]
mod product_harbour;
pub(crate) use product_harbour::*;
